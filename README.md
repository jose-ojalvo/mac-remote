# Mac Remote

[![CI](https://github.com/jose-ojalvo/mac-remote/actions/workflows/ci.yml/badge.svg)](https://github.com/jose-ojalvo/mac-remote/actions/workflows/ci.yml)
[![CodeQL](https://github.com/jose-ojalvo/mac-remote/actions/workflows/codeql.yml/badge.svg)](https://github.com/jose-ojalvo/mac-remote/actions/workflows/codeql.yml)
[![codecov](https://codecov.io/gh/jose-ojalvo/mac-remote/branch/main/graph/badge.svg)](https://codecov.io/gh/jose-ojalvo/mac-remote)
[![Quality Gate Status](https://sonarcloud.io/api/project_badges/measure?project=jose-ojalvo_mac-remote&metric=alert_status)](https://sonarcloud.io/summary/new_code?id=jose-ojalvo_mac-remote)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

Manage your MacBook from your iPhone. Mac Remote is a macOS menu-bar agent, an iPhone app and a tiny
signaling server you deploy yourself on Cloudflare's free plan. The two devices pair with a QR code,
then talk peer to peer over an end-to-end encrypted WebRTC connection. There are no accounts and no
subscriptions, and the server never sees your screen, audio or commands.

## Features

| Area | What you get |
|---|---|
| **Screen** | View the Mac's screen and control it with gestures and a keyboard with ⌘ ⌥ ⌃ ⇧, esc, ⇥ and arrow keys. Works with multiple displays and follows you to an external monitor when the lid closes. |
| **Screen controls** | A floating Liquid Glass bar (iOS 26+; plain translucent bar on earlier iOS) with display picker, zoom reset, **hear the Mac**, **microphone**, paste, clipboard history and keyboard. |
| **Picture in Picture** | Leave the app while viewing the screen and it keeps floating. Tap back and the full view returns. |
| **iPhone screen on the Mac** | The other way round: broadcast the iPhone's screen to a window on the Mac (ReplayKit), for demos or to share it in a call. Works where iPhone Mirroring isn't available, such as the EU. View only: iOS doesn't let anything control the iPhone from outside. |
| **Clipboard** | Text you copy on the Mac lands on the iPhone; the paste button sends the iPhone's clipboard to the Mac. A **clipboard history** (like Windows' ⊞V) keeps the last 25 texts plus pinned ones, to paste any of them again. Text only, up to 64 KB; password-manager items never leave the Mac. |
| **Status cards** | Battery, CPU, memory and disk, each with a detail view (health, temperatures, memory pressure, per-volume trash…). |
| **Quick actions** | Your own shell commands, defined on the Mac, run from the iPhone. Output is shown as a message, data card or table. |
| **Power** | Lock, turn the display off, keep awake, restart (with a FileVault warning) and an experimental closed-lid mode. |
| **Audio for calls** | Hear the Mac on the iPhone or AirPods, and use the iPhone's microphone as the Mac's microphone («Mac Remote (iPhone)»). Keeps working with the iPhone locked. |
| **Languages** | Spanish, English, French, German, Italian, Catalan and Portuguese, switchable in both apps. |
| **Face ID lock** | The iPhone app asks for Face ID / Touch ID / passcode every time it comes back to the foreground. |

Full walkthrough: [User guide](docs/USER-GUIDE.md).

## Security model in brief

- Each device has an Ed25519 key that never leaves it. A device's id is a hash of its public key.
- Pairing uses a single-use QR token that expires after 5 minutes. **The person at the Mac must approve**
  and both screens show the same 6-digit code, derived from both keys and the token.
- Every WebRTC offer and answer is signed, so the signaling server can't inject itself into the call.
  Data, video and audio travel over DTLS, directly between the devices when the network allows.
- The server only admits iPhones the Mac has paired. Removing an iPhone on the Mac kicks it out at once.
- The iPhone can only send requests from a closed list. Quick actions are defined on the Mac; the
  iPhone only picks one by id.

Details: [User guide → How security works](docs/USER-GUIDE.md#how-security-works).

## How it works

```mermaid
flowchart LR
    subgraph iPhone
        A[Mac Remote app<br/>SwiftUI · MVI]
    end
    subgraph Cloudflare["Your Cloudflare account"]
        W[Signaling Worker<br/>one Durable Object per Mac]
    end
    subgraph Mac
        M[Menu-bar agent<br/>SwiftUI · hexagonal]
        D[Virtual mic driver]
    end
    M -.->|"1 · QR code: Mac key, one-time token, server URL"| A
    A <-->|"signed WebSocket<br/>offer, answer, ICE"| W
    M <-->|"signed WebSocket<br/>room, allowed iPhones"| W
    A <==>|"2 · WebRTC peer to peer, DTLS<br/>control, screen video, audio"| M
    M --> D
```

1. The Mac shows a QR code. The iPhone scans it, and the person at the Mac confirms the 6-digit code.
2. From then on both devices meet in the Mac's room on the Worker, exchange signed WebRTC offers,
   and switch to a direct encrypted connection. NAT traversal uses public STUN servers; there is no
   TURN relay yet.

## Requirements

| | Version |
|---|---|
| Mac running the agent | macOS 15.0 or later |
| iPhone | iOS 17.0 or later (Liquid Glass controls need iOS 26) |
| Build machine | Xcode 27 (the version CI uses), [XcodeGen](https://github.com/yonaskolb/XcodeGen), Node.js (CI uses Node 26) |
| Signing | An Apple ID added to Xcode. A free account works; the iPhone app then expires after 7 days. |
| Server | A Cloudflare account. The free Workers plan is enough for personal use. |

## Quick start

```bash
git clone https://github.com/jose-ojalvo/mac-remote.git && cd mac-remote
brew install xcodegen
scripts/fetch-webrtc.sh                 # downloads WebRTC.xcframework and checks its SHA-256
cd signaling && npm ci --ignore-scripts && npx wrangler login && cd ..
echo "DEVELOPMENT_TEAM = YOUR_TEAM_ID" >> Config/Local.xcconfig
scripts/deploy.sh                       # Worker → Mac agent in /Applications → app on the iPhone
```

Before `deploy.sh`, add your Apple ID in **Xcode → Settings → Accounts**, connect the iPhone by
cable, unlock it, trust the Mac and turn on **Developer Mode**. Then:

1. On the Mac: menu-bar icon → **Emparejar iPhone…** (Pair iPhone…).
2. On the iPhone: open Mac Remote, scan the QR code, check that both 6-digit codes match, and click
   **Permitir** (Allow) on the Mac.
3. On the Mac: **Ajustes… → Permisos** (Settings… → Permissions) → grant Screen Recording and
   Accessibility.

Step-by-step setup, local development without Cloudflare, and troubleshooting:
[Runbook](docs/RUNBOOK.md).

## Documentation

| Document | For |
|---|---|
| [User guide](docs/USER-GUIDE.md) | Every feature, in detail |
| [Runbook](docs/RUNBOOK.md) | Setting up, deploying, monitoring and fixing a running installation |
| [Playbook](docs/PLAYBOOK.md) | Step-by-step procedures for contributors (people and AI agents) |
| [Architecture](docs/architecture/ARCHITECTURE.md) | Layers, modules and rules every change follows |
| [Quality](docs/architecture/QUALITY.md) | Quality gates, baseline and current figures |
| [Real-device testing](TESTING.md) | The manual checklist automated tests can't cover |
| [AGENTS.md](AGENTS.md) | Short rules for AI coding agents |

## Components

| Folder | What it is |
|---|---|
| `MacAgent/` | Mac menu-bar app (SwiftUI): macOS adapters, UI and composition root. |
| `iOSApp/` | iPhone app (SwiftUI): views, adapters and composition root. |
| `Packages/RemoteKit/` | Shared Swift package: `RemoteKit` (identity, invitations, signed messages, control protocol), `RemoteKitRTC` (WebRTC and signaling client), `AgentCore` (Mac core), `PhoneCore` (iPhone MVI core). |
| `signaling/` | Signaling server: Cloudflare Worker + Durable Objects, TypeScript. |
| `MicDriver/` | The «Mac Remote (iPhone)» virtual microphone (AudioServerPlugIn, C). |
| `Localization/` | `translations.json`, the single source for every translated text. |
| `scripts/` | Deploy, tests, coverage, dead code, code graph, translations. |

## Quality

Every pull request runs SwiftLint `--strict`, SwiftFormat, the layer check, the signaling server
tests, the package's unit tests with an 80 % per-module coverage gate, both app builds and a
translation check ([CI](.github/workflows/ci.yml)). CodeQL analyses the server and workflows;
SonarCloud analyses the Swift code. End-to-end and UI suites run locally with
`scripts/test-all.sh`. Figures: [QUALITY.md](docs/architecture/QUALITY.md).

## Contributing

Issues and pull requests are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) first; the
[Playbook](docs/PLAYBOOK.md) has the step-by-step procedure for each kind of change. Changes to
pairing or the protocol need tests that cover them.

## Security

Please don't open public issues for vulnerabilities. Report them privately as described in
[SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE). Use it, change it and share it freely.

## Roadmap

- iPhone camera as the Mac's camera, remotely (needs a paid Apple developer account for a system extension).
- Files, Mac notifications, and a self-hosted TURN relay for networks that block direct connections
  (cellular with CGNAT, corporate networks).
- Mac private key in the Keychain once the agent is signed with Developer ID (today it's a 0600 file).
