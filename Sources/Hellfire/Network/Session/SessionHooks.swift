//
//  SessionHooks.swift
//  Hellfire
//
//  Created by Ed Hellyer on 12/9/26.
//

import Foundation

/// Adapts every outgoing `URLRequest` before it is sent (or looked up in the cache), e.g. to add authorization headers.
///
/// Interceptors run in the order they are configured.  Throwing aborts the request with a `ServiceError`.
public protocol RequestInterceptor: Sendable {
    /// Returns the request to send.
    /// - Parameters:
    ///   - urlRequest: The request built so far.
    ///   - request: The `NetworkRequest` that initiated the call.
    func adapt(_ urlRequest: URLRequest, for request: NetworkRequest) async throws -> URLRequest
}

/// Observes responses and failures for every request, e.g. for logging, metrics or token refresh triggers.
public protocol ResponseObserver: Sendable {
    /// Called after a successful HTTP response (status 200...299) is received from the network.
    func didReceive(_ response: DataResponse, for request: NetworkRequest) async

    /// Called when a request fails for any reason.
    func didFail(_ error: ServiceError, for request: NetworkRequest) async
}

public extension ResponseObserver {
    func didReceive(_ response: DataResponse, for request: NetworkRequest) async { }
    func didFail(_ error: ServiceError, for request: NetworkRequest) async { }
}

/// Answers authentication challenges (server trust, client certificates, HTTP auth) for a session.
public protocol AuthenticationChallengeHandler: Sendable {
    /// Returns how to handle the challenge.
    /// - Parameters:
    ///   - challenge: The challenge to answer.
    ///   - task: The task that received the challenge, or `nil` for session-level challenges.
    func handle(_ challenge: URLAuthenticationChallenge,
                task: URLSessionTask?) async -> (URLSession.AuthChallengeDisposition, URLCredential?)
}

/// A `ResponseObserver` that prints failures in the multi-line format of `ServiceError.debugDescription`.
public struct PrintingErrorObserver: ResponseObserver {
    public init() {}

    public func didFail(_ error: ServiceError, for request: NetworkRequest) async {
        print("-- Hellfire service error --\n\(error.debugDescription)\n--")
    }
}

/// Bridges `URLSession` authentication challenges to an `AuthenticationChallengeHandler`.
///
/// This delegate deliberately implements *only* challenge handling, so foreground requests never trigger transfer
/// bookkeeping (completion callbacks, progress, persistence).
internal final class ChallengeDelegate: NSObject, URLSessionTaskDelegate, Sendable {

    init(handler: (any AuthenticationChallengeHandler)?) {
        self.handler = handler
    }

    private let handler: (any AuthenticationChallengeHandler)?

    func urlSession(_ session: URLSession,
                    didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        await resolve(challenge, task: nil)
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        await resolve(challenge, task: task)
    }

    private func resolve(_ challenge: URLAuthenticationChallenge,
                         task: URLSessionTask?) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        if let handler {
            return await handler.handle(challenge, task: task)
        }
        return challenge.previousFailureCount > 0 ? (.cancelAuthenticationChallenge, nil) : (.performDefaultHandling, nil)
    }
}
