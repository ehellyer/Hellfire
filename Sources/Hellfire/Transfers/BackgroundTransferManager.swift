//
//  BackgroundTransferManager.swift
//  Hellfire
//
//  Created by Ed Hellyer on 12/9/26.
//

import Foundation
import Synchronization

/// Runs large uploads and downloads on a background `URLSession` so they continue while the app is suspended or terminated.
///
/// Create one manager per background session identifier, early in the app's launch, and keep it alive:
///
/// ```swift
/// let transfers = try BackgroundTransferManager(configuration: .init(identifier: "com.example.app.transfers"))
///
/// // After a relaunch, rebuild handles for transfers that were in flight.
/// let restored = try await transfers.reconnect()
///
/// // Start a transfer.
/// let task = try await transfers.download(request, to: destinationURL)
/// for await event in task.events { ... }
/// ```
///
/// When iOS relaunches the app to deliver background events, forward the completion handler:
///
/// ```swift
/// func application(_ application: UIApplication,
///                  handleEventsForBackgroundURLSession identifier: String,
///                  completionHandler: @escaping () -> Void) {
///     guard identifier == transfers.identifier else { return }
///     transfers.setBackgroundEventsCompletionHandler(completionHandler)
/// }
/// ```
///
/// Storage: the transfer database lives in `Application Support` (in `Caches` on tvOS, which has no persistent local storage);
/// upload bodies, staged downloads and resume data live in `Caches`.
public final class BackgroundTransferManager: Sendable {

    /// The configuration of a `BackgroundTransferManager`.
    public struct Configuration: Sendable {

        /// Creates a configuration.
        /// - Parameters:
        ///   - identifier: The background session identifier.  It must be unique among live managers in the process.
        ///   - defaultHeaders: Headers added to every request.  A request's own headers take precedence.
        ///   - interceptors: Adapt each request before the transfer starts.
        ///   - challengeHandler: Answers authentication challenges.
        ///   - storageRoot: Replaces the system base directories for the database and files (tests, app group containers).
        ///   - isDiscretionary: Lets the system schedule transfers for optimal performance (e.g. on Wi-Fi and power).
        ///   - allowsCellularAccess: Whether transfers may use cellular networks.
        public init(identifier: String,
                    defaultHeaders: [HTTPHeader] = [.defaultUserAgent],
                    interceptors: [any RequestInterceptor] = [],
                    challengeHandler: (any AuthenticationChallengeHandler)? = nil,
                    storageRoot: URL? = nil,
                    isDiscretionary: Bool = false,
                    allowsCellularAccess: Bool = true) {
            self.identifier = identifier
            self.defaultHeaders = defaultHeaders
            self.interceptors = interceptors
            self.challengeHandler = challengeHandler
            self.storageRoot = storageRoot
            self.isDiscretionary = isDiscretionary
            self.allowsCellularAccess = allowsCellularAccess
        }

        public var identifier: String
        public var defaultHeaders: [HTTPHeader]
        public var interceptors: [any RequestInterceptor]
        public var challengeHandler: (any AuthenticationChallengeHandler)?
        public var storageRoot: URL?
        public var isDiscretionary: Bool
        public var allowsCellularAccess: Bool
    }

    /// Creates a manager backed by a background `URLSession`.
    /// - Throws: `TransferError.duplicateSessionIdentifier` if another live manager uses the identifier, or
    ///   `TransferError.storage` if the database cannot be opened.
    public convenience init(configuration: Configuration) throws {
        let sessionConfiguration = URLSessionConfiguration.background(withIdentifier: configuration.identifier)
        sessionConfiguration.isDiscretionary = configuration.isDiscretionary
        sessionConfiguration.allowsCellularAccess = configuration.allowsCellularAccess
        sessionConfiguration.sessionSendsLaunchEvents = true
        try self.init(configuration: configuration, urlSessionConfiguration: sessionConfiguration)
    }

    /// Creates a manager with an explicit `URLSessionConfiguration` (tests use an ephemeral configuration with stubbed protocols).
    init(configuration: Configuration, urlSessionConfiguration: URLSessionConfiguration) throws {
        let identifier = configuration.identifier
        let claimed = Self.activeIdentifiers.withLock { $0.insert(identifier).inserted }
        guard claimed else {
            throw TransferError.duplicateSessionIdentifier(identifier)
        }

        do {
            let folder = Self.folderName(for: identifier)
            let supportDirectory = try HellfireStorage.directory(for: .support,
                                                                 root: configuration.storageRoot,
                                                                 components: ["Transfers", folder])
            let filesDirectory = try HellfireStorage.directory(for: .caches,
                                                               root: configuration.storageRoot,
                                                               components: ["TransferFiles", folder])
            let legacyURL = (identifier == TransferStore.legacySessionIdentifier && configuration.storageRoot == nil)
                ? Self.legacyDatabaseURL
                : nil
            let store = try TransferStore(databaseURL: supportDirectory.appending(component: "Transfers.sqlite"),
                                          legacyDatabaseURL: legacyURL)
            self.coordinator = TransferCoordinator(sessionIdentifier: identifier, store: store, filesDirectory: filesDirectory)
        } catch {
            Self.activeIdentifiers.withLock { _ = $0.remove(identifier) }
            throw TransferError.storage("\(error)")
        }

        self.configuration = configuration
        let delegate = TransferSessionDelegate(coordinator: coordinator,
                                               challengeDelegate: ChallengeDelegate(handler: configuration.challengeHandler))
        self.urlSession = URLSession(configuration: urlSessionConfiguration, delegate: delegate, delegateQueue: nil)

        coordinator.setControl(TransferControl(
            cancel: { [weak self] id in await self?.cancel(id) },
            pause: { [weak self] id in
                guard let self else { throw TransferError.invalidated }
                try await self.pause(id)
            },
            resume: { [weak self] id in
                guard let self else { throw TransferError.invalidated }
                try await self.resume(id)
            }))
    }

    deinit {
        Self.activeIdentifiers.withLock { _ = $0.remove(configuration.identifier) }
        // Releases the delegate.  For background sessions, transfers already handed to the system keep running.
        urlSession.finishTasksAndInvalidate()
    }

    //MARK: - Private API

    /// Identifiers of live managers.  Two `URLSession`s with the same background identifier is undefined behavior.
    private static let activeIdentifiers = Mutex<Set<String>>([])

    /// The Hellfire 4.x metadata database location (`Documents/<process name>/HellfireMetaData.sqlite`).
    private static var legacyDatabaseURL: URL? {
        guard HellfireStorage.supportsPersistentStorage else { return nil }
        return URL.documentsDirectory
            .appending(component: ProcessInfo.processInfo.processName)
            .appending(component: "HellfireMetaData.sqlite")
    }

    private static func folderName(for identifier: String) -> String {
        identifier.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? String($0) : "_" }.joined()
    }

    private let configuration: Configuration
    private let urlSession: URLSession
    private let coordinator: TransferCoordinator

    private func urlTask(for id: TransferID) async -> URLSessionTask? {
        await urlSession.allTasks.first { $0.taskDescription == id.uuidString }
    }

    /// Builds the request, persists the record, then starts the task.
    private func start(_ kind: TransferKind,
                       request: NetworkRequest,
                       id: TransferID = UUID(),
                       bodyFileURL: URL? = nil,
                       ownsBodyFile: Bool = false,
                       destinationURL: URL? = nil) async throws -> TransferTask {
        var urlRequest = request.urlRequest(defaultHeaders: configuration.defaultHeaders)
        urlRequest.httpBody = nil  // Background sessions only support file-based upload bodies.
        do {
            for interceptor in configuration.interceptors {
                urlRequest = try await interceptor.adapt(urlRequest, for: request)
            }
        } catch {
            if ownsBodyFile, let bodyFileURL {
                try? FileManager.default.removeItem(at: bodyFileURL)
            }
            throw ServiceError(requestURL: request.url, error: error, statusCode: nil, responseBody: nil)
        }

        let urlTask: URLSessionTask
        if kind == .upload, let bodyFileURL {
            urlTask = urlSession.uploadTask(with: urlRequest, fromFile: bodyFileURL)
        } else {
            urlTask = urlSession.downloadTask(with: urlRequest)
        }
        urlTask.taskDescription = id.uuidString

        let now = Date()
        let record = TransferRecord(id: id,
                                    sessionIdentifier: configuration.identifier,
                                    taskIdentifier: urlTask.taskIdentifier,
                                    kind: kind,
                                    state: .running,
                                    url: request.url,
                                    bodyFileURL: bodyFileURL,
                                    ownsBodyFile: ownsBodyFile,
                                    destinationURL: destinationURL,
                                    resumeDataURL: nil,
                                    createdDate: now,
                                    updatedDate: now)
        do {
            try await coordinator.store.save(record)
        } catch {
            urlTask.cancel()
            throw TransferError.storage("\(error)")
        }

        let task = coordinator.ensureTask(id, kind: kind)
        urlTask.resume()
        return task
    }

    //MARK: - Internal API

    var store: TransferStore { coordinator.store }

    var transferCoordinator: TransferCoordinator { coordinator }

    //MARK: - Public API

    /// The background session identifier.
    public var identifier: String { configuration.identifier }

    /// Uploads an existing file.  The file must remain in place until the transfer finishes; Hellfire does not delete it.
    /// - Parameters:
    ///   - fileURL: The file to send as the request body.
    ///   - request: The destination; typically `.put` or `.post`, e.g. a presigned URL.
    public func upload(fileURL: URL, to request: NetworkRequest) async throws -> TransferTask {
        try await start(.upload, request: request, bodyFileURL: fileURL)
    }

    /// Uploads in-memory data.  The data is written to a temporary file first, because background sessions only upload files.
    public func upload(data: Data, to request: NetworkRequest) async throws -> TransferTask {
        let id = UUID()
        let bodyFileURL = coordinator.bodyFileURL(for: id)
        do {
            try data.write(to: bodyFileURL, options: .atomic)
        } catch {
            throw TransferError.storage("\(error)")
        }
        return try await start(.upload, request: request, id: id, bodyFileURL: bodyFileURL, ownsBodyFile: true)
    }

    /// Encodes the multipart form to a temporary file (streaming, so memory use stays small) and uploads it.
    public func upload(multipart form: sending MultipartFormData, to request: NetworkRequest) async throws -> TransferTask {
        let id = UUID()
        let bodyFileURL = coordinator.bodyFileURL(for: id)
        try? FileManager.default.removeItem(at: bodyFileURL)
        try form.writeEncodedData(to: bodyFileURL)

        var request = request
        request.headers.removeAll { $0.name.caseInsensitiveCompare("Content-Type") == .orderedSame }
        request.headers.append(form.contentType)
        return try await start(.upload, request: request, id: id, bodyFileURL: bodyFileURL, ownsBodyFile: true)
    }

    /// Downloads to `destination`, replacing any existing file there when the download completes.
    public func download(_ request: NetworkRequest, to destination: URL) async throws -> TransferTask {
        try await start(.download, request: request, destinationURL: destination)
    }

    /// Returns the handles for all known transfers, including finished ones not yet removed with `remove(_:)`.
    public func transfers() -> [TransferTask] {
        coordinator.allTasks
    }

    /// Returns the handle for the transfer, if known.
    public func transfer(_ id: TransferID) -> TransferTask? {
        coordinator.task(id)
    }

    /// Forgets a finished transfer's handle.
    public func remove(_ id: TransferID) {
        coordinator.removeTask(id)
    }

    /// Rebuilds handles after a relaunch by matching persisted records with the tasks the system still knows about.
    ///
    /// - Records with a live system task become running handles.
    /// - Paused downloads become paused handles (call `resume()`).
    /// - Running records the system no longer knows about finish with `TransferError.interrupted`.
    /// - System tasks without a record (e.g. the database was purged on tvOS) are adopted.
    @discardableResult
    public func reconnect() async throws -> [TransferTask] {
        let liveTasks = await urlSession.allTasks
        let records: [TransferRecord]
        do {
            records = try await coordinator.store.fetchAll(sessionIdentifier: configuration.identifier)
        } catch {
            throw TransferError.storage("\(error)")
        }
        let recordsByID = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var liveIDs = Set<TransferID>()
        for urlTask in liveTasks {
            guard let id = urlTask.taskDescription.flatMap(UUID.init(uuidString:)) else { continue }
            liveIDs.insert(id)
            let kind: TransferKind = (urlTask is URLSessionDownloadTask) ? .download : .upload
            var record = recordsByID[id] ?? TransferRecord(id: id,
                                                           sessionIdentifier: configuration.identifier,
                                                           taskIdentifier: nil,
                                                           kind: kind,
                                                           state: .running,
                                                           url: urlTask.originalRequest?.url,
                                                           bodyFileURL: nil,
                                                           ownsBodyFile: false,
                                                           destinationURL: nil,
                                                           resumeDataURL: nil,
                                                           createdDate: Date(),
                                                           updatedDate: Date())
            record.taskIdentifier = urlTask.taskIdentifier
            record.state = .running
            try? await coordinator.store.save(record)
            coordinator.ensureTask(id, kind: record.kind)
        }

        for record in records where liveIDs.contains(record.id) == false {
            switch record.state {
                case .paused:
                    coordinator.ensureTask(record.id, kind: record.kind, state: .paused)
                case .running, .completed, .failed:
                    let task = coordinator.ensureTask(record.id, kind: record.kind)
                    if record.ownsBodyFile, let bodyFileURL = record.bodyFileURL {
                        try? FileManager.default.removeItem(at: bodyFileURL)
                    }
                    try? await coordinator.store.delete(record.id)
                    task.finish(.failure(ServiceError(requestURL: record.url,
                                                      error: TransferError.interrupted(record.id),
                                                      statusCode: nil,
                                                      responseBody: nil)))
            }
        }
        return coordinator.allTasks
    }

    /// Cancels the transfer.
    public func cancel(_ id: TransferID) async {
        if let urlTask = await urlTask(for: id) {
            urlTask.cancel()
            return
        }

        // A paused download has no system task; finish it here.
        let record = try? await coordinator.store.fetch(id)
        if record != nil {
            try? FileManager.default.removeItem(at: coordinator.resumeDataURL(for: id))
            try? await coordinator.store.delete(id)
        }
        coordinator.task(id)?.finish(.failure(ServiceError(requestURL: record?.url,
                                                           error: URLError(.cancelled),
                                                           statusCode: nil,
                                                           responseBody: nil)))
    }

    /// Pauses a running download and persists its resume data.
    public func pause(_ id: TransferID) async throws {
        guard let record = try await coordinator.store.fetch(id) else {
            throw TransferError.transferNotFound(id)
        }
        guard record.kind == .download else {
            throw TransferError.notADownload(id)
        }
        guard let downloadTask = await urlTask(for: id) as? URLSessionDownloadTask else {
            throw TransferError.transferNotFound(id)
        }

        coordinator.setPausing(id, true)
        guard let resumeData = await downloadTask.cancelByProducingResumeData() else {
            // The server does not support resuming; the cancellation finishes the transfer as cancelled.
            coordinator.setPausing(id, false)
            await coordinator.handleCompletion(id, response: downloadTask.response as? HTTPURLResponse, error: URLError(.cancelled))
            throw TransferError.noResumeData(id)
        }

        let resumeURL = coordinator.resumeDataURL(for: id)
        do {
            try resumeData.write(to: resumeURL, options: .atomic)
            var paused = record
            paused.state = .paused
            paused.resumeDataURL = resumeURL
            try await coordinator.store.save(paused)
        } catch {
            throw TransferError.storage("\(error)")
        }
        coordinator.ensureTask(id, kind: .download).reportPaused()
    }

    /// Resumes a paused download from its stored resume data.
    public func resume(_ id: TransferID) async throws {
        guard var record = try await coordinator.store.fetch(id) else {
            throw TransferError.transferNotFound(id)
        }
        guard record.kind == .download else {
            throw TransferError.notADownload(id)
        }
        guard let resumeURL = record.resumeDataURL,
              let resumeData = try? Data(contentsOf: resumeURL) else {
            throw TransferError.noResumeData(id)
        }

        let downloadTask = urlSession.downloadTask(withResumeData: resumeData)
        downloadTask.taskDescription = id.uuidString
        record.taskIdentifier = downloadTask.taskIdentifier
        record.state = .running
        record.resumeDataURL = nil
        try await coordinator.store.save(record)
        try? FileManager.default.removeItem(at: resumeURL)

        coordinator.setPausing(id, false)
        coordinator.ensureTask(id, kind: .download).reportResumed()
        downloadTask.resume()
    }

    /// Stores the completion handler from `application(_:handleEventsForBackgroundURLSession:completionHandler:)` (or a
    /// continuation resume from SwiftUI's `.backgroundTask(.urlSession(_:))`).
    /// Hellfire calls it on the main actor once the system has delivered every queued event for this session.
    @MainActor
    public func setBackgroundEventsCompletionHandler(_ handler: @escaping () -> Void) {
        coordinator.backgroundEvents.set(handler)
    }

    /// Cancels all transfers and invalidates the session.  The identifier becomes available for a new manager.
    public func invalidate() {
        urlSession.invalidateAndCancel()
        coordinator.removeAllTasks()
        Self.activeIdentifiers.withLock { _ = $0.remove(configuration.identifier) }
    }
}
