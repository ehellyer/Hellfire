//
//  JSONSerializable.swift
//  HellFire
//
//  Created by Ed Hellyer on 11/01/17.
//  Copyright © 2017 Ed Hellyer. All rights reserved.
//

import Foundation

//MARK: - JSONSerializable protocol Definition

/// A protocol that extends `Codable` with convenient JSON serialization and deserialization methods.
///
/// `JSONSerializable` provides a streamlined interface for encoding and decoding types to and from JSON.
/// Types conforming to this protocol gain automatic implementations for converting to JSON data, strings,
/// and dictionary representations with comprehensive error handling.
///
/// Conform your types to `JSONSerializable` to gain automatic JSON conversion capabilities:
///
/// ```swift
/// struct User: JSONSerializable {
///     let id: Int
///     let name: String
///
///     @DateCoding<YMD>
///     var birthday: Date
///
///     @OptionalDateCoding<ISO8601Fractional>
///     var lastSeen: Date?
/// }
///
/// // Encoding
/// let jsonData = try user.toJSONData()
/// let jsonString = try user.toJSONString()
///
/// // Decoding
/// let decodedUser = try User.initialize(jsonData: jsonData)
/// ```
///
/// Customize the coders for a whole model by overriding `coderConfiguration`:
///
/// ```swift
/// extension User {
///     static var coderConfiguration: JSONCoderConfiguration {
///         JSONCoderConfiguration(dateStrategy: .secondsSince1970, keyStrategy: .snakeCase)
///     }
/// }
/// ```
public protocol JSONSerializable: Codable, SendableMetatype {

    /// The encoder/decoder configuration used by this type.  Defaults to `JSONCoderConfiguration.default`.
    static var coderConfiguration: JSONCoderConfiguration { get }

    /// Serializes the instance into JSON-encoded data.
    ///
    /// - Returns: The JSON-encoded data representation of the instance.
    /// - Throws: `JSONSerializableError.encodingError` if encoding fails.
    func toJSONData() throws -> Data

    /// Serializes the instance into a UTF-8 JSON string.
    ///
    /// - Returns: A JSON string representation of the instance.
    /// - Throws: `JSONSerializableError.encodingError` if encoding fails.
    func toJSONString() throws -> String

    /// Serializes the instance into a dictionary representation.
    ///
    /// - Note: Only types that encode to a JSON object can be represented this way; arrays and fragments throw.
    /// - Returns: A dictionary representation of the instance.
    /// - Throws: `JSONSerializableError.encodingError` if the instance does not encode to a JSON object.
    func toJSONObject() throws -> Dictionary<String, Any>

    /// Creates a new instance from JSON-encoded data.
    ///
    /// If `jsonData` is `nil`, it attempts to decode from an empty JSON object (`{}`),
    /// which succeeds only if all properties have default values or are optional.
    ///
    /// - Parameters:
    ///   - jsonData: The UTF-8 encoded JSON data to decode. If `nil`, attempts to decode from an empty JSON object.
    ///   - codingUserInfo: A dictionary of user-defined keys and values to provide context for decoding.
    /// - Returns: A new instance of the conforming type.
    /// - Throws: `JSONSerializableError.decodingError` if decoding fails.
    static func initialize(jsonData: Data?, codingUserInfo: [CodingUserInfoKey : any Sendable]) throws -> Self
}

//MARK: - JSONSerializable protocol Implementation

public extension JSONSerializable {

    static var coderConfiguration: JSONCoderConfiguration { .default }

    func toJSONData() throws -> Data {
        try Self.encode(self, typeName: Self.typeName, configuration: Self.coderConfiguration)
    }

    func toJSONString() throws -> String {
        // JSONEncoder always produces UTF-8, so decoding cannot fail.
        String(decoding: try self.toJSONData(), as: UTF8.self)
    }

    func toJSONObject() throws -> Dictionary<String, Any> {
        let modelData = try self.toJSONData()
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: modelData, options: .fragmentsAllowed)
        } catch {
            throw JSONSerializableError.encodingError.exception(message: "Unable to convert '\(Self.typeName)' to a JSON object.  Error message: \(error)")
        }
        guard let dictionary = object as? [String: Any] else {
            throw JSONSerializableError.encodingError.exception(message: "Error, '\(Self.typeName)' does not encode to a JSON object and cannot be converted to a Dictionary.")
        }
        return dictionary
    }

    static func initialize(jsonData: Data?, codingUserInfo: [CodingUserInfoKey : any Sendable] = [:]) throws -> Self {
        /*
         Nil coalesce to empty representation and let JSONDecoder determine if the definition supports it.
         If the model definition does not support empty object, JSONSerializable will throw a decoder
         exception and this will then be handled by the caller as a failed decode operation with all the
         necessary information to triage.
         */
        try Self.decode(Self.self,
                        from: jsonData ?? Data("{}".utf8),
                        typeName: Self.typeName,
                        configuration: Self.coderConfiguration,
                        codingUserInfo: codingUserInfo)
    }

    /// Initialize a new instance from a dictionary representation.
    ///
    /// If the `dictionary` parameter is `nil`, it attempts to create an instance from an empty JSON object representation (`{}`).
    ///
    /// - Parameter dictionary: The dictionary representation of the type to be decoded.
    /// - Throws: `JSONSerializableError.decodingError` if the dictionary cannot be serialized to JSON data or if decoding fails.
    init(dictionary: [String: Any]?) throws {
        if let dictionary {
            let data: Data
            do {
                data = try JSONSerialization.data(withJSONObject: dictionary, options: [])
            } catch {
                throw JSONSerializableError.decodingError.exception(message: "Unable to serialize dictionary for '\(Self.typeName)'.  Error message: \(error)")
            }
            self = try Self.initialize(jsonData: data)
        } else {
            self = try Self.initialize(jsonData: nil)
        }
    }
}

//MARK: - JSONSerializable Array Implementation

extension Array: JSONSerializable where Element: JSONSerializable {

    /// Arrays use their element's coder configuration.
    public static var coderConfiguration: JSONCoderConfiguration { Element.coderConfiguration }

    /// Creates a new array instance from JSON-encoded data.
    ///
    /// If `jsonData` is `nil`, it decodes from an empty JSON array (`[]`), which always succeeds and returns an empty array.
    public static func initialize(jsonData: Data?, codingUserInfo: [CodingUserInfoKey : any Sendable] = [:]) throws -> [Element] {
        try Self.decode([Element].self,
                        from: jsonData ?? Data("[]".utf8),
                        typeName: Self.typeName,
                        configuration: Self.coderConfiguration,
                        codingUserInfo: codingUserInfo)
    }
}

//MARK: - Coding helpers

extension JSONSerializable {

    fileprivate static var typeName: String {
        String(describing: Self.self)
    }

    fileprivate static func debugCodingPath(_ codingPath: [any CodingKey]) -> String {
        codingPath.reduce("") { path, key in
            if let index = key.intValue {
                return path + "[\(index)]"
            }
            return path.isEmpty ? key.stringValue : path + "." + key.stringValue
        }
    }

    fileprivate static func encode<T: Encodable>(_ value: T,
                                                 typeName: String,
                                                 configuration: JSONCoderConfiguration) throws -> Data {
        do {
            return try configuration.makeEncoder().encode(value)
        } catch EncodingError.invalidValue(let invalidValue, let context) {
            let message = "An error occurred encoding object of type \(typeName).  Error message: \(context.debugDescription)  Invalid Value: \(invalidValue)   Encoding path: \(debugCodingPath(context.codingPath))."
            throw JSONSerializableError.encodingError.invalidValue(message: message)
        } catch {
            let message = "An error occurred encoding object of type \(typeName).  Error message: \(error)."
            throw JSONSerializableError.encodingError.exception(message: message)
        }
    }

    fileprivate static func decode<T: Decodable>(_ type: T.Type,
                                                 from data: Data,
                                                 typeName: String,
                                                 configuration: JSONCoderConfiguration,
                                                 codingUserInfo: [CodingUserInfoKey : any Sendable]) throws -> T {
        let decoder = configuration.makeDecoder()
        for (key, value) in codingUserInfo {
            decoder.userInfo[key] = value
        }

        do {
            return try decoder.decode(type, from: data)
        } catch DecodingError.keyNotFound(let codingKey, let context) {
            let message = "Key not found error decoding instance of `\(typeName)`.\nExpected value for key '\(codingKey.stringValue)'.\nDecoding path: \(debugCodingPath(context.codingPath))\nError message: \(context.debugDescription)"
            throw JSONSerializableError.decodingError.keyNotFound(message: message)
        } catch DecodingError.typeMismatch(let expectedKeyType, let context) {
            let message = "Type mismatch error decoding instance of '\(typeName)'.\nExpected Type: \(expectedKeyType)\nDecoding path: \(debugCodingPath(context.codingPath)).\nError message: \(context.debugDescription)"
            throw JSONSerializableError.decodingError.typeMismatch(message: message)
        } catch DecodingError.valueNotFound(let missingKeyType, let context) {
            let message = "Value not found error decoding instance of '\(typeName)'.\nMissing value for type: \(missingKeyType)\nDecoding path: \(debugCodingPath(context.codingPath)).\nError message: \(context.debugDescription)"
            throw JSONSerializableError.decodingError.valueNotFound(message: message)
        } catch DecodingError.dataCorrupted(let context) {
            let message = "Data corrupted when decoding instance of '\(typeName)'.\nDecoding path: \(debugCodingPath(context.codingPath))\nError message: \(context.debugDescription)"
            throw JSONSerializableError.decodingError.dataCorrupted(message: message)
        } catch {
            let message = "Exception decoding type '\(typeName)'.\nError message: \(error)"
            throw JSONSerializableError.decodingError.exception(message: message)
        }
    }
}

//MARK: - JSONSerializableError

public enum JSONSerializableError: Error, Sendable {

    public enum encodingError: Error, Sendable {
        case invalidValue(message: String)
        case exception(message: String)
    }

    public enum decodingError: Error, Sendable {
        case keyNotFound(message: String)
        case typeMismatch(message: String)
        case valueNotFound(message: String)
        case dataCorrupted(message: String)
        case exception(message: String)
    }
}

extension JSONSerializableError.decodingError: CustomStringConvertible {
    public var description: String {
        switch self {
            case .keyNotFound(let message),
                 .valueNotFound(let message),
                 .dataCorrupted(let message),
                 .typeMismatch(let message),
                 .exception(let message):
                return message
        }
    }

    public var localizedDescription: String {
        return self.description
    }
}

extension JSONSerializableError.encodingError: CustomStringConvertible {
    public var description: String {
        switch self {
            case .invalidValue(let message),
                 .exception(let message):
                return message
        }
    }

    public var localizedDescription: String {
        return self.description
    }
}
