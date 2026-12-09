//
//  HellfireStorage.swift
//  Hellfire
//
//  Created by Ed Hellyer on 12/9/26.
//

import Foundation

/// Resolves every on-disk location used by Hellfire so that no other type hard-codes a path.
///
/// Platform rules:
/// - iOS, macOS, visionOS: long-lived support data (the transfer database) lives in `Application Support`, excluded from backup.
///   Purgeable data (response cache, upload bodies, resume data) lives in `Caches`.
/// - tvOS: apps have no persistent local storage; `Documents` and `Application Support` are not writable.  Everything lives in
///   `Caches`, and callers must tolerate the system purging it (see `TransferStore`).
internal enum HellfireStorage {

    /// The kind of data being stored, which decides the base directory.
    enum Kind: Sendable {
        /// Data that should survive app relaunches (e.g. the transfer database).
        case support

        /// Purgeable data that can be regenerated or discarded.
        case caches
    }

    /// `true` on platforms where `Application Support` is writable and persistent.
    static var supportsPersistentStorage: Bool {
#if os(tvOS)
        return false
#else
        return true
#endif
    }

    /// A folder name that keeps apps from colliding when they share a `Library` folder (e.g. non-sandboxed macOS processes).
    static var appIdentifier: String {
        Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
    }

    /// Returns the system base directory for the kind of data.
    /// - Parameters:
    ///   - kind: The kind of data being stored.
    ///   - persistentStorageAvailable: Injected for testing; defaults to the current platform's capability.
    static func baseDirectory(for kind: Kind,
                              persistentStorageAvailable: Bool = supportsPersistentStorage) -> URL {
        switch kind {
            case .support where persistentStorageAvailable:
                return URL.applicationSupportDirectory
            case .support, .caches:
                return URL.cachesDirectory
        }
    }

    /// Returns (and creates if needed) the Hellfire directory for the kind of data.
    /// - Parameters:
    ///   - kind: The kind of data being stored.
    ///   - root: An optional root that replaces the system base directory (tests, app group containers).
    ///   - components: Additional sub-folders appended beneath the Hellfire folder.
    ///   - persistentStorageAvailable: Injected for testing; defaults to the current platform's capability.
    ///   - fileManager: The file manager used to create the directory.
    static func directory(for kind: Kind,
                          root: URL? = nil,
                          components: [String] = [],
                          persistentStorageAvailable: Bool = supportsPersistentStorage,
                          fileManager: FileManager = .default) throws -> URL {
        var url = root ?? baseDirectory(for: kind, persistentStorageAvailable: persistentStorageAvailable)
        url.append(component: "Hellfire")
        url.append(component: appIdentifier)
        for component in components {
            url.append(component: component)
        }
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)

        // Support data is internal bookkeeping that the app can rebuild; keep it out of backups.
        if kind == .support && root == nil && persistentStorageAvailable {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        }
        return url
    }
}
