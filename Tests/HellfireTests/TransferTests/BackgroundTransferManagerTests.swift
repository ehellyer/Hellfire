//
//  BackgroundTransferManagerTests.swift
//  HellfireTests
//
//  Created by Ed Hellyer on 12/9/26.
//

import Foundation
import Synchronization
import Testing
@testable import Hellfire

/// Background `URLSession`s cannot run inside a test bundle, so these tests drive the manager with an ephemeral session routed
/// through `StubURLProtocol`, and exercise relaunch/resume logic through the coordinator and store directly.
@Suite("BackgroundTransferManager")
struct BackgroundTransferManagerTests {

    private func makeManager(identifier: String = "test.\(UUID().uuidString)",
                             interceptors: [any RequestInterceptor] = []) throws -> BackgroundTransferManager {
        try BackgroundTransferManager(configuration: .init(identifier: identifier,
                                                           interceptors: interceptors,
                                                           storageRoot: try makeTemporaryDirectory()),
                                      urlSessionConfiguration: StubURLProtocol.sessionConfiguration())
    }

    //MARK: - Defect 6: background identifiers must be unique

    @Test("A second live manager with the same identifier throws")
    func duplicateIdentifier() throws {
        let identifier = "dup.\(UUID().uuidString)"
        let first = try makeManager(identifier: identifier)

        #expect(throws: TransferError.duplicateSessionIdentifier(identifier)) {
            _ = try makeManager(identifier: identifier)
        }
        withExtendedLifetime(first) {}
    }

    @Test("The identifier is released by invalidate() and by deinit")
    func identifierReleased() throws {
        let identifier = "release.\(UUID().uuidString)"
        let first = try makeManager(identifier: identifier)
        first.invalidate()
        var second: BackgroundTransferManager? = try makeManager(identifier: identifier)
        #expect(second != nil)
        second = nil
        _ = try makeManager(identifier: identifier)
    }

    //MARK: - Defect 7: upload responses are delivered

    @Test("upload(data:) returns the server's response body and cleans up its temp file")
    func uploadData() async throws {
        let base = StubURLProtocol.register { request in
            .init(statusCode: 201, headers: ["X-Upload": "ok"], body: Data(#"{"id":"abc"}"#.utf8))
        }
        let manager = try makeManager()

        let task = try await manager.upload(data: Data(repeating: 1, count: 4_096),
                                            to: NetworkRequest(url: base.appending(path: "upload"), method: .put))
        let response = try await task.result().get()

        #expect(response.statusCode == 201)
        #expect(response.body == Data(#"{"id":"abc"}"#.utf8))
        #expect(response.headers.contains { $0.name == "X-Upload" })
        #expect(task.state == .completed)
        #expect(FileManager.default.fileExists(atPath: manager.transferCoordinator.bodyFileURL(for: task.id).path(percentEncoded: false)) == false)
        #expect(try await manager.store.fetch(task.id) == nil)

        let sent = try #require(StubURLProtocol.requests(for: base).first)
        #expect(sent.httpMethod == "PUT")
    }

    @Test("upload(fileURL:) leaves the caller's file in place")
    func uploadFileKeepsFile() async throws {
        let base = StubURLProtocol.register { _ in .init() }
        let manager = try makeManager()
        let file = try makeTemporaryDirectory().appending(component: "payload.bin")
        try Data(repeating: 9, count: 100).write(to: file)

        let task = try await manager.upload(fileURL: file, to: NetworkRequest(url: base, method: .post))
        _ = try await task.result().get()

        #expect(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
    }

    @Test("Multipart uploads send a multipart Content-Type with the form's boundary")
    func multipartUpload() async throws {
        let base = StubURLProtocol.register { _ in .init(body: Data("done".utf8)) }
        let manager = try makeManager()
        let form = MultipartFormData(boundary: "test-boundary")
        form.append(Data("caption".utf8), withName: "caption")
        form.append(try testData("Dog", "jpeg"), withName: "file", fileName: "Dog.jpeg", mimeType: "image/jpeg")

        let task = try await manager.upload(multipart: form,
                                            to: NetworkRequest(url: base, method: .post, headers: [.contentType.applicationJSON]))
        let response = try await task.result().get()

        #expect(response.body == Data("done".utf8))
        let sent = try #require(StubURLProtocol.requests(for: base).first)
        #expect(sent.value(forHTTPHeaderField: "Content-Type") == "multipart/form-data; boundary=test-boundary")
    }

    @Test("Upload failures carry status code and response body")
    func uploadFailure() async throws {
        let base = StubURLProtocol.register { _ in .init(statusCode: 413, body: Data("too large".utf8)) }
        let manager = try makeManager()

        let task = try await manager.upload(data: Data("x".utf8), to: NetworkRequest(url: base, method: .post))
        let result = await task.result()

        guard case .failure(let error) = result else {
            Issue.record("Expected failure")
            return
        }
        #expect(error.statusCode == 413)
        #expect(error.responseBody == Data("too large".utf8))
        #expect(task.state == .failed)
    }

    @Test("The coordinator accumulates upload response bodies delivered in chunks")
    func coordinatorAccumulatesBody() async throws {
        let manager = try makeManager()
        let coordinator = manager.transferCoordinator
        let id = UUID()
        let task = coordinator.ensureTask(id, kind: .upload)

        coordinator.didReceive(id, data: Data("hello ".utf8))
        coordinator.didReceive(id, data: Data("world".utf8))
        let response = HTTPURLResponse(url: URL(string: "https://example.com")!, statusCode: 200, httpVersion: nil, headerFields: nil)
        await coordinator.handleCompletion(id, response: response, error: nil)

        #expect(try await task.result().get().body == Data("hello world".utf8))
    }

    //MARK: - Downloads

    @Test("download moves the file to the destination and reports increasing progress")
    func download() async throws {
        let payload = Data((0..<50_000).map { UInt8($0 % 251) })
        let base = StubURLProtocol.register { _ in .init(body: payload, chunks: 5) }
        let manager = try makeManager()
        let destination = try makeTemporaryDirectory().appending(components: "nested", "file.bin")

        let task = try await manager.download(NetworkRequest(url: base, method: .get), to: destination)

        var progress: [Int64] = []
        var completed = false
        for await event in task.events {
            switch event {
                case .progress(let value):
                    progress.append(value.completedBytes)
                case .completed(let result):
                    completed = true
                    let response = try result.get()
                    #expect(response.fileURL == destination)
                case .paused, .resumed:
                    break
            }
        }

        #expect(completed)
        #expect(progress == progress.sorted())
        #expect(progress.last == Int64(payload.count))
        #expect(try Data(contentsOf: destination) == payload)
    }

    @Test("A download that the system fails with resume data becomes paused and resumable")
    func systemResumeData() async throws {
        let manager = try makeManager()
        let coordinator = manager.transferCoordinator
        let id = UUID()
        let record = TransferRecord(id: id, sessionIdentifier: manager.identifier, taskIdentifier: 1, kind: .download,
                                    state: .running, url: URL(string: "https://example.com/big"), bodyFileURL: nil,
                                    ownsBodyFile: false, destinationURL: nil, resumeDataURL: nil,
                                    createdDate: Date(), updatedDate: Date())
        try await manager.store.save(record)
        let task = coordinator.ensureTask(id, kind: .download)

        let error = NSError(domain: NSURLErrorDomain,
                            code: NSURLErrorNetworkConnectionLost,
                            userInfo: [NSURLSessionDownloadTaskResumeData: Data("resume-me".utf8)])
        await coordinator.handleCompletion(id, response: nil, error: error)

        #expect(task.state == .paused)
        let saved = try #require(try await manager.store.fetch(id))
        #expect(saved.state == .paused)
        let resumeURL = try #require(saved.resumeDataURL)
        #expect(try Data(contentsOf: resumeURL) == Data("resume-me".utf8))
    }

    @Test("resume() without resume data throws noResumeData; uploads cannot be paused")
    func resumeErrors() async throws {
        let manager = try makeManager()
        let id = UUID()
        try await manager.store.save(TransferRecord(id: id, sessionIdentifier: manager.identifier, taskIdentifier: nil,
                                                    kind: .download, state: .paused, url: nil, bodyFileURL: nil,
                                                    ownsBodyFile: false, destinationURL: nil, resumeDataURL: nil,
                                                    createdDate: Date(), updatedDate: Date()))
        await #expect(throws: TransferError.noResumeData(id)) {
            try await manager.resume(id)
        }

        let uploadID = UUID()
        try await manager.store.save(TransferRecord(id: uploadID, sessionIdentifier: manager.identifier, taskIdentifier: nil,
                                                    kind: .upload, state: .running, url: nil, bodyFileURL: nil,
                                                    ownsBodyFile: false, destinationURL: nil, resumeDataURL: nil,
                                                    createdDate: Date(), updatedDate: Date()))
        await #expect(throws: TransferError.notADownload(uploadID)) {
            try await manager.pause(uploadID)
        }
        let unknownID = UUID()
        await #expect(throws: TransferError.transferNotFound(unknownID)) {
            try await manager.pause(unknownID)
        }
    }

    @Test("Cancelling a paused download finishes it as cancelled and removes its record")
    func cancelPaused() async throws {
        let manager = try makeManager()
        let id = UUID()
        try await manager.store.save(TransferRecord(id: id, sessionIdentifier: manager.identifier, taskIdentifier: nil,
                                                    kind: .download, state: .paused, url: nil, bodyFileURL: nil,
                                                    ownsBodyFile: false, destinationURL: nil, resumeDataURL: nil,
                                                    createdDate: Date(), updatedDate: Date()))
        let task = manager.transferCoordinator.ensureTask(id, kind: .download, state: .paused)

        await task.cancel()

        guard case .failure(let error) = await task.result() else {
            Issue.record("Expected cancellation")
            return
        }
        #expect(error.isRequestCancelled)
        #expect(try await manager.store.fetch(id) == nil)
    }

    //MARK: - Relaunch

    @Test("reconnect() restores paused downloads and fails running transfers the system no longer knows")
    func reconnect() async throws {
        let manager = try makeManager()
        let pausedID = UUID()
        let lostID = UUID()
        let bodyFile = try makeTemporaryDirectory().appending(component: "lost.body")
        try Data("x".utf8).write(to: bodyFile)

        try await manager.store.save(TransferRecord(id: pausedID, sessionIdentifier: manager.identifier, taskIdentifier: 3,
                                                    kind: .download, state: .paused, url: nil, bodyFileURL: nil,
                                                    ownsBodyFile: false, destinationURL: nil, resumeDataURL: nil,
                                                    createdDate: Date(), updatedDate: Date()))
        try await manager.store.save(TransferRecord(id: lostID, sessionIdentifier: manager.identifier, taskIdentifier: 4,
                                                    kind: .upload, state: .running, url: URL(string: "https://example.com"),
                                                    bodyFileURL: bodyFile, ownsBodyFile: true, destinationURL: nil,
                                                    resumeDataURL: nil, createdDate: Date(), updatedDate: Date()))

        let restored = try await manager.reconnect()

        #expect(Set(restored.map(\.id)) == [pausedID, lostID])
        #expect(manager.transfer(pausedID)?.state == .paused)

        let lost = try #require(manager.transfer(lostID))
        guard case .failure(let error) = await lost.result() else {
            Issue.record("Expected the lost transfer to fail")
            return
        }
        #expect(error.error as? TransferError == .interrupted(lostID))
        #expect(FileManager.default.fileExists(atPath: bodyFile.path(percentEncoded: false)) == false)
        #expect(try await manager.store.fetch(lostID) == nil)
    }

    @Test("Completion for a transfer with no live handle (relaunch before reconnect) is still observable")
    func completionWithoutHandle() async throws {
        let manager = try makeManager()
        let id = UUID()
        let response = HTTPURLResponse(url: URL(string: "https://example.com")!, statusCode: 200, httpVersion: nil, headerFields: nil)

        await manager.transferCoordinator.handleCompletion(id, response: response, error: nil)

        let task = try #require(manager.transfer(id))
        #expect(task.state == .completed)
        manager.remove(id)
        #expect(manager.transfer(id) == nil)
    }

    @Test("The background events completion handler runs on the main actor once")
    @MainActor
    func backgroundEventsHandler() async throws {
        let manager = try makeManager()
        let calls = CallCounter()

        // Mirrors UIApplicationDelegate, which receives a plain, non-Sendable `() -> Void`.  This must compile.
        @MainActor
        func handleEventsForBackgroundURLSession(completionHandler: @escaping () -> Void) {
            manager.setBackgroundEventsCompletionHandler(completionHandler)
        }
        handleEventsForBackgroundURLSession {
            MainActor.assertIsolated()
            calls.increment()
        }

        manager.transferCoordinator.didFinishEvents()
        manager.transferCoordinator.didFinishEvents()

        #expect(await waitUntil { calls.count == 1 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(calls.count == 1)
    }

    @Test("Interceptor failures throw and remove the temporary body file")
    func interceptorFailure() async throws {
        let base = StubURLProtocol.register { _ in .init() }
        let manager = try makeManager(interceptors: [FailingInterceptor()])

        await #expect(throws: ServiceError.self) {
            _ = try await manager.upload(data: Data("x".utf8), to: NetworkRequest(url: base, method: .post))
        }
        #expect(StubURLProtocol.requests(for: base).isEmpty)
        #expect(manager.transfers().isEmpty)
    }

    @Test("Multiple event subscribers each receive completion; late subscribers get it immediately")
    func multicastEvents() async throws {
        let task = TransferTask(id: UUID(), kind: .upload, control: .detached)
        let first = task.events
        let second = task.events

        task.reportProgress(TransferProgress(completedBytes: 5, totalBytes: 10))
        task.finish(.success(TransferResponse(statusCode: 200, headers: [], body: nil, fileURL: nil)))

        for stream in [first, second, task.events] {
            var last: TransferEvent?
            for await event in stream { last = event }
            guard case .completed(.success)? = last else {
                Issue.record("Expected completion as the last event")
                return
            }
        }
        #expect(task.progress.fractionCompleted == 0.5)
    }
}

/// A thread-safe counter for callbacks.
final class CallCounter: Sendable {
    private let value = Mutex(0)
    var count: Int { value.withLock { $0 } }
    func increment() { value.withLock { $0 += 1 } }
}
