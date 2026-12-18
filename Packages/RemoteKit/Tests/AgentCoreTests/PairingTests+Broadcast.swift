@testable import AgentCore
import Foundation
import RemoteKit
import Testing

extension PairingTests {
    @Test func aPairedIPhoneRegistersItsScreenBroadcast() {
        let trusted = TrustedDevice(publicKey: phoneKey, name: "iPhone", pairedAt: time.now)
        var pairing = makePairing(trusted: [trusted])
        let caster = DeviceIdentity().publicKey
        let casterID = DeviceIdentity.deviceID(for: caster)

        let effects = pairing.registerCaster(caster, for: phoneID)
        #expect(pairing.trusted[0].casterKey == caster)
        #expect(effects == [.saveTrust(pairing.trusted), .syncRoom(RoomAccess(allowed: [phoneID, casterID]))])
        #expect(pairing.casterOwner(casterID) == phoneID)
        // The same key again changes nothing.
        #expect(pairing.registerCaster(caster, for: phoneID) == [])

        // A new key replaces the old one, whose session is closed.
        let newer = DeviceIdentity().publicKey
        let replaced = pairing.registerCaster(newer, for: phoneID)
        #expect(replaced?.last == .closeSession(casterID))
        #expect(pairing.casterOwner(casterID) == nil)
    }

    @Test func registeringABroadcastIsRefusedForStrangersAndDeviceKeys() {
        let other = DeviceIdentity().publicKey
        let trusted = [
            TrustedDevice(publicKey: phoneKey, name: "iPhone", pairedAt: time.now),
            TrustedDevice(publicKey: other, name: "Otro", pairedAt: time.now)
        ]
        var pairing = makePairing(trusted: trusted)
        let caster = DeviceIdentity().publicKey
        #expect(pairing.registerCaster(caster, for: "desconocido") == nil)
        #expect(pairing.registerCaster(Data([1, 2, 3]), for: phoneID) == nil)
        #expect(pairing.registerCaster(mac.publicKey, for: phoneID) == nil)
        // Another paired iPhone's key can't become a broadcast.
        #expect(pairing.registerCaster(other, for: phoneID) == nil)
        // Nor can one iPhone take over another's broadcast.
        _ = pairing.registerCaster(caster, for: DeviceIdentity.deviceID(for: other))
        #expect(pairing.registerCaster(caster, for: phoneID) == nil)
    }

    @Test func aBroadcastCanOnlySendItsScreen() {
        let caster = DeviceIdentity().publicKey
        let casterID = DeviceIdentity.deviceID(for: caster)
        let trusted = TrustedDevice(publicKey: phoneKey, name: "iPhone", pairedAt: time.now, casterKey: caster)
        var pairing = makePairing(trusted: [trusted])
        #expect(pairing.route(.offer(sdp: "v=0"), from: casterID) == .newCast(owner: phoneID))
        #expect(pairing.route(.ice(candidate: "c", sdpMid: nil, sdpMLineIndex: 0), from: casterID) == .cast)
        #expect(pairing.route(.bye, from: casterID) == .cast)
        #expect(pairing.route(.unpair, from: casterID) == .ignore(reply: nil))
        #expect(pairing.route(.pairRequest(token: token, phoneName: "x"), from: casterID) == .ignore(reply: nil))

        // Forgetting the iPhone takes its broadcast with it.
        let effects = pairing.revoke(phoneID)
        #expect(effects.contains(.closeSession(casterID)))
        #expect(pairing.roomAccess.allowed.isEmpty)
        #expect(pairing.route(.offer(sdp: "v=0"), from: casterID) != .newCast(owner: phoneID))
    }

    @Test func oldTrustFilesStillLoad() throws {
        let json = #"[{"publicKey":"\#(phoneKey.base64EncodedString())","name":"iPhone","pairedAt":0}]"#
        let devices = try JSONDecoder().decode([TrustedDevice].self, from: Data(json.utf8))
        #expect(devices.first?.casterKey == nil)
        #expect(devices.first?.casterID == nil)
    }
}
