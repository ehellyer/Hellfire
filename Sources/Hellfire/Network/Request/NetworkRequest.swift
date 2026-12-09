//
//  NetworkRequest.swift
//  HellFire
//
//  Created by Ed Hellyer on 11/01/17.
//  Copyright © 2017 Ed Hellyer. All rights reserved.
//

import Foundation

/// The basic request value supplying the minimal information for a network request.
public struct NetworkRequest: Sendable, Hashable {

    /// Creates a network request.  Minimum parameters for a basic request are `url` and `method`.
    /// - Parameters:
    ///   - url: Sets the url for the request.
    ///   - method: Sets the HTTP method for the request.
    ///   - cachePolicyType: Sets the CachePolicyType to be used on the response.  Default value is .doNotCache
    ///   - timeoutInterval: Sets the connection timeout for the request in seconds.  Default value is 30 seconds.
    ///   - body: Sets the request http body.   Default value is nil.
    ///   - headers: Sets the request headers.  These values are applied after the session's default headers and so take precedence.
    public init(url: URL,
                method: HTTPMethod,
                cachePolicyType: CachePolicyType = .doNotCache,
                timeoutInterval: TimeInterval = TimeInterval(30),
                body: Data? = nil,
                headers: [HTTPHeader] = []) {
        self.url = url
        self.method = method
        self.cachePolicyType = cachePolicyType
        self.timeoutInterval = timeoutInterval
        self.body = body
        self.headers = headers
    }

    /// The url for the request.
    public var url: URL

    /// The HTTP method for the request.
    public var method: HTTPMethod

    /// The CachePolicyType to be used on the response.  Default value is .doNotCache
    public var cachePolicyType: CachePolicyType

    /// The connection timeout for the request in seconds.  Default value is 30 seconds.
    public var timeoutInterval: TimeInterval

    /// The request http body.   Default value is nil.
    public var body: Data?

    /// The headers set for this request.  These take precedence over the session's default headers.
    public var headers: [HTTPHeader]

    /// Builds the `URLRequest`, applying `defaultHeaders` first and then this request's headers so they take precedence.
    func urlRequest(defaultHeaders: [HTTPHeader]) -> URLRequest {
        var urlRequest = URLRequest(url: self.url)
        urlRequest.httpMethod = self.method.urlRequestMethod
        urlRequest.httpBody = self.body
        urlRequest.timeoutInterval = self.timeoutInterval
        for header in defaultHeaders + self.headers {
            urlRequest.setValue(header.value, forHTTPHeaderField: header.name)
        }
        return urlRequest
    }
}
