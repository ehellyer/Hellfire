//
//  TestSupport.swift
//  HellfireTests
//
//  Created by Ed Hellyer on 12/9/26.
//

import Foundation
import Synchronization
@testable import Hellfire

//MARK: - StubURLProtocol

/// A `URLProtocol` that serves canned responses.  Stubs are keyed by host so tests running in parallel never interfere:
/// each test registers a unique host with `StubURLProtocol.register(_:)`.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {

    struct Stub: Sendable {
        var statusCode: Int = 200
        var headers: [String: String] = [:]
        var body: Data = Data()
        var error: URLError?
        /// The body is delivered in this many chunks, producing multiple progress callbacks.
        var chunks: Int = 1
    }

    typealias Handler = @Sendable (URLRequest) -> Stub

    private static let handlers = Mutex<[String: Handler]>([:])
    private static let recorded = Mutex<[String: [URLRequest]]>([:])

    /// Registers a handler for a new unique host and returns the host's base URL.
    static func register(_ handler: @escaping Handler) -> URL {
        let host = "\(UUID().uuidString.lowercased()).hellfire.test"
        handlers.withLock { $0[host] = handler }
        return URL(string: "https://\(host)")!
    }

    /// The requests received for the host of `url`.
    static func requests(for url: URL) -> [URLRequest] {
        recorded.withLock { $0[url.host() ?? ""] ?? [] }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host() else { return false }
        return handlers.withLock { $0[host] != nil }
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url, let host = url.host(),
              let handler = Self.handlers.withLock({ $0[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        Self.recorded.withLock { $0[host, default: []].append(request) }

        let stub = handler(request)
        if let error = stub.error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }

        var headers = stub.headers
        headers["Content-Length"] = "\(stub.body.count)"
        let response = HTTPURLResponse(url: url, statusCode: stub.statusCode, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)

        let chunkSize = max(1, Int((Double(stub.body.count) / Double(max(1, stub.chunks))).rounded(.up)))
        var offset = 0
        while offset < stub.body.count {
            let end = min(stub.body.count, offset + chunkSize)
            client?.urlProtocol(self, didLoad: stub.body.subdata(in: offset..<end))
            offset = end
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { }

    /// An ephemeral configuration that routes requests through the stub.
    static func sessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return configuration
    }
}

//MARK: - Test doubles

/// A `CacheStore` that records whether each call happened on the main thread.
final class SpyCacheStore: CacheStore {

    struct Call: Sendable {
        let key: String
        let onMainThread: Bool
    }

    private let storage = Mutex<(data: [String: Data], stores: [Call], loads: [Call])>(([:], [], []))

    var stores: [Call] { storage.withLock { $0.stores } }
    var loads: [Call] { storage.withLock { $0.loads } }

    func store(_ data: Data, forKey key: String, policy: CachePolicyType) {
        let call = Call(key: key, onMainThread: Thread.isMainThread)
        storage.withLock {
            $0.data[key] = data
            $0.stores.append(call)
        }
    }

    func load(forKey key: String, policy: CachePolicyType) -> Data? {
        let call = Call(key: key, onMainThread: Thread.isMainThread)
        return storage.withLock {
            $0.loads.append(call)
            return $0.data[key]
        }
    }

    func clear(policy: CachePolicyType) {
        storage.withLock { $0.data.removeAll() }
    }

    func clearAll() {
        storage.withLock { $0.data.removeAll() }
    }
}

/// Records every observer callback.
final class RecordingObserver: ResponseObserver {

    private let storage = Mutex<(responses: [DataResponse], errors: [ServiceError])>(([], []))

    var responses: [DataResponse] { storage.withLock { $0.responses } }
    var errors: [ServiceError] { storage.withLock { $0.errors } }

    func didReceive(_ response: DataResponse, for request: NetworkRequest) async {
        storage.withLock { $0.responses.append(response) }
    }

    func didFail(_ error: ServiceError, for request: NetworkRequest) async {
        storage.withLock { $0.errors.append(error) }
    }
}

/// Adds a fixed header to every request.
struct HeaderInterceptor: RequestInterceptor {
    let header: HTTPHeader

    func adapt(_ urlRequest: URLRequest, for request: NetworkRequest) async throws -> URLRequest {
        var urlRequest = urlRequest
        urlRequest.setValue(header.value, forHTTPHeaderField: header.name)
        return urlRequest
    }
}

/// Always fails.
struct FailingInterceptor: RequestInterceptor {
    struct Failure: Error {}

    func adapt(_ urlRequest: URLRequest, for request: NetworkRequest) async throws -> URLRequest {
        throw Failure()
    }
}

//MARK: - Helpers

/// Creates a unique, empty temporary directory.
func makeTemporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appending(component: "HellfireTests")
        .appending(component: UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Creates a session whose requests are served by `StubURLProtocol`.
func makeStubSession(cacheStore: (any CacheStore)? = nil,
                     interceptors: [any RequestInterceptor] = [],
                     observers: [any ResponseObserver] = []) -> HellfireSession {
    HellfireSession(configuration: .init(interceptors: interceptors,
                                         observers: observers,
                                         cacheStore: cacheStore,
                                         urlSessionConfiguration: StubURLProtocol.sessionConfiguration()))
}

/// Loads a file from the test bundle's `TestData`.
func testData(_ name: String, _ ext: String) throws -> Data {
    guard let url = Bundle.module.url(forResource: name, withExtension: ext) else {
        throw CocoaError(.fileNoSuchFile)
    }
    return try Data(contentsOf: url)
}

/// Polls `condition` until it is true or the timeout expires.
func waitUntil(timeout: Duration = .seconds(5), _ condition: @Sendable () async -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return await condition()
}
