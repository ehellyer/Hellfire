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
///
/// A `Host` is validated when it is created (and when it is decoded from JSON), so an existing `Host` always produces a
/// well-formed `baseURL`.  Properties are immutable; to change a host, create a new one.
public struct Host: JSONSerializable, Sendable {

    /// Creates a validated host configuration.
    ///
    /// The host path is normalized: leading, trailing and repeated slashes are removed, so `"/api//v1.0.0/"`,
    /// `"api/v1.0.0"` and `"api/v1.0.0/"` are equivalent.  An empty (or all-slash) path is treated as no path.
    ///
    /// - Parameters:
    ///   - protocol: The network protocol to use (e.g., http, https).
    ///   - host: The host name (e.g., "api.example.com"), an IPv4 address, or a bracketed IPv6 address (e.g., "[::1]").
    ///     Must not include a scheme, port or path.  Internationalized names must be given in their ASCII (punycode) form.
    ///   - hostPort: An optional custom port in `1...65535`. If nil, the default for the protocol will be used.
    ///   - hostPath: An optional static path to append to the base URL (e.g., "api/v1.0.0").
    /// - Throws: `HostError` describing the first invalid component.
    public init(`protocol`: IAPType,
                host: String,
                hostPort: Int? = nil,
                hostPath: String? = nil) throws(HostError) {

        try Self.validate(host: host)
        if let hostPort, Self.validPorts.contains(hostPort) == false {
            throw HostError.invalidPort(hostPort)
        }
        let segments = try Self.normalizedPathSegments(hostPath)

        // Every component has been validated against the URL grammar above, so joining them cannot produce a URL with a
        // different structure (e.g., an injected query or fragment).
        let port = hostPort.map { ":\($0)" } ?? ""
        let path = segments.isEmpty ? "/" : "/" + segments.joined(separator: "/") + "/"
        let urlString = "\(`protocol`.rawValue)://\(host)\(port)\(path)"
        guard let url = URL(string: urlString) else {
            throw HostError.malformedURL(urlString)
        }

        self.protocol = `protocol`
        self.host = host
        self.hostPort = hostPort
        self.hostPath = segments.isEmpty ? nil : segments.joined(separator: "/")
        self.baseURL = url
    }

    /// The network protocol to be used (e.g., "http", "https").
    public let `protocol`: IAPType

    /// The hostname or address (e.g., "server.domain.com").
    public let host: String

    /// The port number used by the host. If nil, the default port for the given protocol is assumed.
    public let hostPort: Int?

    /// The normalized path appended to the host, without leading or trailing slashes (e.g., "api/v1.0.0"), or nil if
    /// there is no path.
    public let hostPath: String?

    /// The fully assembled base URL, always ending in `/` so relative endpoint paths resolve beneath it.
    ///
    /// Example: `https://server.domain.com:8080/api/v1.0.0/`
    public let baseURL: URL

    /// The fully assembled URL string, including protocol, host, optional port, and optional host path.
    ///
    /// Example output: `https://server.domain.com:8080/api/`
    public var fullHostPath: String {
        baseURL.absoluteString
    }
}

// MARK: - Validation

extension Host {

    /// Valid TCP/UDP port numbers.  Port 0 is reserved and cannot be connected to.
    private static let validPorts = 1...65535

    /// Characters allowed in a single path segment: the URL path character set, minus the segment separator.
    /// This excludes `?` and `#` (which would start a query or fragment), `%`, whitespace and non-ASCII characters.
    private static let pathSegmentCharacters = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/%"))

    /// Characters allowed in a host label: ASCII letters, digits and hyphen (RFC 1123), plus underscore.
    ///
    /// Underscore is not valid in strict RFC 1123 host names, but it is common in internal DNS and container service
    /// names (e.g., `api_service.local`) and is accepted by URL parsing, so it is allowed.
    private static let hostLabelCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")

    /// Characters allowed inside the brackets of an IPv6 literal (including IPv4-mapped forms such as `::ffff:1.2.3.4`).
    private static let ipv6Characters = CharacterSet(charactersIn: "0123456789abcdefABCDEF:.")

    /// Validates a host name, IPv4 address or bracketed IPv6 address.
    private static func validate(host: String) throws(HostError) {
        // Bracketed IPv6 literal, e.g. "[::1]".
        if host.hasPrefix("[") && host.hasSuffix("]") && host.count > 2 {
            let address = host.dropFirst().dropLast()
            guard address.contains(":"),
                  address.unicodeScalars.allSatisfy(ipv6Characters.contains) else {
                throw HostError.invalidHost(host)
            }
            return
        }

        // Host name or IPv4 address: dot-separated labels, each 1-63 characters, not starting or ending with a hyphen.
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.isEmpty == false, host.utf8.count <= 253 else {
            throw HostError.invalidHost(host)
        }
        for label in labels {
            guard (1...63).contains(label.utf8.count),
                  label.hasPrefix("-") == false,
                  label.hasSuffix("-") == false,
                  label.unicodeScalars.allSatisfy(hostLabelCharacters.contains) else {
                throw HostError.invalidHost(host)
            }
        }
    }

    /// Splits a host path into validated segments, dropping empty segments produced by leading, trailing or repeated
    /// slashes.
    private static func normalizedPathSegments(_ hostPath: String?) throws(HostError) -> [String] {
        guard let hostPath else { return [] }
        let segments = hostPath.split(separator: "/").map(String.init)
        for segment in segments {
            guard segment != ".", segment != "..",
                  segment.unicodeScalars.allSatisfy(pathSegmentCharacters.contains) else {
                throw HostError.invalidPathSegment(segment)
            }
        }
        return segments
    }
}

// MARK: - Errors

/// Errors thrown when a `Host` cannot be created because one of its components is invalid.
public enum HostError: Error, Sendable, Equatable {

    /// The host is empty, or is not a valid host name, IPv4 address or bracketed IPv6 address.
    /// Common causes: including a scheme ("https://"), port (":8080"), path ("/v1"), whitespace or non-ASCII characters.
    case invalidHost(String)

    /// The port is outside `1...65535`.
    case invalidPort(Int)

    /// A path segment is `.` or `..`, or contains a character that is not allowed in a URL path
    /// (e.g., whitespace, `?`, `#`, `%` or non-ASCII characters).
    case invalidPathSegment(String)

    /// The validated components still failed to form a URL.  This indicates a gap in validation and should not occur.
    case malformedURL(String)
}

// MARK: - Codable

extension Host {

    private enum CodingKeys: String, CodingKey {
        case `protocol`
        case host
        case hostPort
        case hostPath
    }

    /// Decodes a host and applies the same validation as `init(protocol:host:hostPort:hostPath:)`, so JSON cannot
    /// produce an invalid `Host`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        do {
            try self.init(protocol: try container.decode(IAPType.self, forKey: .protocol),
                          host: try container.decode(String.self, forKey: .host),
                          hostPort: try container.decodeIfPresent(Int.self, forKey: .hostPort),
                          hostPath: try container.decodeIfPresent(String.self, forKey: .hostPath))
        } catch let error as HostError {
            throw DecodingError.dataCorrupted(DecodingError.Context(codingPath: decoder.codingPath,
                                                                    debugDescription: "Invalid host: \(error)",
                                                                    underlyingError: error))
        }
    }

    /// Encodes the host's components.  `baseURL` is derived, so it is not encoded.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(`protocol`, forKey: .protocol)
        try container.encode(host, forKey: .host)
        try container.encodeIfPresent(hostPort, forKey: .hostPort)
        try container.encodeIfPresent(hostPath, forKey: .hostPath)
    }
}

/// `Hashable` and `Equatable` are synthesized from every stored property, so two hosts are equal only when protocol, host,
/// port and (normalized) path all match.  `baseURL` is derived from those, so it never makes otherwise-equal hosts differ.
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
