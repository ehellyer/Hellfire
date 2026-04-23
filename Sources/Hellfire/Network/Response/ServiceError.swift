//
//  ServiceError.swift
//  HellFire
//
//  Created by Ed Hellyer on 11/01/17.
//  Copyright © 2017 Ed Hellyer. All rights reserved.
//

import Foundation

public class ServiceError: Error {
    
    /// Default initializer for the `ServiceError` object.
    /// - Parameters:
    ///   - requestURL: Gets the url for the service error.
    ///   - error: Gets the error object that contains the exception.
    ///   - statusCode: Gets `StatusCode` of the network request.
    ///   - responseBody: Gets response body for the erroring request.
    
    internal init(requestURL: URL?,
                  error: Error?,
                  statusCode: StatusCode?,
                  responseBody: Data?) {

        let isRequestCancelled = (error as NSError?)?.code == HellfireError.userCancelled
        let error = error ?? HellfireError.generalError

        self.requestURL = requestURL
        self.error = error
        self.statusCode = statusCode
        self.responseBody = responseBody
        self.isRequestCancelled = isRequestCancelled
    }
    
    /// Returns the url of the request that initiated the service error.
    public let requestURL: URL?
    
    /// Returns the error object that contains the exception.
    public let error: Error
    
    /// Returns the HTTP `StatusCode` of the network request if relevant to the error..
    public let statusCode: StatusCode?
    
    /// The response body for the erroring request.  (Sometimes this might contain a HTML error page from a web service.)
    public let responseBody: Data?
    
    /// Returns true if the network request was cancelled prior to completion.
    public let isRequestCancelled: Bool
}
