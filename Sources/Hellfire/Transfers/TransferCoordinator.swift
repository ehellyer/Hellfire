//
//  TransferCoordinator.swift
//  Hellfire
//
//  Created by Ed Hellyer on 12/9/26.
//

import Foundation
import Synchronization

/// Turns `URLSession` delegate callbacks into `TransferTask` events and keeps `TransferStore` in sync.
///
/// The callback-shaped methods take plain values (not `URLSessionTask`s) so the logic can be unit tested without a real
/// background session.
internal final class TransferCoordinator: Sendable {

    init(sessionIdentifier: String, store: TransferStore, filesDirectory: URL) {
        self.sessionIdentifier = sessionIdentifier
        self.store = store
        self.filesDirectory = filesDirectory
    }

    //MARK: - Private API

    private struct State {
        var tasks: [TransferID: TransferTask] = [:]
        var responseBodies: [TransferID: Data] = [:]
        var stagedDownloads: [TransferID: URL] = [:]
        var pausing: Set<TransferID> = []
        var control: TransferControl = .detached
    }

    private let state = Mutex(State())

    private func failure(_ error: any Error,
                         record: TransferRecord?,
                         response: HTTPURLResponse? = nil,
                         body: Data? = nil) -> Result<TransferResponse, ServiceError> {
        .failure(ServiceError(requestURL: record?.url ?? response?.url,
                              error: error,
                              statusCode: response?.statusCode,
                              responseHeaders: HTTPHeader.headers(from: response),
                              responseBody: body))
    }

    /// Persists resume data and marks the transfer paused.
    private func savePaused(_ id: TransferID, resumeData: Data, record: TransferRecord?) async {
        let resumeURL = resumeDataURL(for: id)
        do {
            try resumeData.write(to: resumeURL, options: .atomic)
            if var record {
                record.state = .paused
                record.resumeDataURL = resumeURL
                try await store.save(record)
            }
        } catch {
            ensureTask(id, kind: .download).finish(failure(TransferError.storage("\(error)"), record: record))
            return
        }
        ensureTask(id, kind: .download).reportPaused()
    }

    //MARK: - Internal API

    let sessionIdentifier: String
    let store: TransferStore
    let filesDirectory: URL

    func bodyFileURL(for id: TransferID) -> URL { filesDirectory.appending(component: "\(id.uuidString).body") }
    func stagedDownloadURL(for id: TransferID) -> URL { filesDirectory.appending(component: "\(id.uuidString).download") }
    func resumeDataURL(for id: TransferID) -> URL { filesDirectory.appending(component: "\(id.uuidString).resume") }

    func setControl(_ control: TransferControl) {
        state.withLock { $0.control = control }
    }

    /// Holds the system's background events completion handler on the main actor.
    let backgroundEvents = BackgroundEventsCompletion()

    /// Returns the existing task or creates one (used for new transfers and transfers restored after relaunch).
    @discardableResult
    func ensureTask(_ id: TransferID, kind: TransferKind, state taskState: TransferState = .running) -> TransferTask {
        state.withLock { state in
            if let task = state.tasks[id] {
                return task
            }
            let task = TransferTask(id: id, kind: kind, state: taskState, control: state.control)
            state.tasks[id] = task
            return task
        }
    }

    func task(_ id: TransferID) -> TransferTask? {
        state.withLock { $0.tasks[id] }
    }

    var allTasks: [TransferTask] {
        state.withLock { Array($0.tasks.values) }
    }

    func removeTask(_ id: TransferID) {
        state.withLock { _ = $0.tasks.removeValue(forKey: id) }
    }

    func removeAllTasks() {
        state.withLock { $0.tasks.removeAll() }
    }

    func setPausing(_ id: TransferID, _ isPausing: Bool) {
        state.withLock { state in
            if isPausing {
                state.pausing.insert(id)
            } else {
                state.pausing.remove(id)
            }
        }
    }

    //MARK: - URLSession callbacks

    func didSendBodyData(_ id: TransferID, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        task(id)?.reportProgress(TransferProgress(completedBytes: totalBytesSent, totalBytes: totalBytesExpectedToSend))
    }

    func didWriteData(_ id: TransferID, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        task(id)?.reportProgress(TransferProgress(completedBytes: totalBytesWritten, totalBytes: totalBytesExpectedToWrite))
    }

    /// Accumulates the server's response body for an upload.
    func didReceive(_ id: TransferID, data: Data) {
        state.withLock { $0.responseBodies[id, default: Data()].append(data) }
    }

    /// Moves the downloaded file out of the system's temporary location.  Must run before the delegate method returns.
    func didFinishDownloading(_ id: TransferID, location: URL) {
        let staged = stagedDownloadURL(for: id)
        try? FileManager.default.removeItem(at: staged)
        do {
            try FileManager.default.moveItem(at: location, to: staged)
            state.withLock { $0.stagedDownloads[id] = staged }
        } catch {
            // Leave `stagedDownloads` empty; completion reports the failure.
        }
    }

    /// Finalizes a transfer when the system reports task completion.
    func handleCompletion(_ id: TransferID, response: HTTPURLResponse?, error: (any Error)?) async {
        let (body, staged, wasPausing) = state.withLock { state in
            (state.responseBodies.removeValue(forKey: id),
             state.stagedDownloads.removeValue(forKey: id),
             state.pausing.remove(id) != nil)
        }

        // `pause()` already stored the resume data; the cancellation that produced it is not a failure.
        if wasPausing { return }

        let record = try? await store.fetch(id)

        // The system can fail a download with resume data (e.g. lost connectivity); keep it resumable instead of failing.
        if let error,
           record?.kind == .download,
           let resumeData = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
            await savePaused(id, resumeData: resumeData, record: record)
            return
        }

        let kind = record?.kind ?? (staged != nil ? .download : .upload)
        let task = ensureTask(id, kind: kind)

        let outcome: Result<TransferResponse, ServiceError>
        if let error {
            outcome = failure(error, record: record, response: response, body: body)
        } else if let response, (200...299).contains(response.statusCode) {
            if kind == .download {
                if let staged {
                    let finalURL = record?.destinationURL ?? staged
                    do {
                        if finalURL != staged {
                            try FileManager.default.createDirectory(at: finalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                            if FileManager.default.fileExists(atPath: finalURL.path(percentEncoded: false)) {
                                try FileManager.default.removeItem(at: finalURL)
                            }
                            try FileManager.default.moveItem(at: staged, to: finalURL)
                        }
                        outcome = .success(TransferResponse(statusCode: response.statusCode,
                                                            headers: HTTPHeader.headers(from: response),
                                                            body: nil,
                                                            fileURL: finalURL))
                    } catch {
                        outcome = failure(TransferError.storage("\(error)"), record: record, response: response)
                    }
                } else {
                    outcome = failure(TransferError.storage("The downloaded file could not be moved out of the system's temporary location."),
                                      record: record,
                                      response: response)
                }
            } else {
                outcome = .success(TransferResponse(statusCode: response.statusCode,
                                                    headers: HTTPHeader.headers(from: response),
                                                    body: body,
                                                    fileURL: nil))
            }
        } else if let response {
            outcome = failure(HellfireError.httpStatus(response.statusCode), record: record, response: response, body: body)
        } else {
            outcome = failure(HellfireError.invalidResponse, record: record, body: body)
        }

        // Clean up files Hellfire created and the bookkeeping row.
        if case .failure = outcome, let staged {
            try? FileManager.default.removeItem(at: staged)
        }
        if let record, record.ownsBodyFile, let bodyFileURL = record.bodyFileURL {
            try? FileManager.default.removeItem(at: bodyFileURL)
        }
        try? FileManager.default.removeItem(at: resumeDataURL(for: id))
        try? await store.delete(id)

        task.finish(outcome)
    }

    /// Called when the system has delivered every queued event for the background session.
    func didFinishEvents() {
        let backgroundEvents = self.backgroundEvents
        Task { @MainActor in
            backgroundEvents.fire()
        }
    }
}

/// Main-actor storage for the completion handler UIKit passes to
/// `application(_:handleEventsForBackgroundURLSession:completionHandler:)`.  Keeping it isolated to the main actor lets
/// the app hand over UIKit's plain (non-`Sendable`) closure directly.
@MainActor
internal final class BackgroundEventsCompletion: Sendable {

    nonisolated init() {}

    private var handler: (() -> Void)?

    func set(_ handler: @escaping () -> Void) {
        self.handler = handler
    }

    /// Calls and clears the handler.  Later calls do nothing until a new handler is set.
    func fire() {
        let handler = self.handler
        self.handler = nil
        handler?()
    }
}

/// The `URLSession` delegate for background transfers.  It only extracts values and forwards to the coordinator.
internal final class TransferSessionDelegate: NSObject, URLSessionDataDelegate, URLSessionDownloadDelegate, Sendable {

    init(coordinator: TransferCoordinator, challengeDelegate: ChallengeDelegate) {
        self.coordinator = coordinator
        self.challengeDelegate = challengeDelegate
    }

    private let coordinator: TransferCoordinator
    private let challengeDelegate: ChallengeDelegate

    private static func transferID(_ task: URLSessionTask) -> TransferID? {
        task.taskDescription.flatMap(UUID.init(uuidString:))
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64,
                    totalBytesExpectedToSend: Int64) {
        guard let id = Self.transferID(task) else { return }
        coordinator.didSendBodyData(id, totalBytesSent: totalBytesSent, totalBytesExpectedToSend: totalBytesExpectedToSend)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let id = Self.transferID(dataTask) else { return }
        coordinator.didReceive(id, data: data)
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard let id = Self.transferID(downloadTask) else { return }
        coordinator.didWriteData(id, totalBytesWritten: totalBytesWritten, totalBytesExpectedToWrite: totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = Self.transferID(downloadTask) else { return }
        coordinator.didFinishDownloading(id, location: location)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let id = Self.transferID(task) else { return }
        let response = task.response as? HTTPURLResponse
        let coordinator = self.coordinator
        Task {
            await coordinator.handleCompletion(id, response: response, error: error)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        coordinator.didFinishEvents()
    }

    func urlSession(_ session: URLSession,
                    didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        await challengeDelegate.urlSession(session, didReceive: challenge)
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        await challengeDelegate.urlSession(session, task: task, didReceive: challenge)
    }
}
