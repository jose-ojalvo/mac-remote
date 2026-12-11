import CryptoKit
import Foundation
@testable import RemoteKit
import Testing

// Edge cases of identities, base64url and the signed signaling query (RemoteKitTests.swift has the basics).

@Suite struct IdentityEdgeTests {
    @Test func signaturesVerifyOnlyWithTheRightKeyAndData() throws {
        let identity = DeviceIdentity()
        let data = Data("hola".utf8)
        let signature = try identity.sign(data)
        #expect(DeviceIdentity.isValidSignature(signature, of: data, publicKey: identity.publicKey))
        #expect(!DeviceIdentity.isValidSignature(signature, of: Data("hola!".utf8), publicKey: identity.publicKey))
        #expect(!DeviceIdentity.isValidSignature(signature, of: data, publicKey: DeviceIdentity().publicKey))
        #expect(!DeviceIdentity.isValidSignature(signature, of: data, publicKey: Data([1, 2, 3])))
    }

    @Test func rejectsMalformedPrivateKeys() {
        #expect(throws: (any Error).self) { try DeviceIdentity(rawRepresentation: Data([1, 2, 3])) }
    }

    @Test func deviceIDMatchesSHA256Prefix() {
        let key = Data(repeating: 7, count: 32)
        let expected = SHA256.hash(data: key).prefix(16).map { String(format: "%02x", $0) }.joined()
        #expect(DeviceIdentity.deviceID(for: key) == expected)
        #expect(expected.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil)
    }

    @Test func randomBytesHaveTheRequestedLengthAndVary() {
        #expect(RandomBytes.make(0).isEmpty)
        #expect(RandomBytes.make(16).count == 16)
        let first = RandomBytes.make(16)
        let second = RandomBytes.make(16)
        #expect(first != second)
    }
}

@Suite struct Base64URLTests {
    @Test func roundTripsEveryLength() {
        for length in 0...40 {
            let data = RandomBytes.make(length)
            let text = data.base64URLEncodedString()
            #expect(!text.contains("+") && !text.contains("/") && !text.contains("="))
            #expect(Data(base64URLEncoded: text) == data)
        }
    }

    @Test func rejectsGarbage() {
        #expect(Data(base64URLEncoded: "@@@") == nil)
    }
}

@Suite struct SignalingAuthTests {
    @Test func signsTheExactStringTheServerChecks() throws {
        let identity = DeviceIdentity()
        let now = Date(timeIntervalSince1970: 1_800_000_000.123)
        let room = "a".padding(toLength: 32, withPad: "a", startingAt: 0)
        let items = try SignalingAuth.queryItems(room: room, role: "phone", identity: identity, now: now)
        let value = { (name: String) in items.first { $0.name == name }?.value ?? "" }

        #expect(value("id") == identity.deviceID)
        #expect(value("ts") == "1800000000123")
        #expect(Data(base64URLEncoded: value("key")) == identity.publicKey)
        let signed = Data("macremote-ws1|\(value("room"))|\(identity.deviceID)|phone|1800000000123".utf8)
        let signature = try #require(Data(base64URLEncoded: value("sig")))
        #expect(signature.count == 64)
        #expect(DeviceIdentity.isValidSignature(signature, of: signed, publicKey: identity.publicKey))
    }
}
