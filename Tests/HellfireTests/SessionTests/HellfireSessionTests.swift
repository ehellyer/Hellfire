//
//  HellfireSessionTests.swift
//  HellfireTests
//
//  Created by Ed Hellyer on 12/9/26.
//

import Foundation
import Testing
@testable import Hellfire

@Suite("HellfireSession")
struct HellfireSessionTests {

    private let personJSON = Data(#"{"first_Name":"Ed","last_Name":"Hellyer","birthdate":"1970-01-01"}"#.utf8)

    //MARK: - Success paths

    @Test("data(for:) returns body, status and headers for 2xx")
    func dataSuccess() async throws {
        let base = StubURLProtocol.register { _ in .init(statusCode: 201, headers: ["X-Test": "yes"], body: Data("hello".utf8)) }
        let session = makeStubSession()

        let response = try await session.data(for: NetworkRequest(url: base.appending(path: "a"), method: .get))

        #expect(response.statusCode == 201)
        #expect(response.body == Data("hello".utf8))
        #expect(response.isCached == false)
        #expect(response.headers.contains { $0.name == "X-Test" && $0.value == "yes" })
    }

    @Test("decode(_:as:) decodes the response body")
    func decodeSuccess() async throws {
        let body = personJSON
        let base = StubURLProtocol.register { _ in .init(body: body) }
        let session = makeStubSession()

        let response = try await session.decode(NetworkRequest(url: base, method: .get), as: Person.self)

        #expect(response.value.firstName == "Ed")
        #expect(response.statusCode == 200)
    }

    @Test("Default and request headers are sent; request headers win")
    func headersAreApplied() async throws {
        let base = StubURLProtocol.register { _ in .init() }
        let session = HellfireSession(configuration: .init(defaultHeaders: [HTTPHeader(name: "X-Default", value: "1"),
                                                                            HTTPHeader(name: "X-Both", value: "default")],
                                                           cacheStore: nil,
                                                           urlSessionConfiguration: StubURLProtocol.sessionConfiguration()))
        let request = NetworkRequest(url: base, method: .get, headers: [HTTPHeader(name: "X-Both", value: "request")])

        _ = try await session.data(for: request)

        let sent = try #require(StubURLProtocol.requests(for: base).first)
        #expect(sent.value(forHTTPHeaderField: "X-Default") == "1")
        #expect(sent.value(forHTTPHeaderField: "X-Both") == "request")
    }

    //MARK: - Defect 1: non-2xx must be a failure on every path

    @Test("Non-2xx responses throw ServiceError with status, headers and body", arguments: [301, 400, 404, 500, 503])
    func non2xxThrowsForData(statusCode: Int) async throws {
        let base = StubURLProtocol.register { _ in .init(statusCode: statusCode, headers: ["X-Err": "1"], body: Data("oops".utf8)) }
        let session = makeStubSession()

        let error = await #expect(throws: ServiceError.self) {
            _ = try await session.data(for: NetworkRequest(url: base, method: .get))
        }
        #expect(error?.statusCode == statusCode)
        #expect(error?.responseBody == Data("oops".utf8))
        #expect(error?.responseHeaders.contains { $0.name == "X-Err" } == true)
        #expect(error?.isRequestCancelled == false)
    }

    @Test("decode(_:as:) throws the HTTP error, not a decoding error, for non-2xx")
    func non2xxThrowsForDecode() async throws {
        let base = StubURLProtocol.register { _ in .init(statusCode: 404, body: Data(#"{"message":"not found"}"#.utf8)) }
        let session = makeStubSession()

        let error = await #expect(throws: ServiceError.self) {
            _ = try await session.decode(NetworkRequest(url: base, method: .get), as: Person.self)
        }
        #expect(error?.statusCode == 404)
        guard case HellfireError.httpStatus(404)? = error?.error as? HellfireError else {
            Issue.record("Expected HellfireError.httpStatus(404), got \(String(describing: error?.error))")
            return
        }
    }

    @Test("Decoding failures throw ServiceError carrying JSONSerializableError")
    func decodingFailure() async throws {
        let base = StubURLProtocol.register { _ in .init(body: Data(#"{"unexpected":true}"#.utf8)) }
        let session = makeStubSession()

        let error = await #expect(throws: ServiceError.self) {
            _ = try await session.decode(NetworkRequest(url: base, method: .get), as: Person.self)
        }
        #expect(error?.error is JSONSerializableError.decodingError)
        #expect(error?.statusCode == 200)
    }

    @Test("Transport errors throw ServiceError with the URLError")
    func transportError() async throws {
        let base = StubURLProtocol.register { _ in .init(error: URLError(.notConnectedToInternet)) }
        let session = makeStubSession()

        let error = await #expect(throws: ServiceError.self) {
            _ = try await session.data(for: NetworkRequest(url: base, method: .get))
        }
        #expect((error?.error as? URLError)?.code == .notConnectedToInternet)
        #expect(error?.statusCode == nil)
    }

    @Test("Cancelling the calling Task reports isRequestCancelled")
    func cancellation() async throws {
        let base = StubURLProtocol.register { _ in
            Thread.sleep(forTimeInterval: 0.5)
            return .init()
        }
        let session = makeStubSession()
        let task = Task {
            try await session.data(for: NetworkRequest(url: base, method: .get))
        }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()

        let result = await task.result
        guard case .failure(let error as ServiceError) = result else {
            Issue.record("Expected cancellation failure, got \(result)")
            return
        }
        #expect(error.isRequestCancelled)
    }

    //MARK: - Hooks

    @Test("Interceptors adapt requests in order")
    func interceptors() async throws {
        let base = StubURLProtocol.register { _ in .init() }
        let session = makeStubSession(interceptors: [HeaderInterceptor(header: .authorization(bearerToken: "abc")),
                                                     HeaderInterceptor(header: HTTPHeader(name: "X-Second", value: "2"))])

        _ = try await session.data(for: NetworkRequest(url: base, method: .get))

        let sent = try #require(StubURLProtocol.requests(for: base).first)
        #expect(sent.value(forHTTPHeaderField: "Authorization") == "Bearer abc")
        #expect(sent.value(forHTTPHeaderField: "X-Second") == "2")
    }

    @Test("A throwing interceptor aborts the request without hitting the network")
    func failingInterceptor() async throws {
        let base = StubURLProtocol.register { _ in .init() }
        let observer = RecordingObserver()
        let session = makeStubSession(interceptors: [FailingInterceptor()], observers: [observer])

        await #expect(throws: ServiceError.self) {
            _ = try await session.data(for: NetworkRequest(url: base, method: .get))
        }
        #expect(StubURLProtocol.requests(for: base).isEmpty)
        #expect(observer.errors.count == 1)
    }

    @Test("Observers receive successes and failures")
    func observers() async throws {
        let base = StubURLProtocol.register { request in
            request.url?.lastPathComponent == "ok" ? .init(body: Data("1".utf8)) : .init(statusCode: 500)
        }
        let observer = RecordingObserver()
        let session = makeStubSession(observers: [observer])

        _ = try await session.data(for: NetworkRequest(url: base.appending(path: "ok"), method: .get))
        _ = try? await session.data(for: NetworkRequest(url: base.appending(path: "fail"), method: .get))

        #expect(observer.responses.count == 1)
        #expect(observer.errors.map(\.statusCode) == [500])
    }

    //MARK: - Defect 2: foreground requests are never treated as background transfers

    @Test("The foreground session delegate does not implement task completion or transfer callbacks")
    func foregroundDelegateHasNoTransferCallbacks() {
        let delegate = ChallengeDelegate(handler: nil)
        #expect(delegate.responds(to: NSSelectorFromString("URLSession:task:didCompleteWithError:")) == false)
        #expect(delegate.responds(to: NSSelectorFromString("URLSession:task:didSendBodyData:totalBytesSent:totalBytesExpectedToSend:")) == false)
        #expect(delegate.responds(to: NSSelectorFromString("URLSession:dataTask:didReceiveData:")) == false)
        #expect(delegate.responds(to: NSSelectorFromString("URLSession:task:didReceiveChallenge:completionHandler:")))
    }

    //MARK: - Caching

    @Test("Cached responses are served without the network and flagged isCached")
    func cacheHit() async throws {
        let base = StubURLProtocol.register { _ in .init(body: Data("fresh".utf8)) }
        let cache = SpyCacheStore()
        let session = makeStubSession(cacheStore: cache)
        let request = NetworkRequest(url: base, method: .get, cachePolicyType: .hour)

        let first = try await session.data(for: request)
        let second = try await session.data(for: request)

        #expect(first.isCached == false)
        #expect(second.isCached)
        #expect(second.body == Data("fresh".utf8))
        #expect(StubURLProtocol.requests(for: base).count == 1)
    }

    @Test(".doNotCache never touches the cache store")
    func doNotCache() async throws {
        let base = StubURLProtocol.register { _ in .init(body: Data("x".utf8)) }
        let cache = SpyCacheStore()
        let session = makeStubSession(cacheStore: cache)

        _ = try await session.data(for: NetworkRequest(url: base, method: .get))

        #expect(cache.stores.isEmpty)
        #expect(cache.loads.isEmpty)
    }

    @Test("Error responses are not cached")
    func errorsAreNotCached() async throws {
        let base = StubURLProtocol.register { _ in .init(statusCode: 500, body: Data("err".utf8)) }
        let cache = SpyCacheStore()
        let session = makeStubSession(cacheStore: cache)

        _ = try? await session.data(for: NetworkRequest(url: base, method: .get, cachePolicyType: .hour))

        #expect(cache.stores.isEmpty)
    }

    @Test("decode only caches bodies that decode, and ignores a cached body that no longer decodes")
    func decodeCaching() async throws {
        let body = personJSON
        let base = StubURLProtocol.register { _ in .init(body: body) }
        let cache = SpyCacheStore()
        let session = makeStubSession(cacheStore: cache)
        let request = NetworkRequest(url: base, method: .get, cachePolicyType: .day)

        // Poison the cache entry the session will look up.
        let key = CacheKey.make(for: request.urlRequest(defaultHeaders: HellfireSession.Configuration().defaultHeaders))
        cache.store(Data("not json".utf8), forKey: key, policy: .day)

        let response = try await session.decode(request, as: Person.self)
        #expect(response.isCached == false)
        #expect(StubURLProtocol.requests(for: base).count == 1)

        let cached = try await session.decode(request, as: Person.self)
        #expect(cached.isCached)
    }

    //MARK: - Defect 3: cache writes happen off the main thread

    @Test("Cache reads and writes run off the main thread even when called from the main actor")
    @MainActor
    func cacheIOIsOffMain() async throws {
        let base = StubURLProtocol.register { _ in .init(body: Data("x".utf8)) }
        let cache = SpyCacheStore()
        let session = makeStubSession(cacheStore: cache)

        _ = try await session.data(for: NetworkRequest(url: base, method: .get, cachePolicyType: .hour))

        #expect(cache.stores.isEmpty == false)
        #expect(cache.stores.allSatisfy { $0.onMainThread == false })
        #expect(cache.loads.allSatisfy { $0.onMainThread == false })
    }

    //MARK: - Defect 4: cache key must include headers

    @Test("Different Authorization headers never share a cache entry")
    func cacheIsPartitionedByAuthorization() async throws {
        let base = StubURLProtocol.register { request in
            .init(body: Data((request.value(forHTTPHeaderField: "Authorization") ?? "none").utf8))
        }
        let sharedCache = SpyCacheStore()
        let alice = makeStubSession(cacheStore: sharedCache, interceptors: [HeaderInterceptor(header: .authorization(bearerToken: "alice"))])
        let bob = makeStubSession(cacheStore: sharedCache, interceptors: [HeaderInterceptor(header: .authorization(bearerToken: "bob"))])
        let request = NetworkRequest(url: base, method: .get, cachePolicyType: .hour)

        let aliceResponse = try await alice.data(for: request)
        let bobResponse = try await bob.data(for: request)

        #expect(String(decoding: aliceResponse.body, as: UTF8.self) == "Bearer alice")
        #expect(bobResponse.isCached == false)
        #expect(String(decoding: bobResponse.body, as: UTF8.self) == "Bearer bob")
    }

    //MARK: - Foreground multipart upload

    /// Reads the request body, which URL loading delivers as a stream for upload tasks.
    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }

    private func makeForm() -> MultipartFormData {
        let form = MultipartFormData(boundary: "fg-boundary")
        form.append(Data("A caption".utf8), withName: "caption")
        form.append(Data([0xFF, 0xD8, 0xFF]), withName: "photo", fileName: "photo.jpg", mimeType: "image/jpeg")
        return form
    }

    @Test("upload(multipart:) sends the encoded form with a multipart Content-Type and decodes the response")
    func foregroundMultipart() async throws {
        struct UploadReceipt: JSONSerializable { let bytes: Int }
        let base = StubURLProtocol.register { request in
            .init(statusCode: 201, body: Data(#"{"bytes":\#(Self.body(of: request).count)}"#.utf8))
        }
        let expectedLength = makeForm().encodedLength
        let session = makeStubSession(cacheStore: SpyCacheStore())
        let request = NetworkRequest(url: base.appending(path: "photos"),
                                     method: .post,
                                     cachePolicyType: .hour,
                                     headers: [.contentType.applicationJSON])

        let response = try await session.upload(multipart: makeForm(), to: request, as: UploadReceipt.self)

        #expect(response.statusCode == 201)
        #expect(response.value.bytes == Int(expectedLength), "The server must receive the full encoded form")
        let sent = try #require(StubURLProtocol.requests(for: base).first)
        #expect(sent.httpMethod == "POST")
        #expect(sent.value(forHTTPHeaderField: "Content-Type") == "multipart/form-data; boundary=fg-boundary")
    }

    @Test("upload(multipart:) runs interceptors, is never cached, and throws for non-2xx")
    func foregroundMultipartFailure() async throws {
        let base = StubURLProtocol.register { _ in .init(statusCode: 413, body: Data("too big".utf8)) }
        let cache = SpyCacheStore()
        let session = makeStubSession(cacheStore: cache, interceptors: [HeaderInterceptor(header: .authorization(bearerToken: "t"))])

        let error = await #expect(throws: ServiceError.self) {
            _ = try await session.upload(multipart: makeForm(), to: NetworkRequest(url: base, method: .post, cachePolicyType: .day))
        }
        #expect(error?.statusCode == 413)
        #expect(error?.responseBody == Data("too big".utf8))
        #expect(StubURLProtocol.requests(for: base).first?.value(forHTTPHeaderField: "Authorization") == "Bearer t")
        #expect(cache.stores.isEmpty && cache.loads.isEmpty)
    }

    @Test("upload(multipart:) reports form encoding errors without touching the network")
    func foregroundMultipartEncodingError() async throws {
        let base = StubURLProtocol.register { _ in .init() }
        let error = await #expect(throws: ServiceError.self) {
            // The form is `sending`, so it is created inside the closure that hands it off.
            let form = MultipartFormData()
            form.append(URL(filePath: "/tmp/hellfire-missing-file.jpg"), withName: "photo")
            _ = try await makeStubSession().upload(multipart: form, to: NetworkRequest(url: base, method: .post))
        }
        #expect(error?.error is HellfireError)
        #expect(StubURLProtocol.requests(for: base).isEmpty)
    }

    @Test("upload(multipart:) removes its temporary body file")
    func foregroundMultipartCleansUp() async throws {
        let base = StubURLProtocol.register { _ in .init() }
        let before = Set((try? FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory())) ?? [])
            .filter { $0.hasSuffix(".multipart") }

        _ = try await makeStubSession().upload(multipart: makeForm(), to: NetworkRequest(url: base, method: .post))

        let after = Set((try? FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory())) ?? [])
            .filter { $0.hasSuffix(".multipart") }
        #expect(after.subtracting(before).isEmpty)
    }

    //MARK: - Shared instance

    @Test("The shared session is usable from concurrent tasks")
    func sharedIsSendable() async {
        let session = HellfireSession.shared
        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<10 {
                group.addTask { session === HellfireSession.shared }
            }
            for await same in group {
                #expect(same)
            }
        }
    }
}
