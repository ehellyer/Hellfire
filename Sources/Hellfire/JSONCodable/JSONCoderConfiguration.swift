//
//  JSONCoderConfiguration.swift
//  Hellfire
//
//  Created by Ed Hellyer on 12/9/26.
//

import Foundation
import Synchronization

/// Describes how `Date` values are written to and read from JSON.
///
/// String formats always use the `en_US_POSIX` locale and the Gregorian calendar, so parsing does not depend on the device's
/// region, 12/24-hour setting or calendar.
public indirect enum DateCodingStrategy: Sendable, Hashable {

    /// ISO 8601 internet date/time, e.g. `2024-05-01T13:45:00Z`.  Decoding also accepts `+00:00` and `-0000` offsets.
    case iso8601

    /// ISO 8601 with fractional seconds, e.g. `2024-05-01T13:45:00.123Z`.
    case iso8601WithFractionalSeconds

    /// A fixed `DateFormatter` pattern, e.g. `"yyyy-MM-dd"`.  The time zone defaults to GMT.
    case format(String, timeZone: TimeZone = .gmt)

    /// Seconds since 00:00:00 UTC on 1 January 1970, as a JSON number.
    case secondsSince1970

    /// Milliseconds since 00:00:00 UTC on 1 January 1970, as a JSON number.
    case millisecondsSince1970

    /// Decodes with the first strategy that succeeds; encodes with the first strategy in the list.
    case firstMatching([DateCodingStrategy])

    /// Hellfire's default: encodes `yyyy-MM-dd'T'HH:mm:ssZ` (as in 4.x, but always in UTC), and decodes that format or any ISO 8601 variant.
    public static let hellfireDefault: DateCodingStrategy = .firstMatching([.format("yyyy-MM-dd'T'HH:mm:ssZ"),
                                                                            .iso8601WithFractionalSeconds,
                                                                            .iso8601])

    //MARK: - String / number conversion

    /// Returns the string representation of the date, or `nil` for numeric strategies.
    public func string(from date: Date) -> String? {
        switch self {
            case .iso8601:
                return date.formatted(Date.ISO8601FormatStyle())
            case .iso8601WithFractionalSeconds:
                return date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
            case .format(let format, let timeZone):
                return DateFormatterCache.formatter(format: format, timeZone: timeZone).string(from: date)
            case .secondsSince1970, .millisecondsSince1970:
                return nil
            case .firstMatching(let strategies):
                return (strategies.first ?? .iso8601).string(from: date)
        }
    }

    /// Parses a date from a JSON string, or returns `nil` if the string does not match.
    public func date(from string: String) -> Date? {
        switch self {
            case .iso8601:
                return try? Date.ISO8601FormatStyle().parse(string)
            case .iso8601WithFractionalSeconds:
                return try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(string)
            case .format(let format, let timeZone):
                return DateFormatterCache.formatter(format: format, timeZone: timeZone).date(from: string)
            case .secondsSince1970:
                return Double(string).map { Date(timeIntervalSince1970: $0) }
            case .millisecondsSince1970:
                return Double(string).map { Date(timeIntervalSince1970: $0 / 1000) }
            case .firstMatching(let strategies):
                return strategies.lazy.compactMap { $0.date(from: string) }.first
        }
    }

    /// Converts a JSON number to a date, or returns `nil` for string strategies.
    public func date(from number: Double) -> Date? {
        switch self {
            case .secondsSince1970:
                return Date(timeIntervalSince1970: number)
            case .millisecondsSince1970:
                return Date(timeIntervalSince1970: number / 1000)
            case .firstMatching(let strategies):
                return strategies.lazy.compactMap { $0.date(from: number) }.first
            case .iso8601, .iso8601WithFractionalSeconds, .format:
                return nil
        }
    }

    //MARK: - Encoder / Decoder

    /// Encodes the date into the encoder's single value container.
    public func encode(_ date: Date, to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
            case .secondsSince1970:
                try container.encode(date.timeIntervalSince1970)
            case .millisecondsSince1970:
                try container.encode(Int64((date.timeIntervalSince1970 * 1000).rounded()))
            case .firstMatching(let strategies):
                try (strategies.first ?? .iso8601).encode(date, to: encoder)
            case .iso8601, .iso8601WithFractionalSeconds, .format:
                try container.encode(self.string(from: date) ?? "")
        }
    }

    /// Decodes a date from the decoder's single value container, throwing `DecodingError.dataCorrupted` if it does not match.
    public func decode(from decoder: any Decoder) throws -> Date {
        let container = try decoder.singleValueContainer()
        let date: Date?
        let rawValue: String
        if let string = try? container.decode(String.self) {
            date = self.date(from: string)
            rawValue = "\"\(string)\""
        } else {
            let number = try container.decode(Double.self)
            date = self.date(from: number)
            rawValue = "\(number)"
        }

        guard let date else {
            throw DecodingError.dataCorrupted(DecodingError.Context(codingPath: decoder.codingPath,
                                                                    debugDescription: "Date value \(rawValue) does not match the date strategy \(self)."))
        }
        return date
    }
}

/// Caches configured `DateFormatter`s, which are expensive to create.  `DateFormatter` is thread-safe for formatting and parsing.
internal enum DateFormatterCache {

    private static let cache = Mutex<[String: DateFormatter]>([:])

    /// Returns a POSIX/Gregorian formatter for the format and time zone.
    static func formatter(format: String, timeZone: TimeZone) -> DateFormatter {
        let key = "\(timeZone.identifier)|\(format)"
        return cache.withLock { formatters in
            if let formatter = formatters[key] {
                return formatter
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = timeZone
            formatter.dateFormat = format
            formatters[key] = formatter
            return formatter
        }
    }
}

/// The encoder/decoder configuration used by a `JSONSerializable` type.
///
/// Override `static var coderConfiguration` on a model to change it for that model (and arrays of it).
public struct JSONCoderConfiguration: Sendable {

    /// How property names map to JSON keys.
    public enum KeyStrategy: Sendable, Hashable {
        /// Use property names (or `CodingKeys`) as-is.
        case useDefaultKeys

        /// Convert camelCase properties to and from snake_case keys.
        case snakeCase
    }

    /// Creates a configuration.
    /// - Parameters:
    ///   - dateStrategy: The strategy for `Date` properties that are not wrapped with `@DateCoding` / `@OptionalDateCoding`.
    ///   - keyStrategy: How property names map to JSON keys.
    ///   - outputFormatting: Output formatting for encoding, e.g. `.sortedKeys`, `.prettyPrinted`.
    public init(dateStrategy: DateCodingStrategy = .hellfireDefault,
                keyStrategy: KeyStrategy = .useDefaultKeys,
                outputFormatting: JSONEncoder.OutputFormatting = []) {
        self.dateStrategy = dateStrategy
        self.keyStrategy = keyStrategy
        self.outputFormatting = outputFormatting
    }

    /// The default configuration.
    public static let `default` = JSONCoderConfiguration()

    /// The strategy for `Date` properties that are not wrapped with `@DateCoding` / `@OptionalDateCoding`.
    public var dateStrategy: DateCodingStrategy

    /// How property names map to JSON keys.
    public var keyStrategy: KeyStrategy

    /// Output formatting for encoding.
    public var outputFormatting: JSONEncoder.OutputFormatting

    /// Builds a configured `JSONEncoder`.
    public func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        let dateStrategy = self.dateStrategy
        encoder.dateEncodingStrategy = .custom { date, encoder in
            try dateStrategy.encode(date, to: encoder)
        }
        encoder.keyEncodingStrategy = (keyStrategy == .snakeCase) ? .convertToSnakeCase : .useDefaultKeys
        encoder.outputFormatting = outputFormatting
        return encoder
    }

    /// Builds a configured `JSONDecoder`.
    public func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        let dateStrategy = self.dateStrategy
        decoder.dateDecodingStrategy = .custom { decoder in
            try dateStrategy.decode(from: decoder)
        }
        decoder.keyDecodingStrategy = (keyStrategy == .snakeCase) ? .convertFromSnakeCase : .useDefaultKeys
        return decoder
    }
}
