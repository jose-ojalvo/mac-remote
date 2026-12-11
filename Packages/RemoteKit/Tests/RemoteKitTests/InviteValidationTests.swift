import Foundation
@testable import RemoteKit
import Testing

// Every validation branch of pairing invites and the 6-digit confirmation code.

@Suite struct InviteValidationTests {
    let mac = DeviceIdentity()

    private func link(_ json: [String: Any]) throws -> URL {
        let data = try JSONSerialization.data(withJSONObject: json)
        return try #require(URL(string: "macremote://pair?d=\(data.base64URLEncodedString())"))
    }

    private func validJSON() -> [String: Any] {
        [
            "v": 1, "s": "https://signal.example.com", "k": mac.publicKey.base64EncodedString(),
            "n": "Mac", "t": RandomBytes.make(16).base64EncodedString(), "e": 2_000_000_000
        ]
    }

    @Test func acceptsAWellFormedInvite() throws {
        let invite = try PairingInvite(link: link(validJSON()))
        #expect(invite.macID == mac.deviceID)
        #expect(invite.server.absoluteString == "https://signal.example.com")
    }

    @Test(arguments: [
        ("v", 2 as Any),                                               // unknown version
        ("k", Data(repeating: 1, count: 31).base64EncodedString()),    // short key
        ("t", RandomBytes.make(8).base64EncodedString()),              // short token
        ("s", "file:///etc/passwd"),                                   // non-web server
        ("e", "mañana")                                               // unreadable date
    ])
    func rejectsInvalidFields(field: String, value: Any) throws {
        var json = validJSON()
        json[field] = value
        let url = try link(json)
        #expect(throws: RemoteError.invalidInvite) { try PairingInvite(link: url) }
    }

    @Test func rejectsMissingFields() throws {
        for field in ["v", "s", "k", "n", "t", "e"] {
            var json = validJSON()
            json[field] = nil
            let url = try link(json)
            #expect(throws: RemoteError.invalidInvite) { try PairingInvite(link: url) }
        }
    }

    @Test func rejectsWrongSchemeHostOrPayload() {
        let payload = (try? JSONSerialization.data(withJSONObject: validJSON()).base64URLEncodedString()) ?? ""
        for text in [
            "otro://pair?d=\(payload)", "macremote://otra?d=\(payload)", "macremote://pair",
            "macremote://pair?x=\(payload)", "macremote://pair?d=bm8gZXMganNvbg", "", "   "
        ] {
            #expect(throws: RemoteError.invalidInvite) { try PairingInvite(linkString: text) }
        }
    }

    @Test func toleratesSurroundingWhitespaceWhenPasted() throws {
        let invite = PairingInvite(
            server: URL(string: "https://x.example")!, macKey: mac.publicKey, macName: "Mac",
            token: RandomBytes.make(16), expires: .now.addingTimeInterval(60)
        )
        let text = "  \n\(try invite.link().absoluteString)\n "
        #expect(try PairingInvite(linkString: text).macKey == mac.publicKey)
    }

    @Test func expiryBoundary() {
        let expires = Date(timeIntervalSince1970: 1_000)
        let invite = PairingInvite(server: URL(string: "https://x")!, macKey: mac.publicKey, macName: "Mac",
                                   token: RandomBytes.make(16), expires: expires)
        #expect(!invite.isExpired(now: expires.addingTimeInterval(-1)))
        #expect(invite.isExpired(now: expires))
    }

    @Test func keepsUnicodeNames() throws {
        let invite = PairingInvite(server: URL(string: "https://x")!, macKey: mac.publicKey, macName: "MacBook de José 🍎",
                                   token: RandomBytes.make(16), expires: .now.addingTimeInterval(60))
        #expect(try PairingInvite(link: invite.link()).macName == "MacBook de José 🍎")
    }
}

@Suite struct PairingCodeTests {
    let mac = DeviceIdentity()
    let phone = DeviceIdentity()
    let token = RandomBytes.make(16)

    @Test func isSixDigitsAndTheSameOnBothSides() {
        let onMac = PairingCode.make(macKey: mac.publicKey, phoneKey: phone.publicKey, token: token)
        let onPhone = PairingCode.make(macKey: mac.publicKey, phoneKey: phone.publicKey, token: token)
        #expect(onMac == onPhone)
        #expect(onMac.range(of: #"^\d{3} \d{3}$"#, options: .regularExpression) != nil, "\(onMac)")
    }

    @Test func anotherPhoneWithTheSameLinkGetsAnotherCode() {
        let mine = PairingCode.make(macKey: mac.publicKey, phoneKey: phone.publicKey, token: token)
        // With 100 intruders, at most one chance collision (one in a million each).
        let intruders = (0..<100).map { _ in
            PairingCode.make(macKey: mac.publicKey, phoneKey: DeviceIdentity().publicKey, token: token)
        }
        #expect(intruders.filter { $0 == mine }.count <= 1)
        #expect(Set(intruders).count > 95)
        #expect(PairingCode.make(macKey: mac.publicKey, phoneKey: phone.publicKey, token: RandomBytes.make(16)) != mine)
    }

    @Test func roomPassDependsOnTheTokenButDoesNotRevealIt() {
        let invite = PairingInvite(server: URL(string: "https://x.dev")!, macKey: mac.publicKey, macName: "Mac", token: token, expires: .now)
        var other = invite
        other.token = RandomBytes.make(16)
        #expect(invite.roomPass.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil)
        #expect(invite.roomPass != other.roomPass)
        #expect(!invite.roomPass.contains(token.map { String(format: "%02x", $0) }.joined()))
        let renamed = PairingInvite(server: invite.server, macKey: mac.publicKey, macName: "Otro", token: token, expires: .distantFuture)
        #expect(invite.roomPass == renamed.roomPass)
    }
}
