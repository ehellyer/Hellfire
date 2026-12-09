//
//  TransferTypes.swift
//  Hellfire
//
//  Created by Ed Hellyer on 12/9/26.
//

import Foundation

/// Uniquely identifies a transfer across app launches.
public typealias TransferID = UUID

/// The direction of a transfer.
public enum TransferKind: String, Sendable, Codable {
    case upload
    case download
}

/// The lifecycle state of a transfer.
public enum TransferState: String, Sendable, Codable {
    /// The transfer is in progress (or queued by the system).
    case running

    /// A download was paused and can be resumed with resume data.
    case paused

    /// The transfer finished successfully.
    case completed

    /// The transfer failed or was cancelled.
    case failed
}

/// Byte progress of a transfer.
public struct TransferProgress: Sendable, Equatable {

    public init(completedBytes: Int64, totalBytes: Int64) {
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
    }

    /// Bytes sent (upload) or received (download) so far.
    public let completedBytes: Int64

    /// Total bytes expected, or `NSURLSessionTransferSizeUnknown` (-1) if unknown.
    public let totalBytes: Int64

    /// Fraction in `0...1`, or `nil` when the total is unknown.
    public var fractionCompleted: Double? {
        guard totalBytes > 0 else { return nil }
        return min(1, Double(completedBytes) / Double(totalBytes))
    }

    static let zero = TransferProgress(completedBytes: 0, totalBytes: NSURLSessionTransferSizeUnknown)
}

/// The successful outcome of a transfer.
public struct TransferResponse: Sendable {

    /// The HTTP status code.
    public let statusCode: StatusCode

    /// The response headers.
    public let headers: [HTTPHeader]

    /// The response body returned by the server for an upload.  `nil` for downloads.
    public let body: Data?

    /// The final location of a downloaded file.  `nil` for uploads.
    public let fileURL: URL?
}

/// An event emitted by a `TransferTask`.
public enum TransferEvent: Sendable {
    /// Bytes were transferred.
    case progress(TransferProgress)

    /// A download was paused; resume it with `TransferTask.resume()`.
    case paused

    /// A paused download was resumed.
    case resumed

    /// The transfer finished.  This is always the last event.
    case completed(Result<TransferResponse, ServiceError>)
}

/// Errors specific to background transfers.
public enum TransferError: Error, Sendable, Equatable {
    /// Another live `BackgroundTransferManager` already uses this background session identifier.
    case duplicateSessionIdentifier(String)

    /// No transfer exists with the identifier.
    case transferNotFound(TransferID)

    /// The transfer is not a download, so it cannot be paused or resumed.
    case notADownload(TransferID)

    /// No resume data is available for the download.
    case noResumeData(TransferID)

    /// The transfer was running when the app last terminated and the system no longer knows about it.
    case interrupted(TransferID)

    /// The manager was invalidated or deallocated.
    case invalidated

    /// A file or database operation failed.
    case storage(String)
}
