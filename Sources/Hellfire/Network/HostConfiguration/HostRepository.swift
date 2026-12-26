//
//  HostRepository.swift
//  Hellfire
//
//  Created by Ed Hellyer on 5/26/25.
//  Copyright © 2025 Ed Hellyer. All rights reserved.
//

/// A repository that manages a collection of `HostGroup`s, allowing resolution of host configurations across multiple environments.
/// Useful for managing service endpoints in development, staging, and production.
public struct HostRepository: JSONSerializable, Sendable {

    /// Creates an empty repository for the given environments.
    ///
    /// - Parameter environments: The environments host groups may use.
    /// - Throws: `HostRepositoryError.duplicateEnvironment` if `environments` contains the same `id` more than once.
    public init(environments: [Environment]) throws(HostRepositoryError) {
        try HostGroup.validateUnique(environments)
        self.environments = environments
        self.hostGroups = []
    }

    /// The environments host groups may use.  Unique by `Environment.id`.
    public private(set) var environments: [Environment]

    /// Internal collection of host groups.  Every group's `id` is unique within the repository, and every group's
    /// environments are among the repository's `environments`.  Both rules are enforced by `add(hostGroup:)` and when
    /// decoding from JSON.
    private var hostGroups: [HostGroup]

    /// Adds a new host group to the repository.
    ///
    /// - Parameter hostGroup: The `HostGroup` to be added.
    /// - Throws:
    ///   - `HostRepositoryError.hostGroupAlreadyExists` if a group with the same `id` is already registered, even if
    ///     its host configurations differ.
    ///   - `HostRepositoryError.environmentNotInRepository` if the group declares an environment that is not in this
    ///     repository's `environments`.
    public mutating func add(hostGroup: HostGroup) throws(HostRepositoryError) {
        try Self.validate(hostGroup, environments: environments, existingGroups: hostGroups)
        self.hostGroups.append(hostGroup)
    }

    /// Checks that `hostGroup` can join a repository with the given environments and groups.  Shared by
    /// `add(hostGroup:)` and `init(from:)` so both apply exactly the same rules.
    private static func validate(_ hostGroup: HostGroup,
                                 environments: [Environment],
                                 existingGroups: [HostGroup]) throws(HostRepositoryError) {
        if existingGroups.contains(where: { $0.id == hostGroup.id }) {
            throw HostRepositoryError.hostGroupAlreadyExists(hostGroup)
        }
        if let unknown = hostGroup.environments.first(where: { environments.contains($0) == false }) {
            throw HostRepositoryError.environmentNotInRepository(unknown, hostGroupId: hostGroup.id)
        }
    }

    /// Resolves the `Host` for a given host group and environment.
    ///
    /// - Parameters:
    ///   - hostGroupId: The identifier of the host group.
    ///   - environment: The environment for which the host is needed (e.g., dev, test, prod).
    /// - Returns: The resolved `Host`.
    /// - Throws:
    ///   - `HostRepositoryError.groupNotFound` if no group has the given identifier.
    ///   - `HostRepositoryError.invalidEnvironment` if the group does not declare the environment.
    ///   - `HostRepositoryError.hostNotConfigured` if the group declares the environment but has no host for it yet.
    public func resolveHost(in hostGroupId: HostGroupId, for environment: Environment) throws(HostRepositoryError) -> Host {
        guard let hostGroup = hostGroups.first(where: { $0.id == hostGroupId }) else {
            throw HostRepositoryError.groupNotFound(hostGroupId)
        }

        guard let host = try hostGroup.host(for: environment) else {
            throw HostRepositoryError.hostNotConfigured(hostGroupId, environment)
        }

        return host
    }

    /// Returns a list of host group identifiers
    /// - Returns: An array of identifiers used to identify registered host group configurations.
    public func listHostGroupIds() -> [HostGroupId] {
        return hostGroups.map { $0.id }
    }
}

// MARK: - Codable

extension HostRepository {

    private enum CodingKeys: String, CodingKey {
        case environments
        case hostGroups
    }

    /// Decodes a repository, applying the same rules as `init(environments:)` and `add(hostGroup:)`: environments must
    /// be unique, host group `id`s must be unique, and every group's environments must be among the repository's
    /// `environments`.
    ///
    /// Without these checks a hand-edited or corrupted file could register duplicate groups (and `resolveHost(in:for:)`
    /// would silently use whichever came first) or groups whose environments the repository doesn't know about.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let environments = try container.decode([Environment].self, forKey: .environments)
        let decodedGroups = try container.decode([HostGroup].self, forKey: .hostGroups)

        do {
            try HostGroup.validateUnique(environments)
        } catch {
            throw DecodingError.dataCorruptedError(forKey: .environments,
                                                   in: container,
                                                   debugDescription: "Invalid repository environments: \(error)")
        }

        var hostGroups: [HostGroup] = []
        for group in decodedGroups {
            do {
                try Self.validate(group, environments: environments, existingGroups: hostGroups)
            } catch {
                throw DecodingError.dataCorruptedError(forKey: .hostGroups,
                                                       in: container,
                                                       debugDescription: "Invalid host group '\(group.id)': \(error)")
            }
            hostGroups.append(group)
        }
        self.environments = environments
        self.hostGroups = hostGroups
    }
}

/// Defines errors that can occur when interacting with a `HostRepository` or `HostGroup`.
public enum HostRepositoryError: Swift.Error, Equatable, Sendable {

    /// The specified group was not found in the repository.
    case groupNotFound(HostGroupId)

    /// The environment is not one of the host group's declared environments.
    case invalidEnvironment(Environment)

    /// The host group declares the environment but has no host configured for it.
    case hostNotConfigured(HostGroupId, Environment)

    /// The specified host group already exists in the repository.
    case hostGroupAlreadyExists(HostGroup)

    /// The host group declares an environment that is not in the repository's `environments`.
    case environmentNotInRepository(Environment, hostGroupId: HostGroupId)

    /// An environment list contains the same `Environment.id` more than once.
    case duplicateEnvironment(Environment)
}
