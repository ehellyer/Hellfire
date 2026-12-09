//
//  MD5HashTests.swift
//  Hellfire
//
//  Created by Ed Hellyer on 6/16/25.
//

import Foundation
import Testing
@testable import Hellfire

@Suite("MD5Hash")
struct MD5HashTests {

    @Test("RFC 1321 test vectors", arguments: [
        ("", "D41D8CD98F00B204E9800998ECF8427E"),
        ("a", "0CC175B9C0F1B6A831C399E269772661"),
        ("abc", "900150983CD24FB0D6963F7D28E17F72"),
        ("message digest", "F96B697D7CB7938D525A2F31AAF161D0"),
        ("abcdefghijklmnopqrstuvwxyz", "C3FCD3D76192E4007DFB496CCA67E13B"),
        ("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789", "D174AB98D277D9F5A5611C2C9F419D9F"),
        ("12345678901234567890123456789012345678901234567890123456789012345678901234567890", "57EDF4A22BE3C955AC49DA2E2107B67A"),
    ])
    func knownValues(input: String, expected: String) {
        #expect(MD5Hash.md5(input).uppercased() == expected)
        #expect(MD5Hash.md5(Data(input.utf8)).uppercased() == expected, "The Data overload must match the String overload")
    }

    @Test("Different inputs produce different hashes; equal inputs are stable")
    func distinctAndStable() {
        #expect(MD5Hash.md5("input one") != MD5Hash.md5("input two"))
        #expect(MD5Hash.md5("consistency test") == MD5Hash.md5("consistency test"))
    }

    @Test("Arbitrary binary data hashes")
    func binary() {
        #expect(MD5Hash.md5(Data([0x00, 0xFF, 0x80])).count == 32)
        #expect(MD5Hash.md5(Data([0x00])) != MD5Hash.md5(Data([0x01])))
    }
}
