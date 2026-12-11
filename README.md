# Mac Remote

Remote access to your Mac from your iPhone, free and open source. No accounts, no subscriptions: your Mac and your iPhone pair directly with each other and talk end-to-end encrypted.

- **Your Mac's screen** on your iPhone, with mouse, keyboard, gestures and multiple displays.
- **Status dashboard**: battery, CPU, memory and disk, each with its own detail view (battery health, temperature, memory pressure, volumes and trash…).
- **Audio and microphone**: hear your Mac on your iPhone or AirPods, and use the iPhone's microphone as the Mac's microphone to take calls.
- **Shared clipboard**, your own quick actions, lock, turn the display off, keep the Mac awake, closed-lid mode and restart.

[MIT](LICENSE) licensed: use it, change it and share it freely.

## Components

| Folder | What it is |
|---|---|
| `MacAgent/` | Mac menu bar app (SwiftUI). Pairs iPhones, carries out commands and reads system status. |
| `iOSApp/` | iPhone app (SwiftUI). Scans the QR code, is protected by Face ID and shows the dashboard. |
| `Packages/RemoteKit/` | Shared code. `RemoteKit`: identity, invitations, signed messages and the control protocol (with tests). `RemoteKitRTC`: signaling server client and WebRTC connection. |
| `signaling/` | Signaling server on Cloudflare Workers + Durable Objects. All it does is put the two devices in touch. |

## How security works

1. Each device has an Ed25519 key pair that never leaves it. Its id is the hash of its public key.
2. The Mac shows a QR code containing its public key and a single-use token that expires after 5 minutes.
3. The iPhone sends back the signed token. If the token is valid, the Mac **asks for confirmation from whoever is sitting at it** and displays a 6-digit code that the iPhone shows too (derived from both keys and the token). If someone has copied the link, their code won't match: the request is rejected and the link stops working. Once accepted, the Mac stores the iPhone as trusted and sends a signed reply; the iPhone only accepts the reply if it is signed by the Mac from the QR code.
4. On every connection, the WebRTC offer and answer (which carry the DTLS fingerprint) are signed. The signaling server can't read anything or impersonate anyone.
5. When connecting to the signaling server, each device signs the room, its id, its role and the time. The server verifies the signature, so nobody can pose as your Mac or your iPhone even if they know its id.
6. The Mac tells the server which iPhones it has paired, and only those can join its room. A new iPhone can only join while a pairing is open, by presenting a room password derived from the current QR code (the server never sees the token). Knowing your Mac's id isn't enough to fill up its room and lock you out, and when you remove an iPhone the server kicks it out immediately.
7. Devices sign and verify using the server's time (`/time`), so a wrong clock doesn't stop them from connecting. Trusting that time gives the server no more power than it already has: at worst, it can stop relaying messages.
8. The data channel is end-to-end encrypted (DTLS) and goes directly between the devices whenever the network allows it.
9. The iPhone can only request operations from a fixed list; quick actions are defined on the Mac, and the iPhone only picks which one to run by its id.
10. A pairing link opened from outside the app (a web page, a message) asks for confirmation before pairing.
11. «Olvidar este Mac» (Forget This Mac) on the iPhone also revokes its access on the Mac, if the Mac is connected at the time.

## Getting started

Requirements: Xcode 27, XcodeGen (`brew install xcodegen`) and Node.

```bash
scripts/fetch-webrtc.sh
```

```bash
xcodegen generate
```

```bash
cd signaling && npm ci --ignore-scripts && npm run dev
```

Open `MacRemote.xcodeproj` and run `MacRemoteAgent` (Mac) and `MacRemote` (iPhone). Your signing team goes in `Config/Local.xcconfig` (not tracked by git):

```
DEVELOPMENT_TEAM = YOUR_TEAM_ID
```

By default the agent uses `http://localhost:8787`, which only works with the simulator on the same Mac. To use it away from home you need to deploy the server.

## Deploying and testing on your devices

You need a Cloudflare account. The free Workers plan is more than enough for personal use: 100,000 requests a day, and SQLite-backed Durable Objects (the kind this uses) are included. A Mac connected all day uses a few hundred requests; keep-alive pings are answered by Cloudflare without waking the server.

Two things only you can do, once:

1. Log in to Cloudflare:

```bash
cd signaling && npx wrangler login
```

2. Add your Apple ID in **Xcode → Settings → Accounts** (a free account works) and connect your iPhone with a cable, unlocked and with "Trust This Computer" accepted. The iPhone needs **Developer Mode** turned on (Settings → Privacy & Security).

After that, a script does everything else:

```bash
scripts/deploy.sh
```

- Deploys the server and runs the same tests as locally, this time against Cloudflare. The first time, wrangler asks you to pick a `workers.dev` subdomain.
- Builds the agent pointing at that server, installs it in `/Applications/Mac Remote.app` and launches it.
- Builds the iPhone app and installs it. The first time, on the iPhone: Settings → General → VPN & Device Management → your Apple ID → Trust.

Each step can be run on its own: `scripts/deploy.sh server`, `mac` or `iphone`. With a free Apple account the iPhone app expires after 7 days: just run `scripts/deploy.sh iphone` again.

## Viewing and controlling the screen

On the iPhone, tap **Ver pantalla** (View Screen). The Mac streams its main display as video over the same encrypted connection (up to 1920 px on the long side, 30 fps, 6 Mbps at most; if the network can't keep up, it drops frame rate before sharpness).

| Gesture | On the Mac |
|---|---|
| Tap | Click |
| Double tap | Double click |
| Touch and hold | Right click |
| One-finger drag | Drag (select, move windows) |
| Two fingers | Scroll |
| Pinch | Zoom on the iPhone (to read or aim better) |

The keyboard button opens the iPhone keyboard plus a bar with esc, ⇥, arrow keys and the ⌘ ⌥ ⌃ ⇧ modifiers (they apply to the next key: ⌘ then "c" is ⌘C). Text is sent as is, accents and emoji included, whatever the Mac's keyboard layout.

You need to grant two permissions while sitting at the Mac, in **Ajustes… → Permisos** (Settings… → Permissions):

- **Screen Recording**, to view. macOS may ask you to reopen Mac Remote afterwards.
- **Accessibility**, to control. Without it you can still see the screen, but the iPhone warns that it can only watch.

**Multiple displays.** If the Mac has more than one (built-in and an external monitor), a picker with each display's name appears at the top; mouse and keyboard go to the one you're viewing. Each iPhone can watch a different one.

**Closed lid.** When you close the lid, macOS turns off the built-in display. If you were viewing it and a monitor is connected, the view switches to the monitor on its own and tells you so. With no monitor there's nothing left to see: the view closes with an explanation, and everything else (status, actions, restart) keeps working. To see the Mac with the lid closed and no monitor, you need an HDMI dummy plug (about €10).

While someone is watching, the menu bar icon turns into an eye and the menu shows which iPhone is watching, with a **Cortar** (Stop) button. macOS also shows its own screen recording indicator. Only the iPhone viewing the screen can move the mouse or type, and the Mac stops sharing as soon as the view is closed or the connection drops.

## Shared clipboard

While you're viewing the Mac's screen:

- Whatever you copy on the Mac (⌘C) lands on the iPhone's clipboard automatically; «Copiado del Mac» (Copied from Mac) appears at the bottom.
- The **Pegar** (Paste) button in the top bar sends what you copied on the iPhone to the Mac and pastes it at the cursor.

Text only, up to 64 KB. Anything password managers mark as concealed never leaves the Mac. Sharing stops when you close the screen view.

## Status cards and quick actions

Each card on the dashboard opens its detail view:

- **Batería** (Battery): status, charge, health (capacity versus the original, as in System Settings), cycle count, capacity in mAh, the Mac's power draw in watts, current flowing in or out, voltage, temperature and charger wattage.
- **CPU**: processor, total usage (apps and system), load average, performance and efficiency cores, temperature (average and maximum across the chip's sensors), thermal state, process count and the top consumers.
- **Memoria** (Memory): memory pressure (the real indicator of whether you're running short), a breakdown like Activity Monitor's (app, wired, compressed, cached, free), swap and the apps using the most memory.
- **Disco** (Disk): one block per volume (startup disk first, then external ones), each with capacity, used and percentage full, free space and what macOS can free up on its own, trash, format, type and SMART status; for the startup disk, the SSD temperature too. Below that, an option to empty the trash.

Quick actions are entirely your own: add them on the Mac («Editar acciones rápidas…», Edit Quick Actions…) and they show up on the iPhone.

## Audio and microphone (for taking a call on your Mac)

On the iPhone dashboard:

- **Oír el Mac** (Hear the Mac): whatever plays on the Mac (all apps, Teams included) is sent to the iPhone and comes out wherever its audio is routed: speaker, headphones or **AirPods**. Uses the Mac's Screen Recording permission. Opus at 96 kbps, around 100 ms of latency.
- **Micrófono** (Microphone): the iPhone's microphone (or your AirPods') acts as the Mac's microphone. In your calling app, choose **«Mac Remote (iPhone)»** as the microphone. With the microphone on, the iPhone switches to call mode, which cancels echo.

While you're listening or talking, the connection stays up even if you lock the iPhone or switch apps (the app itself does lock, and asks for Face ID when you return). On the Mac, the menu shows who is listening or talking, with **Cortar** (Stop).

The «Mac Remote (iPhone)» microphone is a Mac audio driver (like the ones Zoom or Loopback install). Install it once from **Ajustes… → Micrófono del iPhone → Instalar** (Settings… → iPhone Microphone → Install; macOS asks for your password) and remove it from the same place. It's a device with linked output and input: Mac Remote plays the iPhone's voice into the output and apps hear it on the input. The output can't be selected as a speaker, so it doesn't appear in System Settings → Sound → Output.

**Camera:** with a free Apple account, macOS doesn't allow creating virtual cameras (that requires a system extension, which needs the paid developer program). To use the iPhone's camera on the Mac there's Apple's **Continuity Camera**, with nothing to install, as long as the iPhone is near the Mac.

## Quick actions

They live in `~/Library/Application Support/MacRemote/actions.json` (agent menu → «Editar acciones rápidas…»). Each action:

```json
{ "id": "disk", "title": "Espacio en disco", "symbol": "internaldrive", "command": "df -h /System/Volumes/Data | awk 'NR==2 {print \"Usado: \" $3; print \"Libre: \" $4}'", "confirm": false, "timeout": 60 }
```

- `symbol`: the name of an SF Symbol.
- Output is shown formatted on the iPhone: a single line is a message, `Key: value` lines become a data card (`%` values get a bar), `df`- or `ps`-style columns become a table, and JSON gets sorted. The raw text is available in the result's «…» menu, next to «Copiar» (Copy).
- `command`: runs with `zsh -lc` (your usual PATH), with a limit of 60 s and 16 KB of output.
- `confirm`: if `true`, the iPhone asks for confirmation first.

Changes apply without restarting the agent.

## Keeping the Mac reachable away from home

- Turn on «Mantener el Mac despierto» (Keep the Mac awake), in the agent or from the iPhone.
- Leave it **plugged in with the lid open**. "Keep awake" stops it from sleeping due to inactivity, but closing the lid always puts macOS to sleep, unless an external display is connected.
- If you need the lid closed, use **closed-lid mode (experimental)**. Enable it once while sitting at the Mac, in Ajustes → Experimental (Settings → Experimental): macOS asks for the administrator password and installs a sudo rule (`/private/etc/sudoers.d/macremote-lidclosed`) that only allows `pmset -a disablesleep 1` and `0`. After that you can turn it on and off from the iPhone.
  - With the mode on, the Mac never sleeps: don't put it in a sleeve or backpack.
  - It turns itself off if the battery drops below 20% without a charger, and also when you quit the agent. It turns back on when the agent starts, for example after a restart.
  - Removing the permission in Settings deletes the rule and leaves sleep as it was.

- You can turn the display off from the iPhone so it doesn't stay on.
- With FileVault on, after a restart or a power cut the Mac stays on the unlock screen until someone types the password in person: Mac Remote won't be reachable. This is a macOS protection and can't be bypassed remotely. The agent detects whether FileVault is on and the iPhone warns you before restarting. Only restart if you'll be back, or someone is at home.
- Turn on «Abrir Mac Remote al iniciar sesión» (Open Mac Remote at login) in Settings.
- Click «Conceder permiso» (Grant permission) in Ajustes → Permisos (Settings → Permissions) so you can restart from the iPhone: macOS asks once, and you need to be at the Mac.

## Languages

Both apps come in Spanish, English, French, German, Italian, Catalan and Portuguese. On the iPhone the language is in the **…** menu (and behind the globe button before pairing); on the Mac, in Settings. **Automatic** follows the device and falls back to English when the device language isn't one of these. The Mac answers each iPhone in that iPhone's language, so the status cards and messages match the app.

Spanish is the source language: the texts in the code are the translation keys. All translations live in `Localization/translations.json`. After changing texts in the code:

```bash
scripts/localization/update.py --extract
```

It builds both apps, picks up every localizable text, lists the ones still missing a translation and writes the `.strings` files the apps read. Text outside SwiftUI views goes through `L("…")` (see `Localization.swift`). To add a language, add it to `AppLanguage` and `LANGUAGES` in the script, and fill in its column.

## Tests

All of them, one layer at a time (takes about 8 minutes):

```bash
scripts/test-all.sh
```

Or just some layers: `scripts/test-all.sh server unit e2e ui`.

| Layer | What it tests |
|---|---|
| `server` | Local signaling server: routes, server time, signature on connect, presence, relaying, invalid messages, who can join each room (Mac's list, QR password, expiry, kicks) and reconnections. |
| `unit` | RemoteKit: identity, invitations, signed messages, control protocol, control client and two WebRTC connections linked locally. |
| `e2e` | The real Mac agent in test mode, the local server and a test iPhone written with the same code as the app: pairing (confirming, rejecting or not answering on the Mac, same code on both sides), strangers kept out of the room, a clock 10 minutes off, every command, actions (errors, timeouts, large output, background processes), keep awake, closed-lid mode, FileVault and reconnections. |
| `ui` | The iPhone app in the simulator against that agent: pairing by pasting the link or opening it from outside, on-screen code, rejection on the Mac, bad or expired links, actions, confirmations, Mac controls (with the FileVault warning), closed-lid mode, forgetting the Mac and returning from the background. |

The agent's **test mode** only exists in Debug and is enabled with `MACREMOTE_TEST_HOME`: it uses that folder instead of yours, always keeps an invitation open (in `pairing-link.txt`), writes each pairing request to `pairing-request.json` and waits for "allow" or "deny" in `pairing-decision`. Instead of locking, turning off the display, restarting or changing closed-lid mode, it logs the action to `power.log`; that mode is only "allowed" if the file `lid-closed-available` exists. It never touches your real pairings or settings.

In Debug, the agent writes the pairing link to stderr (`PAIRING_LINK …`) and the iPhone app accepts `MACREMOTE_PAIR_LINK` at launch, so you can pair the simulator without a camera:

```bash
SIMCTL_CHILD_MACREMOTE_PAIR_LINK="macremote://pair?d=…" xcrun simctl launch booted com.joseojalvo.macremote.ios
```

## Making your own version (fork)

1. Fork the repo and follow "Getting started".
2. Replace the identifier prefix (`com.joseojalvo.macremote`) with your own, for example with a project-wide find and replace. With a free Apple account every identifier has to be unique.
3. Deploy your own signaling server (`scripts/deploy.sh server`, needs a free Cloudflare account) and put its address in `Config/Local.xcconfig`:

```
MACREMOTE_SERVER_HOST = your-server.your-account.workers.dev
```

The signaling server only puts the devices in touch: it can't see the screen, the audio or the commands, and it can't impersonate any of them (see "How security works").

## Contributing

Suggestions and fixes are welcome: open an issue or a pull request. Before submitting, run the tests (`scripts/test-all.sh`) and explain what changes and why. Changes that touch pairing or the protocol need tests that cover them.

## Roadmap

- iPhone camera as the Mac's camera, remotely (needs a paid developer account).
- **Phase 3:** files, Mac notifications and a self-hosted TURN relay for networks that block direct connections (4G with CGNAT, corporate networks).
- Mac key in the Keychain once the agent is signed with Developer ID (today it's stored in a 0600 file).
