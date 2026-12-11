import AgentCore
import AppKit
import Foundation
import os
import RemoteKit

private let log = Logger(subsystem: "com.joseojalvo.macremote.agent", category: "agent")

/// Pairing intents from the pairing window, and carrying out what the pairing state machine decides.
extension AgentStore {
    func startPairing() {
        apply(machine.start())
    }

    func cancelPairing() {
        apply(machine.cancel())
    }

    /// Called by the pairing window (or, in tests, by the pairing-decision file).
    func answerPairing(allow: Bool) {
        apply(machine.answer(allow: allow))
    }

    func apply(_ effects: [PairingEffect]) {
        for effect in effects {
            switch effect {
            case .reply(let message, let phoneID):
                links.reply(message, to: phoneID)
                if case .pairAccepted = message, case .paired(let name) = machine.state { log.info("Emparejado \(name, privacy: .public)") }
            case .syncRoom(let room):
                links.configureRoom(room)
            case .saveTrust(let devices):
                trustStore.save(devices)
            case .invitationReady(let link):
                publishForDevelopment(link)
            case .askForConfirmation(let request):
                askForConfirmation(request)
            case .confirmationEnded:
                confirmationTimer?.cancel()
                testDecisionWatcher?.cancel()
                if TestMode.isActive { try? FileManager.default.removeItem(at: AgentPaths.pairingRequest) }
            case .closeSession(let phoneID):
                links.closeSession(with: phoneID)
            }
        }
    }

    private func publishForDevelopment(_ link: URL) {
        #if DEBUG
            // Development only: lets the simulator pair without a camera or clipboard.
            FileHandle.standardError.write(Data("PAIRING_LINK \(link.absoluteString)\n".utf8))
            if TestMode.isActive { try? Data(link.absoluteString.utf8).write(to: AgentPaths.pairingLink, options: .atomic) }
        #endif
    }

    private func askForConfirmation(_ request: PairingRequest) {
        confirmationTimer?.cancel()
        confirmationTimer = Task { [weak self] in
            try? await Task.sleep(for: Self.confirmationTimeout)
            guard !Task.isCancelled, let self else { return }
            apply(machine.confirmationTimedOut(request))
        }
        if TestMode.isActive {
            watchTestDecision(for: request)
        } else {
            NSApp.activate()
            NSApp.requestUserAttention(.criticalRequest)
        }
    }

    /// Test mode: publishes the request in pairing-request.json and waits for the decision
    /// ("allow" or "deny") in the pairing-decision file.
    private func watchTestDecision(for request: PairingRequest) {
        let summary: [String: String] = ["phone": request.phoneID, "name": request.name, "code": request.code]
        try? JSONSerialization.data(withJSONObject: summary).write(to: AgentPaths.pairingRequest, options: .atomic)
        testDecisionWatcher?.cancel()
        testDecisionWatcher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let text = try? String(contentsOf: AgentPaths.pairingDecision, encoding: .utf8) else { continue }
                try? FileManager.default.removeItem(at: AgentPaths.pairingDecision)
                self?.answerPairing(allow: text.trimmingCharacters(in: .whitespacesAndNewlines) == "allow")
                return
            }
        }
    }
}
