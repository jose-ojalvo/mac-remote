import Foundation
@testable import PhoneCore
import RemoteKit
import Testing

@MainActor
@Suite("Pairing")
struct OnboardingTests {
    let pairer = FakePairer()
    let storage = FakePairingStore()
    let invite = PairingInvite(
        server: URL(string: "https://example.com")!, macKey: Data(repeating: 7, count: 32), macName: "MacBook de Ana",
        token: Data(repeating: 1, count: 16), expires: .now.addingTimeInterval(600)
    )
    let other = PairedMac(
        publicKey: Data(repeating: 9, count: 32), name: "iMac", server: URL(string: "https://example.com")!, pairedAt: .now
    )

    func makeStore(macs: [PairedMac] = [], onPaired: @escaping @MainActor () -> Void = {}) -> Store<OnboardingState, OnboardingIntent> {
        Store(OnboardingState(macs: macs), reduce: OnboardingFeature(pairer: pairer, storage: storage, onPaired: onPaired).reduce)
    }

    func link() throws -> String { try invite.link().absoluteString }

    @Test func pairingByPastedLink() async throws {
        var paired = 0
        let store = makeStore(macs: [other]) { paired += 1 }
        store.send(.showPaste(true))
        #expect(store.state.showingPaste)
        store.send(.editPastedLink(try link()))
        pairer.holdsAnswer = true
        let pairing = store.send(.submitPastedLink)
        #expect(store.state.pastedLink.isEmpty)
        #expect(store.state.isPairing)
        #expect(await eventually { store.state.code == "123456" })
        pairer.answer()
        await pairing.value
        #expect(!store.state.isPairing)
        #expect(store.state.code == nil)
        #expect(store.state.macs == [.sample, other])
        #expect(store.state.currentMac == .sample)
        #expect(storage.macs == [.sample, other])
        #expect(paired == 1)
        #expect(pairer.invites.map(\.token) == [invite.token])
    }

    @Test func pairingAgainMovesTheMacFirst() async throws {
        let store = makeStore(macs: [other, .sample])
        await store.perform(.pairLink(try link()))
        #expect(store.state.macs == [.sample, other])
    }

    @Test func aRejectionIsShown() async throws {
        pairer.result = .failure(FakeError("El Mac rechazó el emparejamiento: no"))
        let store = makeStore()
        await store.perform(.scanned(try link()))
        #expect(store.state.visibleError == "El Mac rechazó el emparejamiento: no")
        #expect(!store.state.isPairing)
        #expect(store.state.macs.isEmpty)
        #expect(storage.saves == 0)
    }

    @Test func anInvalidLinkIsAnError() async {
        let store = makeStore()
        store.send(.showScanner(true))
        #expect(store.state.showingScanner)
        await store.perform(.scanned("macremote://pair?d=nada"))
        #expect(!store.state.showingScanner)
        #expect(store.state.error == RemoteError.invalidInvite.localizedDescription)
        #expect(pairer.invites.isEmpty)
        store.send(.editPastedLink("x"))
        store.send(.cancelPaste)
        #expect(store.state.pastedLink.isEmpty)
    }

    @Test func anExternalLinkAsksFirst() async throws {
        let store = makeStore()
        store.send(.receivedLink(try invite.link()))
        #expect(store.state.pendingInvite?.token == invite.token)
        store.send(.cancelInvite)
        #expect(store.state.pendingInvite == nil)
        #expect(pairer.invites.isEmpty)

        store.send(.receivedLink(try invite.link()))
        await store.perform(.confirmInvite(invite))
        #expect(store.state.pendingInvite == nil)
        #expect(store.state.macs == [.sample])

        store.send(.receivedLink(URL(string: "https://example.com")!))
        #expect(store.state.error != nil)
    }

    @Test func withoutAnIdentityNothingIsPaired() async throws {
        let store = Store(
            OnboardingState(macs: [], identityError: "Sin llavero"),
            reduce: OnboardingFeature(pairer: nil, storage: storage, onPaired: {}).reduce
        )
        await store.perform(.pairLink(try link()))
        #expect(!store.state.isPairing)
        #expect(store.state.visibleError == "Sin llavero")
    }

    @Test func forgettingAndResetting() {
        let store = makeStore(macs: [.sample, other])
        store.send(.forget(.sample))
        #expect(store.state.macs == [other])
        #expect(storage.macs == [other])
        store.send(.reset)
        #expect(store.state.macs.isEmpty)
        #expect(storage.macs.isEmpty)
    }
}
