//
//  DataResponse.swift
//  Hellfire
//
//  Created by Ed Hellyer on 10/3/21.
//

import Foundation

/// Represents the successful result of a data task downloaded into memory.
public struct DataResponse: Sendable {

    /// Creates an instance of `DataResponse`
    /// - Parameters:
    ///   - headers: The response headers from the server.
    ///   - statusCode: The HTTP result status code.
    ///   - body: The response body from the server.
    ///   - isCached: `true` when the response was served from the disk cache.
    public init(headers: [HTTPHeader],
                statusCode: StatusCode,
                body: Data,
                isCached: Bool = false) {
        self.headers = headers
        self.statusCode = statusCode
        self.body = body
        self.isCached = isCached
    }

    /// The response headers from the server.  Empty for cached responses.
    public let headers: [HTTPHeader]

    /// The HTTP result status code.
    public let statusCode: StatusCode

    /// The response body from the server.
    public let body: Data

    /// `true` when the response was served from the disk cache rather than the network.
    public let isCached: Bool
}

/// Represents the successful result of a data task decoded into a `JSONSerializable` type.
public struct JSONResponse<T: JSONSerializable> {

    /// Creates an instance of `JSONResponse<T>`
    /// - Parameters:
    ///   - headers: The response headers from the server.
    ///   - statusCode: The HTTP result status code.
    ///   - value: The decoded value.
    ///   - isCached: `true` when the response was served from the disk cache.
    public init(headers: [HTTPHeader],
                statusCode: StatusCode,
                value: T,
                isCached: Bool = false) {
        self.headers = headers
        self.statusCode = statusCode
        self.value = value
        self.isCached = isCached
    }

    /// The response headers from the server.  Empty for cached responses.
    public let headers: [HTTPHeader]

    /// The HTTP result status code.
    public let statusCode: StatusCode

    /// The decoded value.
    public let value: T

    /// `true` when the response was served from the disk cache rather than the network.
    public let isCached: Bool
}

/// `JSONResponse` is `Sendable` when its value is.  Non-`Sendable` values (e.g. SwiftData `@Model` classes) are handed to the
/// caller as `sending` results instead.
extension JSONResponse: Sendable where T: Sendable {}
