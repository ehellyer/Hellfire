//
//  MD5Hash.swift
//  HellFire
//
//  Created by Ed Hellyer on 20/04/2026.
//  Copyright © 2026 Ed Hellyer. All rights reserved.
//

import Foundation

/// A Swift implementation of the MD5 hashing algorithm.
///
/// This namespace computes a 128-bit MD5 hash of a UTF-8 encoded input string.
/// It follows the RFC 1321 specification and is adapted from the original
/// JavaScript implementation by Paul Johnston and SwiftHash by Khoa Pham.
///
/// ### Features:
/// - Converts input strings to MD5 hash in hexadecimal form.
/// - Implements full MD5 bitwise transformation logic.
/// - Includes utility methods for endian conversion and bit manipulation.
/// - Provides safe arithmetic handling with Int32 overflow support.
///
/// `MD5Hash` is a case-less enum used as a namespace; it holds no state and
/// cannot be instantiated. All functions are `static` and dispatched directly.
///
/// > MD5 is not recommended for cryptographic use due to known vulnerabilities.
/// This implementation is intended for legacy compatibility or checksum purposes only.
internal enum MD5Hash {
    
    //MARK: - Internal API
    
    /// Performs an MD5 hash on the Swift unicode input string and returns the resulting hash as a Swift unicode string.
    /// - Parameter input: The Swift unicode input string to be hashed using the MD5 algorithm.
    /// - Returns: An MD5 hash of the input string as a lowercase hexadecimal string.
    static func md5(_ input: String) -> String {
        let utf8Array = utf8CharArray(input)
        let bytes = rstrMD5(utf8Array)
        return rstrToHex(bytes)
    }

    /// Performs an MD5 hash on raw bytes and returns the resulting hash as a lowercase hexadecimal string.
    /// - Parameter input: The bytes to be hashed using the MD5 algorithm.
    /// - Returns: An MD5 hash of the input bytes as a lowercase hexadecimal string.
    static func md5(_ input: Data) -> String {
        let bytes = rstrMD5([UInt8](input))
        return rstrToHex(bytes)
    }

    //MARK: - Private API
    
    /// Converts a Swift string into an array of UTF-8 bytes.
    /// - Parameter input: The input string to be converted.
    /// - Returns: The UTF-8 byte representation of the string.
    private static func utf8CharArray(_ input: String) -> [UInt8] {
        return Array(input.utf8)
    }
    
    /// Converts a byte array into a lowercase hexadecimal string.
    /// - Parameter input: Byte array to convert.
    /// - Returns: A string where each byte is represented by two hexadecimal characters.
    private static func rstrToHex(_ input: [UInt8]) -> String {
        let hex: [UInt8] = Array("0123456789abcdef".utf8)
        var output = [UInt8](repeating: 0, count: input.count * 2)
        
        for (i, byte) in input.enumerated() {
            output[2 * i]     = hex[Int(byte >> 4)]
            output[2 * i + 1] = hex[Int(byte & 0x0F)]
        }
        
        return String(decoding: output, as: UTF8.self)
    }
    
    /// Converts a byte array into an array of 32-bit little-endian words, pre-sized
    /// to include the full MD5 padding block (the 0x80 pad bit and 64-bit length).
    /// - Parameter input: Byte array input.
    /// - Returns: Array of 32-bit integers, zero-padded and sized for MD5 transformation.
    private static func rstrToBinl(_ input: [UInt8]) -> [Int32] {
        let lenInBits = input.count * 8
        // Word count sized so the 0x80 pad bit and the 64-bit length field
        // always have valid indices. This removes the need to defensively
        // unwrap missing entries during the main transform.
        let wordCount = (((lenInBits + 64) >> 9) << 4) + 16
        var output = [Int32](repeating: 0, count: wordCount)
        
        for i in stride(from: 0, to: lenInBits, by: 8) {
            output[i >> 5] |= (Int32(input[i / 8]) & 0xFF) << (Int32(i) % 32)
        }
        
        return output
    }
    
    /// Converts an array of 32-bit little-endian integers into a byte array.
    /// - Parameter input: Array of 32-bit words.
    /// - Returns: Byte array representation of input data.
    private static func binlToRstr(_ input: [Int32]) -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(input.count * 4)
        
        for i in stride(from: 0, to: input.count * 32, by: 8) {
            let value = zeroFillRightShift(input[i >> 5], Int32(i % 32)) & 0xFF
            output.append(UInt8(value))
        }
        
        return output
    }
    
    /// Hashes a byte array using the MD5 algorithm.
    /// - Parameter input: Byte array to hash.
    /// - Returns: Byte array representing the MD5 hash.
    private static func rstrMD5(_ input: [UInt8]) -> [UInt8] {
        return binlToRstr(binlMD5(rstrToBinl(input), lengthInBits: input.count * 8))
    }
    
    /// Common MD5 transformation function shared by all four rounds.
    /// - Parameters:
    ///   - q: Result of the round-specific nonlinear function.
    ///   - a: Current value of the A register.
    ///   - b: Current value of the B register.
    ///   - x: Current block input word.
    ///   - s: Number of bits to rotate left.
    ///   - t: Constant derived from the sine function.
    /// - Returns: Updated value of the A register after transformation.
    private static func md5Common(_ q: Int32, _ a: Int32, _ b: Int32, _ x: Int32, _ s: Int32, _ t: Int32) -> Int32 {
        return safeAdd(bitRotateLeft(safeAdd(safeAdd(a, q), safeAdd(x, t)), s), b)
    }
    
    /// Round 1 of the MD5 transformation.
    private static func md5FF(_ a: Int32, _ b: Int32, _ c: Int32, _ d: Int32, _ x: Int32, _ s: Int32, _ t: Int32) -> Int32 {
        return md5Common((b & c) | ((~b) & d), a, b, x, s, t)
    }
    
    /// Round 2 of the MD5 transformation.
    private static func md5GG(_ a: Int32, _ b: Int32, _ c: Int32, _ d: Int32, _ x: Int32, _ s: Int32, _ t: Int32) -> Int32 {
        return md5Common((b & d) | (c & (~d)), a, b, x, s, t)
    }
    
    /// Round 3 of the MD5 transformation.
    private static func md5HH(_ a: Int32, _ b: Int32, _ c: Int32, _ d: Int32, _ x: Int32, _ s: Int32, _ t: Int32) -> Int32 {
        return md5Common(b ^ c ^ d, a, b, x, s, t)
    }
    
    /// Round 4 of the MD5 transformation.
    private static func md5II(_ a: Int32, _ b: Int32, _ c: Int32, _ d: Int32, _ x: Int32, _ s: Int32, _ t: Int32) -> Int32 {
        return md5Common(c ^ (b | (~d)), a, b, x, s, t)
    }
    
    /// Main MD5 transformation operating on padded 512-bit blocks.
    /// - Parameters:
    ///   - input: Padded message as 32-bit little-endian words. Must already include
    ///     trailing space for the 0x80 pad bit and the 64-bit length field
    ///     (see `rstrToBinl(_:)`).
    ///   - len: Length of the original (unpadded) message in bits.
    /// - Returns: The MD5 hash as four 32-bit little-endian integers (A, B, C, D).
    private static func binlMD5(_ input: [Int32], lengthInBits len: Int) -> [Int32] {
        var x = input
        
        // Append the mandatory 0x80 pad bit immediately after the message.
        x[len >> 5] |= 0x80 << Int32(len % 32)
        
        // Write the 64-bit message length at the end of the final padding block.
        // Lower 32 bits go at `lowIndex`; upper 32 bits at `lowIndex + 1`.
        // For messages shorter than 2^32 bits the upper word is zero, but we
        // set it explicitly so correctness no longer relies on the surrounding
        // buffer already being zero.
        let lowIndex = (((len + 64) >> 9) << 4) + 14
        x[lowIndex]     = Int32(truncatingIfNeeded: len)
        x[lowIndex + 1] = 0
        
        var a: Int32 =  1732584193
        var b: Int32 = -271733879
        var c: Int32 = -1732584194
        var d: Int32 =  271733878
        
        for i in stride(from: 0, to: x.count, by: 16) {
            let oldA = a
            let oldB = b
            let oldC = c
            let oldD = d
            
            a = md5FF(a, b, c, d, x[i + 0],   7, -680876936)
            d = md5FF(d, a, b, c, x[i + 1],  12, -389564586)
            c = md5FF(c, d, a, b, x[i + 2],  17,  606105819)
            b = md5FF(b, c, d, a, x[i + 3],  22, -1044525330)
            a = md5FF(a, b, c, d, x[i + 4],   7, -176418897)
            d = md5FF(d, a, b, c, x[i + 5],  12,  1200080426)
            c = md5FF(c, d, a, b, x[i + 6],  17, -1473231341)
            b = md5FF(b, c, d, a, x[i + 7],  22, -45705983)
            a = md5FF(a, b, c, d, x[i + 8],   7,  1770035416)
            d = md5FF(d, a, b, c, x[i + 9],  12, -1958414417)
            c = md5FF(c, d, a, b, x[i + 10], 17, -42063)
            b = md5FF(b, c, d, a, x[i + 11], 22, -1990404162)
            a = md5FF(a, b, c, d, x[i + 12],  7,  1804603682)
            d = md5FF(d, a, b, c, x[i + 13], 12, -40341101)
            c = md5FF(c, d, a, b, x[i + 14], 17, -1502002290)
            b = md5FF(b, c, d, a, x[i + 15], 22,  1236535329)
            
            a = md5GG(a, b, c, d, x[i + 1],   5, -165796510)
            d = md5GG(d, a, b, c, x[i + 6],   9, -1069501632)
            c = md5GG(c, d, a, b, x[i + 11], 14,  643717713)
            b = md5GG(b, c, d, a, x[i + 0],  20, -373897302)
            a = md5GG(a, b, c, d, x[i + 5],   5, -701558691)
            d = md5GG(d, a, b, c, x[i + 10],  9,  38016083)
            c = md5GG(c, d, a, b, x[i + 15], 14, -660478335)
            b = md5GG(b, c, d, a, x[i + 4],  20, -405537848)
            a = md5GG(a, b, c, d, x[i + 9],   5,  568446438)
            d = md5GG(d, a, b, c, x[i + 14],  9, -1019803690)
            c = md5GG(c, d, a, b, x[i + 3],  14, -187363961)
            b = md5GG(b, c, d, a, x[i + 8],  20,  1163531501)
            a = md5GG(a, b, c, d, x[i + 13],  5, -1444681467)
            d = md5GG(d, a, b, c, x[i + 2],   9, -51403784)
            c = md5GG(c, d, a, b, x[i + 7],  14,  1735328473)
            b = md5GG(b, c, d, a, x[i + 12], 20, -1926607734)
            
            a = md5HH(a, b, c, d, x[i + 5],   4, -378558)
            d = md5HH(d, a, b, c, x[i + 8],  11, -2022574463)
            c = md5HH(c, d, a, b, x[i + 11], 16,  1839030562)
            b = md5HH(b, c, d, a, x[i + 14], 23, -35309556)
            a = md5HH(a, b, c, d, x[i + 1],   4, -1530992060)
            d = md5HH(d, a, b, c, x[i + 4],  11,  1272893353)
            c = md5HH(c, d, a, b, x[i + 7],  16, -155497632)
            b = md5HH(b, c, d, a, x[i + 10], 23, -1094730640)
            a = md5HH(a, b, c, d, x[i + 13],  4,  681279174)
            d = md5HH(d, a, b, c, x[i + 0],  11, -358537222)
            c = md5HH(c, d, a, b, x[i + 3],  16, -722521979)
            b = md5HH(b, c, d, a, x[i + 6],  23,  76029189)
            a = md5HH(a, b, c, d, x[i + 9],   4, -640364487)
            d = md5HH(d, a, b, c, x[i + 12], 11, -421815835)
            c = md5HH(c, d, a, b, x[i + 15], 16,  530742520)
            b = md5HH(b, c, d, a, x[i + 2],  23, -995338651)
            
            a = md5II(a, b, c, d, x[i + 0],   6, -198630844)
            d = md5II(d, a, b, c, x[i + 7],  10,  1126891415)
            c = md5II(c, d, a, b, x[i + 14], 15, -1416354905)
            b = md5II(b, c, d, a, x[i + 5],  21, -57434055)
            a = md5II(a, b, c, d, x[i + 12],  6,  1700485571)
            d = md5II(d, a, b, c, x[i + 3],  10, -1894986606)
            c = md5II(c, d, a, b, x[i + 10], 15, -1051523)
            b = md5II(b, c, d, a, x[i + 1],  21, -2054922799)
            a = md5II(a, b, c, d, x[i + 8],   6,  1873313359)
            d = md5II(d, a, b, c, x[i + 15], 10, -30611744)
            c = md5II(c, d, a, b, x[i + 6],  15, -1560198380)
            b = md5II(b, c, d, a, x[i + 13], 21,  1309151649)
            a = md5II(a, b, c, d, x[i + 4],   6, -145523070)
            d = md5II(d, a, b, c, x[i + 11], 10, -1120210379)
            c = md5II(c, d, a, b, x[i + 2],  15,  718787259)
            b = md5II(b, c, d, a, x[i + 9],  21, -343485551)
            
            a = safeAdd(a, oldA)
            b = safeAdd(b, oldB)
            c = safeAdd(c, oldC)
            d = safeAdd(d, oldD)
        }
        
        return [a, b, c, d]
    }
    
    //MARK: - Private API - Helper funcs
    
    /// Performs a logical right shift (zero-fill) on a signed 32-bit integer.
    /// - Parameters:
    ///   - num: Number to shift.
    ///   - count: Number of bits to shift.
    /// - Returns: Result of logical right shift.
    private static func zeroFillRightShift(_ num: Int32, _ count: Int32) -> Int32 {
        let value = UInt32(bitPattern: num) >> UInt32(bitPattern: count)
        return Int32(bitPattern: value)
    }
    
    /// Performs a wrapping addition of two 32-bit integers (the MD5 modular add).
    /// - Parameters:
    ///   - x: First 32-bit integer.
    ///   - y: Second 32-bit integer.
    /// - Returns: The wrapping sum of x and y.
    private static func safeAdd(_ x: Int32, _ y: Int32) -> Int32 {
        return x &+ y
    }
    
    /// Performs a bitwise rotate-left on a 32-bit integer.
    /// - Parameters:
    ///   - num: The integer to rotate.
    ///   - cnt: The number of bits to rotate left.
    /// - Returns: The result of the left rotation.
    private static func bitRotateLeft(_ num: Int32, _ cnt: Int32) -> Int32 {
        return (num << cnt) | zeroFillRightShift(num, 32 - cnt)
    }
}
