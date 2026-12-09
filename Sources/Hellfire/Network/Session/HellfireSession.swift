//
//  HellfireSession.swift
//  Hellfire
//
//  Created by Ed Hellyer on 12/9/26.
//

import Foundation

/// Executes foreground network requests with typed responses, typed errors and optional disk caching.
///
/// `HellfireSession` is `Sendable` and holds no mutable state, so a single instance can be shared across the app, and
/// multiple independently configured instances can coexist.
///
/// ```swift
/// let session = HellfireSession(configuration: .init(interceptors: [AuthInterceptor()]))
/// let request = NetworkRequest(url: url, method: .get, cachePolicyType: .hour)
/// let users = try await session.decode(request, as: [User].self).value
/// ```
///
/// Every response with a status code outside 200...299 throws `ServiceError`, whose `statusCode`, `responseHeaders` and
/// `responseBody` describe the failure.  Cancelling the calling `Task` cancels the request.
public final class HellfireSession: Sendable {

    /// The configuration of a `HellfireSession`.
    public struct Configuration: Sendable {

        /// Creates a session configuration.
        /// - Parameters:
        ///   - defaultHeaders: Headers added to every request.  A request's own headers take precedence.
        ///   - interceptors: Adapt each request before it is sent or looked up in the cache.  Run in order.
        ///   - observers: Notified of every response and failure.
        ///   - challengeHandler: Answers authentication challenges.  `nil` uses default system handling.
        ///   - cacheStore: Stores responses for requests whose `cachePolicyType` is not `.doNotCache`.  `nil` disables caching.
        ///   - urlSessionConfiguration: The base `URLSessionConfiguration`.  It is copied; later changes have no effect.
        public init(defaultHeaders: [HTTPHeader] = [.defaultUserAgent, .defaultAcceptLanguage],
                    interceptors: [any RequestInterceptor] = [],
                    observers: [any ResponseObserver] = [],
                    challengeHandler: (any AuthenticationChallengeHandler)? = nil,
                    cacheStore: (any CacheStore)? = DiskCacheStore.makeDefault(),
                    urlSessionConfiguration: URLSessionConfiguration = .default) {
            self.defaultHeaders = defaultHeaders
            self.interceptors = interceptors
            self.observers = observers
            self.challengeHandler = challengeHandler
            self.cacheStore = cacheStore
            self.urlSessionConfiguration = urlSessionConfiguration
        }

        public var defaultHeaders: [HTTPHeader]
        public var interceptors: [any RequestInterceptor]
        public var observers: [any ResponseObserver]
        public var challengeHandler: (any AuthenticationChallengeHandler)?
        public var cacheStore: (any CacheStore)?
        public var urlSessionConfiguration: URLSessionConfiguration
    }

    /// A shared session with the default configuration.
    public static let shared = HellfireSession()

    /// Creates a session.
    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration

        let sessionConfiguration = (configuration.urlSessionConfiguration.copy() as? URLSessionConfiguration) ?? .default
        // Hellfire manages caching itself through `CacheStore`; disable URLCache so responses are not cached twice.
        sessionConfiguration.requestCachePolicy = .reloadIgnoringLocalCacheData
        sessionConfiguration.urlCache = nil
        self.urlSession = URLSession(configuration: sessionConfiguration,
                                     delegate: ChallengeDelegate(handler: configuration.challengeHandler),
                                     delegateQueue: nil)
    }

    deinit {
        urlSession.finishTasksAndInvalidate()
    }

    //MARK: - Private API

    private let configuration: Configuration
    private let urlSession: URLSession

    /// Builds the `URLRequest` and runs the interceptors.
    private func prepare(_ request: NetworkRequest) async throws(ServiceError) -> URLRequest {
        var urlRequest = request.urlRequest(defaultHeaders: configuration.defaultHeaders)
        do {
            for interceptor in configuration.interceptors {
                urlRequest = try await interceptor.adapt(urlRequest, for: request)
            }
        } catch {
            throw await fail(ServiceError(requestURL: request.url, error: error, statusCode: nil, responseBody: nil), for: request)
        }
        return urlRequest
    }

    /// Sends the request and validates the HTTP status.
    private func send(_ urlRequest: URLRequest, for request: NetworkRequest) async throws(ServiceError) -> DataResponse {
        let data: Data
        let urlResponse: URLResponse
        do {
            (data, urlResponse) = try await urlSession.data(for: urlRequest)
        } catch {
            throw await fail(ServiceError(requestURL: request.url, error: error, statusCode: nil, responseBody: nil), for: request)
        }

        guard let httpResponse = urlResponse as? HTTPURLResponse else {
            throw await fail(ServiceError(requestURL: request.url, error: HellfireError.invalidResponse, statusCode: nil, responseBody: data),
                             for: request)
        }

        let headers = HTTPHeader.headers(from: httpResponse)
        guard (200...299).contains(httpResponse.statusCode) else {
            throw await fail(ServiceError(requestURL: request.url,
                                          error: nil,
                                          statusCode: httpResponse.statusCode,
                                          responseHeaders: headers,
                                          responseBody: data),
                             for: request)
        }

        let response = DataResponse(headers: headers, statusCode: httpResponse.statusCode, body: data)
        for observer in configuration.observers {
            await observer.didReceive(response, for: request)
        }
        return response
    }

    /// Notifies observers of the failure and returns it for throwing.
    private func fail(_ error: ServiceError, for request: NetworkRequest) async -> ServiceError {
        for observer in configuration.observers {
            await observer.didFail(error, for: request)
        }
        return error
    }

    private func cacheKey(for urlRequest: URLRequest, request: NetworkRequest) -> String? {
        guard request.cachePolicyType != .doNotCache, configuration.cacheStore != nil else { return nil }
        return CacheKey.make(for: urlRequest)
    }

    //MARK: - Public API

    /// Executes the request and returns the raw response body.
    ///
    /// If the request has a cache policy and a fresh cached response exists, it is returned with `isCached == true` without
    /// touching the network.  Successful network responses are stored in the cache.
    /// - Throws: `ServiceError` for transport failures, cancellation, interceptor failures and non-2xx status codes.
    public func data(for request: NetworkRequest) async throws(ServiceError) -> DataResponse {
        let urlRequest = try await prepare(request)
        let key = cacheKey(for: urlRequest, request: request)

        if let key, let cached = configuration.cacheStore?.load(forKey: key, policy: request.cachePolicyType) {
            return DataResponse(headers: [], statusCode: HTTPCode.ok.rawValue, body: cached, isCached: true)
        }

        let response = try await send(urlRequest, for: request)
        if let key {
            configuration.cacheStore?.store(response.body, forKey: key, policy: request.cachePolicyType)
        }
        return response
    }

    /// Executes the request and decodes the response body as `T`.
    ///
    /// Responses are only cached after they decode successfully, and a cached response that no longer decodes is ignored and
    /// re-fetched.
    /// - Parameters:
    ///   - request: The request to execute.
    ///   - type: The type to decode.
    ///   - codingUserInfo: Values made available to `Decodable` implementations through `decoder.userInfo`.
    /// - Throws: `ServiceError`.  Decoding failures carry a `JSONSerializableError.decodingError` describing the path and reason.
    public func decode<T: JSONSerializable>(_ request: NetworkRequest,
                                            as type: T.Type = T.self,
                                            codingUserInfo: [CodingUserInfoKey: any Sendable] = [:]) async throws(ServiceError) -> JSONResponse<T> {
        let urlRequest = try await prepare(request)
        let key = cacheKey(for: urlRequest, request: request)

        if let key,
           let cached = configuration.cacheStore?.load(forKey: key, policy: request.cachePolicyType),
           let value = try? T.initialize(jsonData: cached, codingUserInfo: codingUserInfo) {
            return JSONResponse(headers: [], statusCode: HTTPCode.ok.rawValue, value: value, isCached: true)
        }

        let response = try await send(urlRequest, for: request)
        let value: T
        do {
            value = try T.initialize(jsonData: response.body, codingUserInfo: codingUserInfo)
        } catch {
            throw await fail(ServiceError(requestURL: request.url,
                                          error: error,
                                          statusCode: response.statusCode,
                                          responseHeaders: response.headers,
                                          responseBody: response.body),
                             for: request)
        }

        if let key {
            configuration.cacheStore?.store(response.body, forKey: key, policy: request.cachePolicyType)
        }
        return JSONResponse(headers: response.headers, statusCode: response.statusCode, value: value)
    }

    /// Clears all cached responses in this session's cache store.
    public func clearCache() {
        configuration.cacheStore?.clearAll()
    }

    /// Clears cached responses for one cache policy.
    public func clearCache(policyType: CachePolicyType) {
        configuration.cacheStore?.clear(policy: policyType)
    }

    /// Cancels all outstanding requests and invalidates the session.  The session cannot be used afterwards.
    public func invalidate() {
        urlSession.invalidateAndCancel()
    }
}
