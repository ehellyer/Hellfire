//
//  Host.swift
//  HellFire
//
//  Created by Ed Hellyer on 5/26/25.
//  Copyright © 2025 Ed Hellyer. All rights reserved.
//

import Foundation

/// Represents the configuration details for a host, including protocol, host address, port, and relative path.
/// Useful for constructing fully qualified URLs in a configurable manner.
public struct Host: JSONSerializable, Sendable {
    
    /// Initializes a new instance of `HostConfiguration`.
    ///
    /// - Parameters:
    ///   - protocol: The network protocol to use (e.g., http, https).
    ///   - host: The host address (e.g., "api.example.com").
    ///   - hostPort: An optional custom port. If nil, the default for the protocol will be used.
    ///   - hostPath: An optional static path component to append to the base URL.
    public init(`protocol`: IAPType,
                host: String,
                hostPort: Int? = nil,
                hostPath: String? = nil) {
        
        self.protocol = `protocol`
        self.host = host
        self.hostPort = hostPort
        self.hostPath = hostPath
    }
    
    /// The network protocol to be used (e.g., "http", "https").
    public var `protocol`: IAPType
    
    /// The hostname or domain name (e.g., "server.domain.com").
    public var host: String
    
    /// The port number used by the host. If nil, the default port for the given protocol is assumed.
    public var hostPort: Int? = nil
    
    /// An optional path segment to be appended to the host (e.g., "api/v1").
    public var hostPath: String? = nil
    
    /// A computed property that returns the fully assembled URL string,
    /// including protocol, host, optional port, and optional host path.
    ///
    /// Example output: `https://server.domain.com:8080/api/`
    public var fullHostPath: String {
        let port = hostPort.map { ":\($0)" } ?? ""
        let hostPath = hostPath.map { ensureTrailingSlash($0) } ?? ""
        return "\(`protocol`)://\(host)\(port)/\(hostPath)"
    }
    
    /// Ensures that a path string has a trailing slash.
    ///
    /// - Parameter pathPart: The input path string.
    /// - Returns: Returns the path with a trailing slash if it was not already present by removing all '/' chars first, then adding one at the end, ensuring any leading chars are also removed.
    private func ensureTrailingSlash(_ pathPart: String) -> String {
        let _pathPart = pathPart.replacingOccurrences(of: "/", with: "")
        return _pathPart + "/"
    }
}

/// `Hashable` and `Equatable` are synthesized from every stored property, so two hosts are equal only when protocol, host,
/// port and path all match.
extension Host: Hashable {}

extension Host: CustomDebugStringConvertible {
    
    /// Returns a detailed string representation of the configuration for debugging purposes.
    public var debugDescription: String {
        """
        HostConfiguration(
            protocol: \(`protocol`),
            host: \(host),
            hostPort: \(hostPort.map { "\($0)" } ?? "nil"),
            hostPath: \(hostPath ?? "nil"),
            fullHostPath: \(fullHostPath)
        )
        """
    }
}
