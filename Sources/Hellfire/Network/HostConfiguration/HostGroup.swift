//
//  HostGroup.swift
//  Hellfire
//
//  Created by Ed Hellyer on 5/26/25.
//  Copyright © 2025 Ed Hellyer. All rights reserved.
//

import Foundation

/// A `HostGroup` represents a logical grouping of host configurations across multiple environments.
/// Each group contains the same logical host (e.g., a service endpoint), but with different settings per environment (e.g., dev, test, production).
///
/// For example, a `HostGroup` for a "DataService" might contain host configurations for dev (`https://dev.api.com`), test (`https://test.api.com`), and production (`https://api.com`).
///
/// A group's environments are unique (by `Environment.id`), and every configured host belongs to one of them.  Both
/// rules are enforced by the initializer, by `add(_:for:)`, and when decoding from JSON.
public struct HostGroup: Identifiable, Hashable, JSONSerializable, Sendable {

    // MARK: - Private API

    /// Internal list of host configurations associated with this group.  Every key is one of `environments`.
    private var hostConfigurations: [Environment: Host] = [:]

    /// The list of environments supported by this host group.
    /// This list determines which environments are valid for host configuration.
    /// Readable within the module so `HostRepository` can check the group against its own environments.
    private(set) var environments: [Environment]

    // MARK: - Public API

    /// Initializes a new `HostGroup` with a unique identifier and supported environments.
    ///
    /// - Parameters:
    ///   - id: The unique identifier for this host group.
    ///   - environments: The list of supported environments of the app to be used by this host group.
    /// - Throws: `HostRepositoryError.duplicateEnvironment` if `environments` contains the same `id` more than once.
    public init(id: HostGroupId, environments: [Environment]) throws(HostRepositoryError) {
        try Self.validateUnique(environments)
        self.id = id
        self.environments = environments
        self.hostConfigurations = [:]
    }

    /// The unique identifier for this host group.
    public var id: HostGroupId

    /// Adds a `Host` configuration for the specified `Environment`.
    ///
    /// - Parameters:
    ///   - host: The host configuration to associate with the environment.
    ///   - environment: The environment for which to associate the host.
    /// - Throws: `HostRepositoryError.invalidEnvironment` if the environment is not supported by this group.
    public mutating func add(_ host: Host, for environment: Environment) throws(HostRepositoryError) {
        guard environments.contains(environment) else {
            throw HostRepositoryError.invalidEnvironment(environment)
        }
        self.hostConfigurations[environment] = host
    }

    /// Removes the `Host` configuration associated with the specified `Environment`.
    ///
    /// - Parameter environment: The environment whose host configuration should be removed.
    /// - Throws: `HostRepositoryError.invalidEnvironment` if the environment is not supported by this group.
    public mutating func removeHost(for environment: Environment) throws(HostRepositoryError) {
        guard environments.contains(environment) else {
            throw HostRepositoryError.invalidEnvironment(environment)
        }
        hostConfigurations[environment] = nil
    }

    /// Retrieves the `Host` configuration for the specified `Environment`, if one exists.
    ///
    /// - Parameter environment: The environment whose host configuration should be retrieved.
    /// - Returns: The `Host` configuration associated with the given environment, or `nil` if none exists.
    /// - Throws: `HostRepositoryError.invalidEnvironment` if the environment is not supported by this group.
    public func host(for environment: Environment) throws(HostRepositoryError) -> Host?  {
        guard environments.contains(environment) else {
            throw HostRepositoryError.invalidEnvironment(environment)
        }
        return hostConfigurations[environment]
    }

    /// Returns a list of environments that are declared but do not yet have a host configuration.
    ///
    /// This function compares the list of declared `environments` with the set of keys
    /// in `hostConfigurations`. Any environment that is expected but does not have an
    /// associated host configuration is considered missing.
    ///
    /// - Returns: An array of `Environment` values that are missing host configurations.
    public func missingConfigurations() -> [Environment] {
        let configured = Set(self.hostConfigurations.keys)
        let missing = environments.filter { !configured.contains($0) }
        return missing
    }

    /// Throws `duplicateEnvironment` for the first environment whose `id` appears more than once.
    static func validateUnique(_ environments: [Environment]) throws(HostRepositoryError) {
        var seen = Set<Environment>()
        for environment in environments where seen.insert(environment).inserted == false {
            throw HostRepositoryError.duplicateEnvironment(environment)
        }
    }
}

// MARK: - Codable

extension HostGroup {

    private enum CodingKeys: String, CodingKey {
        case id
        case environments
        case hostConfigurations
    }

    /// Decodes a host group, applying the same rules as the initializer and `add(_:for:)`: environments must be
    /// unique, and every configured host must belong to one of the group's environments.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(HostGroupId.self, forKey: .id)
        let environments = try container.decode([Environment].self, forKey: .environments)
        let hostConfigurations = try container.decodeIfPresent([Environment: Host].self, forKey: .hostConfigurations) ?? [:]

        do {
            try Self.validateUnique(environments)
        } catch {
            throw DecodingError.dataCorruptedError(forKey: .environments,
                                                   in: container,
                                                   debugDescription: "Invalid host group '\(id)': \(error)")
        }
        if let stray = hostConfigurations.keys.first(where: { environments.contains($0) == false }) {
            throw DecodingError.dataCorruptedError(forKey: .hostConfigurations,
                                                   in: container,
                                                   debugDescription: "Host group '\(id)' configures a host for environment '\(stray.id)', which it does not declare.")
        }

        self.id = id
        self.environments = environments
        self.hostConfigurations = hostConfigurations
    }
}

extension HostGroup: CustomDebugStringConvertible {

    /// A textual representation of this `HostGroup` for debugging purposes.
    ///
    /// Includes the group's ID and the configured host for each environment, listed in the group's declared
    /// environment order so the output is stable.
    public var debugDescription: String {
        let configs = environments.compactMap { environment in
            hostConfigurations[environment].map { "- [\(environment.id)]: \($0.fullHostPath)" }
        }.joined(separator: "\n")

        return """
        HostGroup ID: \(id)
        HostConfigurations:
        \(configs)
        """
    }
}
