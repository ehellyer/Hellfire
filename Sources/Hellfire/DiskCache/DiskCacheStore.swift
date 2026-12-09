//
//  DiskCache.swift
//  HellFire
//
//  Created by Ed Hellyer on 11/01/17.
//  Copyright © 2017 Ed Hellyer. All rights reserved.
//

import Foundation
import Synchronization

/// A cache interface for storing, retrieving, and clearing cached response data.
///
/// Implementations must be thread-safe; `HellfireSession` calls them from arbitrary concurrent contexts.
public protocol CacheStore: Sendable {
    /// Stores the data under the key in the cache bucket for the policy.
    func store(_ data: Data, forKey key: String, policy: CachePolicyType)

    /// Loads the data stored under the key, or `nil` if it is missing or has expired.
    func load(forKey key: String, policy: CachePolicyType) -> Data?

    /// Clears cache data for a specific policy type.
    func clear(policy: CachePolicyType)

    /// Clears all cached data across all policy types.
    func clearAll()
}

// MARK: - CacheKey

/// Builds cache keys from the final `URLRequest`.
internal enum CacheKey {

    /// Returns a stable key for the request.
    ///
    /// The key covers the method, URL, every header (names are case-insensitive), the raw body bytes and the current locale,
    /// so responses fetched with different credentials or content negotiation never share an entry.
    static func make(for request: URLRequest,
                     localeIdentifier: String = Locale.current.identifier) -> String {
        var input = Data()
        func append(_ string: String) {
            input.append(contentsOf: Array(string.utf8))
            input.append(0)  // Field separator so "ab"+"c" never collides with "a"+"bc".
        }

        append(request.httpMethod ?? "GET")
        append(request.url?.absoluteString ?? "")
        let headers = (request.allHTTPHeaderFields ?? [:])
            .map { (name: $0.key.lowercased(), value: $0.value) }
            .sorted { $0.name < $1.name }
        for header in headers {
            append("\(header.name):\(header.value)")
        }
        append(localeIdentifier)
        if let body = request.httpBody {
            input.append(body)
        }
        return MD5Hash.md5(input)
    }
}

// MARK: - DiskCacheStore

/// A concrete implementation of `CacheStore` that stores data on disk using time-based and size-based cache policies.
///
/// All file system access is serialized by an internal lock, so a single instance can be shared freely across tasks.
public final class DiskCacheStore: CacheStore {

    /// Creates a disk cache rooted at `rootPath`.
    /// - Parameters:
    ///   - rootPath: The directory that holds one sub-folder per cache policy.
    ///   - configuration: Maximum byte sizes per policy.
    public init(rootPath: URL,
                configuration: DiskCacheConfiguration = DiskCacheConfiguration()) {
        self.rootPath = rootPath
        self.configuration = configuration

        var bytesUsed: [CachePolicyType: UInt64] = [:]
        var enabled = true
        for policyType in CachePolicyType.cachingCases {
            let folder = Self.folder(for: policyType, rootPath: rootPath)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            } catch {
                enabled = false
            }
            bytesUsed[policyType] = Self.files(in: folder).reduce(0) { $0 + $1.size }
        }
        self.state = Mutex(State(bytesUsed: bytesUsed, isEnabled: enabled))
    }

    /// Creates the default disk cache in the platform's caches directory (valid on every platform, including tvOS).
    /// - Returns: `nil` if the caches directory could not be created.
    public static func makeDefault(configuration: DiskCacheConfiguration = DiskCacheConfiguration()) -> DiskCacheStore? {
        guard let root = try? HellfireStorage.directory(for: .caches, components: ["DiskCache"]) else {
            return nil
        }
        return DiskCacheStore(rootPath: root, configuration: configuration)
    }

    //MARK: - Private API

    private struct State {
        var bytesUsed: [CachePolicyType: UInt64]
        var isEnabled: Bool
    }

    private static let fileExtension = "dkc"
    private let rootPath: URL
    private let configuration: DiskCacheConfiguration
    private let state: Mutex<State>

    private static func folder(for policyType: CachePolicyType, rootPath: URL) -> URL {
        rootPath.appending(component: policyType.folderName, directoryHint: .isDirectory)
    }

    private func fileURL(forKey key: String, policy: CachePolicyType) -> URL {
        Self.folder(for: policy, rootPath: rootPath).appending(component: "\(key).\(Self.fileExtension)")
    }

    /// Lists cache files in the folder with size and creation date, oldest first.
    private static func files(in folder: URL) -> [(url: URL, size: UInt64, created: Date)] {
        let keys: [URLResourceKey] = [.creationDateKey, .fileSizeKey]
        let contents = (try? FileManager.default.contentsOfDirectory(at: folder,
                                                                     includingPropertiesForKeys: keys,
                                                                     options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])) ?? []
        return contents
            .filter { $0.pathExtension == fileExtension }
            .map { url in
                let values = try? url.resourceValues(forKeys: Set(keys))
                return (url, UInt64(values?.fileSize ?? 0), values?.creationDate ?? .distantPast)
            }
            .sorted { $0.created < $1.created }
    }

    /// Removes the oldest files until the policy is at or below 75% of its maximum size.  Must be called inside the lock.
    private func trimIfNeeded(policy: CachePolicyType, state: inout State) {
        let maxBytes = configuration.policyMaxByteSize[policy] ?? 0
        guard (state.bytesUsed[policy] ?? 0) > maxBytes else { return }

        let targetBytes = UInt64(Double(maxBytes) * 0.75)
        for file in Self.files(in: Self.folder(for: policy, rootPath: rootPath)) {
            guard (state.bytesUsed[policy] ?? 0) > targetBytes else { break }
            try? FileManager.default.removeItem(at: file.url)
            state.bytesUsed[policy] = (state.bytesUsed[policy] ?? 0) - min(file.size, state.bytesUsed[policy] ?? 0)
        }
    }

    //MARK: - Internal API

    /// The number of bytes currently stored for the policy.
    func bytesUsed(for policy: CachePolicyType) -> UInt64 {
        state.withLock { $0.bytesUsed[policy] ?? 0 }
    }

    //MARK: - CacheStore

    public func store(_ data: Data, forKey key: String, policy: CachePolicyType) {
        guard data.isEmpty == false, policy != .doNotCache, key.isEmpty == false else { return }

        state.withLock { state in
            guard state.isEnabled else { return }
            let url = fileURL(forKey: key, policy: policy)
            let previousSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 }.map(UInt64.init) ?? 0
            try? FileManager.default.removeItem(at: url)
            guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: data) else { return }

            let used = (state.bytesUsed[policy] ?? 0) - min(previousSize, state.bytesUsed[policy] ?? 0)
            state.bytesUsed[policy] = used + UInt64(data.count)
            trimIfNeeded(policy: policy, state: &state)
        }
    }

    public func load(forKey key: String, policy: CachePolicyType) -> Data? {
        guard policy != .doNotCache, key.isEmpty == false else { return nil }

        return state.withLock { state -> Data? in
            guard state.isEnabled else { return nil }
            let url = fileURL(forKey: key, policy: policy)
            guard let values = try? url.resourceValues(forKeys: [.creationDateKey, .fileSizeKey]) else {
                return nil
            }

            // Expire items whose age exceeds the policy TTL.
            let created = values.creationDate ?? .distantPast
            if abs(created.timeIntervalSinceNow) > TimeInterval(policy.ttlInSeconds) {
                try? FileManager.default.removeItem(at: url)
                let size = UInt64(values.fileSize ?? 0)
                state.bytesUsed[policy] = (state.bytesUsed[policy] ?? 0) - min(size, state.bytesUsed[policy] ?? 0)
                return nil
            }
            return try? Data(contentsOf: url)
        }
    }

    public func clear(policy: CachePolicyType) {
        guard policy != .doNotCache else { return }
        state.withLock { state in
            let folder = Self.folder(for: policy, rootPath: rootPath)
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            state.bytesUsed[policy] = 0
        }
    }

    public func clearAll() {
        for policy in CachePolicyType.cachingCases {
            clear(policy: policy)
        }
    }
}

// MARK: - Supporting Types

/// Configuration structure defining the maximum byte size allowed per cache policy.
public struct DiskCacheConfiguration: Sendable {

    /// Creates a configuration.
    /// - Parameter policyMaxByteSize: Maximum byte size per policy.  Policies not listed default to 0 (every store triggers a trim).
    public init(policyMaxByteSize: [CachePolicyType: UInt64] = CachePolicyType.defaultByteSizes) {
        self.policyMaxByteSize = policyMaxByteSize
    }

    /// Maximum byte size per policy.
    public let policyMaxByteSize: [CachePolicyType: UInt64]
}

/// Enumeration of supported cache policy types, each with a TTL and directory name.
public enum CachePolicyType: CaseIterable, Hashable, Sendable {
    case hour
    case fourHours
    case day
    case week
    case month
    case untilSpaceNeeded
    case doNotCache

    /// Every policy that actually stores data.
    static var cachingCases: [CachePolicyType] {
        allCases.filter { $0 != .doNotCache }
    }

    /// Returns the TTL in seconds for each policy type.
    public var ttlInSeconds: UInt32 {
        switch self {
            case .hour: return 3600
            case .fourHours: return 14400
            case .day: return 86400
            case .week: return 604800
            case .month: return 2721600
            case .untilSpaceNeeded: return 32659200
            case .doNotCache: return 0
        }
    }

    /// Returns the folder name associated with the cache policy type.
    var folderName: String {
        switch self {
            case .hour: return "HourCache"
            case .fourHours: return "FourHourCache"
            case .day: return "DayCache"
            case .week: return "WeekCache"
            case .month: return "MonthCache"
            case .untilSpaceNeeded: return "UntilSpaceNeeded"
            case .doNotCache: return "DoNotCache"
        }
    }

    /// Returns the default maximum byte sizes for all cache policy types.
    public static var defaultByteSizes: [CachePolicyType: UInt64] {
        return [
            .hour: 50 * 1024 * 1024,                    // 50 MB
            .fourHours: 100 * 1024 * 1024,              // 100 MB
            .day: 250 * 1024 * 1024,                    // 250 MB
            .week: 500 * 1024 * 1024,                   // 500 MB
            .month: 1024 * 1024 * 1024,                 // 1 GB
            .untilSpaceNeeded: 1024 * 1024 * 1024       // 1 GB
        ]
    }
}
