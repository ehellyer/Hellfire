//
//  DateCoding.swift
//  Hellfire
//
//  Created by Ed Hellyer on 12/9/26.
//

import Foundation

//MARK: - DateFormat

/// A type that names a `DateCodingStrategy` so it can be used as a property wrapper generic argument.
///
/// Use the built-in catalog, or declare a custom format in one line:
///
/// ```swift
/// enum DayMonthYear: DateFormat { static let strategy = DateCodingStrategy.format("dd/MM/yyyy") }
///
/// struct Invoice: JSONSerializable {
///     @DateCoding<DayMonthYear> var issued: Date
///     @OptionalDateCoding<ISO8601> var paid: Date?
/// }
/// ```
public protocol DateFormat: Sendable {
    /// The strategy used to encode and decode the property.
    static var strategy: DateCodingStrategy { get }
}

//MARK: - Built-in format catalog

/// ISO 8601 internet date/time, e.g. `2024-05-01T13:45:00Z`.
public enum ISO8601: DateFormat {
    public static let strategy = DateCodingStrategy.iso8601
}

/// ISO 8601 with fractional seconds, e.g. `2024-05-01T13:45:00.123Z`.
public enum ISO8601Fractional: DateFormat {
    public static let strategy = DateCodingStrategy.iso8601WithFractionalSeconds
}

/// ISO 8601 with milliseconds and a colon-separated offset, `yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX`, e.g. `2024-05-01T13:45:00.123+01:00`.
public enum ISO8601Milliseconds: DateFormat {
    public static let strategy = DateCodingStrategy.format("yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX")
}

/// ISO 8601 date/time without a time zone, `yyyy-MM-dd'T'HH:mm:ss`, interpreted as UTC.
public enum ISO8601NoTimeZone: DateFormat {
    public static let strategy = DateCodingStrategy.format("yyyy-MM-dd'T'HH:mm:ss")
}

/// Calendar date only, `yyyy-MM-dd`, interpreted as UTC midnight.
public enum YMD: DateFormat {
    public static let strategy = DateCodingStrategy.format("yyyy-MM-dd")
}

/// RFC 1123 / HTTP date, e.g. `Wed, 01 May 2024 13:45:00 GMT`.
public enum RFC1123: DateFormat {
    public static let strategy = DateCodingStrategy.format("EEE, dd MMM yyyy HH:mm:ss zzz")
}

/// Seconds since 1970 as a JSON number.
public enum EpochSeconds: DateFormat {
    public static let strategy = DateCodingStrategy.secondsSince1970
}

/// Milliseconds since 1970 as a JSON number.
public enum EpochMilliseconds: DateFormat {
    public static let strategy = DateCodingStrategy.millisecondsSince1970
}

/// Hellfire's default strategy (`DateCodingStrategy.hellfireDefault`).
public enum HellfireDefaultDate: DateFormat {
    public static let strategy = DateCodingStrategy.hellfireDefault
}

//MARK: - Property wrappers

/// Encodes and decodes a non-optional `Date` property using `Format`.
@propertyWrapper
public struct DateCoding<Format: DateFormat>: Codable, Sendable, Hashable {

    public var wrappedValue: Date

    public init(wrappedValue: Date) {
        self.wrappedValue = wrappedValue
    }

    public init(from decoder: any Decoder) throws {
        self.wrappedValue = try Format.strategy.decode(from: decoder)
    }

    public func encode(to encoder: any Encoder) throws {
        try Format.strategy.encode(wrappedValue, to: encoder)
    }
}

/// Encodes and decodes an optional `Date` property using `Format`.
///
/// - A missing key or JSON `null` decodes as `nil`.
/// - A value that does not match `Format` throws `DecodingError.dataCorrupted` (use `@LenientOptionalDateCoding` to get `nil` instead).
/// - `nil` is omitted from the encoded JSON.
@propertyWrapper
public struct OptionalDateCoding<Format: DateFormat>: Codable, Sendable, Hashable {

    public var wrappedValue: Date?

    public init(wrappedValue: Date?) {
        self.wrappedValue = wrappedValue
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.wrappedValue = container.decodeNil() ? nil : try Format.strategy.decode(from: decoder)
    }

    public func encode(to encoder: any Encoder) throws {
        guard let wrappedValue else {
            var container = encoder.singleValueContainer()
            try container.encodeNil()
            return
        }
        try Format.strategy.encode(wrappedValue, to: encoder)
    }
}

/// Like `@OptionalDateCoding`, but a value that does not match `Format` decodes as `nil` instead of throwing.
@propertyWrapper
public struct LenientOptionalDateCoding<Format: DateFormat>: Codable, Sendable, Hashable {

    public var wrappedValue: Date?

    public init(wrappedValue: Date?) {
        self.wrappedValue = wrappedValue
    }

    public init(from decoder: any Decoder) throws {
        self.wrappedValue = try? Format.strategy.decode(from: decoder)
    }

    public func encode(to encoder: any Encoder) throws {
        guard let wrappedValue else {
            var container = encoder.singleValueContainer()
            try container.encodeNil()
            return
        }
        try Format.strategy.encode(wrappedValue, to: encoder)
    }
}

//MARK: - Missing-key handling for optional wrappers

extension KeyedDecodingContainer {

    /// Decodes a missing key as `nil` instead of throwing `keyNotFound`.
    public func decode<F>(_ type: OptionalDateCoding<F>.Type, forKey key: Key) throws -> OptionalDateCoding<F> {
        try decodeIfPresent(type, forKey: key) ?? OptionalDateCoding<F>(wrappedValue: nil)
    }

    /// Decodes a missing key as `nil` instead of throwing `keyNotFound`.
    public func decode<F>(_ type: LenientOptionalDateCoding<F>.Type, forKey key: Key) throws -> LenientOptionalDateCoding<F> {
        try decodeIfPresent(type, forKey: key) ?? LenientOptionalDateCoding<F>(wrappedValue: nil)
    }
}

extension KeyedEncodingContainer {

    /// Omits the key when the wrapped value is `nil`.
    public mutating func encode<F>(_ value: OptionalDateCoding<F>, forKey key: Key) throws {
        guard value.wrappedValue != nil else { return }
        try encodeIfPresent(value, forKey: key)
    }

    /// Omits the key when the wrapped value is `nil`.
    public mutating func encode<F>(_ value: LenientOptionalDateCoding<F>, forKey key: Key) throws {
        guard value.wrappedValue != nil else { return }
        try encodeIfPresent(value, forKey: key)
    }
}
