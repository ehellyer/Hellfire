//
//  Environment.swift
//  Hellfire
//
//  Created by Ed Hellyer on 5/26/25.
//  Copyright © 2025 Ed Hellyer. All rights reserved.
//

import Foundation

/// Represents a logical environment (e.g., development, staging, production) used within the application context.
/// Conforms to `Identifiable` for use in SwiftUI and `Hashable` for collection operations.
///
/// Equality and hashing are based on `id` only: `Environment(id: "dev")` and
/// `Environment(id: "dev", description: "Development")` are the same environment.  `description` is presentation only.
///
/// An `id` can never be empty or whitespace-only.  Passing one to `init(id:description:)` is a programmer error and
/// stops execution with a precondition failure; decoding one from JSON throws `DecodingError.dataCorrupted`.
public struct Environment: Identifiable, JSONSerializable, Hashable, Sendable {

    /// Initializes a new instance of `Environment`
    /// - Parameters:
    ///   - id: A unique name for the environment.  The name should be unique to the host group.
    ///   - description: A descriptive name of the environment.
    /// - Precondition: `id` is not empty or whitespace-only.
    public init(id: String, description: String? = nil) {
        precondition(Self.isValid(id: id), "Environment id cannot be empty or whitespace-only.")
        self.id = id
        self.description = description
    }

    /// The unique identifier for the environment.  e.g. DevMain, TestMain, TestRelease, Production.
    /// Never empty or whitespace-only, and immutable because it is the environment's identity.
    public let id: String

    /// The description of the environment.
    public var description: String?

    /// A presentation name.  Returns description by default or id if description is nil.
    public var displayName: String {
        description?.nilIfEmpty() ?? id
    }

    /// Two environments are equal when their `id`s match; `description` is ignored.
    public static func == (lhs: Environment, rhs: Environment) -> Bool {
        lhs.id == rhs.id
    }

    /// Hashes `id` only, consistent with `==`.
    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    /// An identifier must contain at least one non-whitespace character.
    private static func isValid(id: String) -> Bool {
        id.contains { $0.isWhitespace == false }
    }
}

// MARK: - Codable

extension Environment {

    private enum CodingKeys: String, CodingKey {
        case id
        case description
    }

    /// Decodes an environment, throwing (rather than trapping) if `id` is empty or whitespace-only.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        guard Self.isValid(id: id) else {
            throw DecodingError.dataCorruptedError(forKey: .id,
                                                   in: container,
                                                   debugDescription: "Environment id cannot be empty or whitespace-only.")
        }
        self.id = id
        self.description = try container.decodeIfPresent(String.self, forKey: .description)
    }
}
