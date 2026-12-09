//
//  ServiceError.swift
//  HellFire
//
//  Created by Ed Hellyer on 11/01/17.
//  Copyright © 2017 Ed Hellyer. All rights reserved.
//

import Foundation

/// The single error type thrown by `HellfireSession` and reported by transfers.
public struct ServiceError: Error, Sendable {

    /// Creates a service error.
    /// - Parameters:
    ///   - requestURL: The url of the request that failed.
    ///   - error: The underlying error.  `nil` for HTTP status failures, in which case `HellfireError.httpStatus` is used.
    ///   - statusCode: The HTTP `StatusCode` of the response, if one was received.
    ///   - responseHeaders: The response headers, if a response was received.
    ///   - responseBody: The response body for the failing request.
    public init(requestURL: URL?,
                error: (any Error)?,
                statusCode: StatusCode?,
                responseHeaders: [HTTPHeader] = [],
                responseBody: Data?) {
        self.requestURL = requestURL
        self.error = error ?? HellfireError.httpStatus(statusCode)
        self.statusCode = statusCode
        self.responseHeaders = responseHeaders
        self.responseBody = responseBody
        self.isRequestCancelled = ServiceError.isCancellation(error)
    }

    /// The url of the request that initiated the service error.
    public let requestURL: URL?

    /// The underlying error.
    public let error: any Error

    /// The HTTP `StatusCode` of the response, if a response was received.
    public let statusCode: StatusCode?

    /// The response headers, if a response was received.
    public let responseHeaders: [HTTPHeader]

    /// The response body for the failing request.  (Sometimes this might contain a HTML error page from a web service.)
    public let responseBody: Data?

    /// `true` if the request was cancelled prior to completion (URL loading cancellation or Swift task cancellation).
    public let isRequestCancelled: Bool

    private static func isCancellation(_ error: (any Error)?) -> Bool {
        switch error {
            case is CancellationError:
                return true
            case let urlError as URLError:
                return urlError.code == .cancelled
            case let nsError as NSError:
                return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
            default:
                return false
        }
    }
}

extension ServiceError: CustomDebugStringConvertible {

    /// A multi-line description of the failure including status code, error message and response body, useful for logging.
    public var debugDescription: String {
        var lines = ["Hellfire service error for request: \(requestURL?.absoluteString ?? "Request URL was nil.")"]
        if let statusCode {
            lines.append("HTTP StatusCode: \(statusCode)")
        }
        lines.append("Error: \(error)")
        if isRequestCancelled {
            lines.append("Request was cancelled.")
        } else if let responseBody, responseBody.isEmpty == false {
            lines.append("Response: \(String(decoding: responseBody, as: UTF8.self))")
        } else {
            lines.append("Response: Nothing in response body")
        }
        return lines.joined(separator: "\n")
    }
}
