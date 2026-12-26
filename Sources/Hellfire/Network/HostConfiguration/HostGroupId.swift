//
//  HostGroupId.swift
//  Hellfire
//
//  Created by Ed Hellyer on 12/26/26.
//

import Foundation

/// A strongly typed identifier for a `HostGroup` (e.g., "DataService").
///
/// Using a dedicated type (rather than a bare `String`) means only a `HostGroupId` can be passed where a
/// host group identifier is expected. Declare your app's groups once as static constants so the raw string
/// lives in a single place:
///
/// ```swift
/// extension HostGroupId {
///     static let userService: HostGroupId = "UserService"
/// }
///
/// let host = try repository.resolveHost(in: .userService, for: .production)
/// ```
///
/// An identifier can never be empty or whitespace-only:
/// - `init(rawValue:)` returns `nil` for such strings — use it for identifiers that come from runtime data.
/// - A string literal such as `""` is a programmer error and stops execution with a precondition failure.
/// - Decoding such a string from JSON throws `DecodingError.dataCorrupted`.
///
/// Encodes to and decodes from a plain JSON string.
public struct HostGroupId: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {

    /// The underlying string value of the identifier.  Never empty or whitespace-only.
    public let rawValue: String

    /// Creates an identifier, or returns `nil` if `rawValue` is empty or contains only whitespace and newlines.
    public init?(rawValue: String) {
        guard Self.isValid(rawValue) else {
            return nil
        }
        self.rawValue = rawValue
    }

    /// Creates an identifier from a string literal.
    ///
    /// - Precondition: `value` is not empty or whitespace-only.
    public init(stringLiteral value: String) {
        precondition(Self.isValid(value), "HostGroupId cannot be empty or whitespace-only.")
        self.rawValue = value
    }

    public var description: String {
        rawValue
    }

    /// An identifier must contain at least one non-whitespace character.
    private static func isValid(_ value: String) -> Bool {
        value.contains { $0.isWhitespace == false }
    }
}
