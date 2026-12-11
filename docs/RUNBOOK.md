# Runbook

How to set up, deploy, check and fix a Mac Remote installation. Mac Remote is self-hosted: you run
the Mac agent, the iPhone app and your own signaling Worker. Nobody else operates it for you.

- [Architecture at a glance](#architecture-at-a-glance)
- [First-time setup](#first-time-setup)
- [Deploying updates](#deploying-updates)
- [Routine checks](#routine-checks)
- [Troubleshooting](#troubleshooting)
- [Recovery procedures](#recovery-procedures)
- [Where state lives](#where-state-lives)
- [Severity and escalation](#severity-and-escalation)

## Architecture at a glance

| Part | Runs on | Talks to | Stores |
|---|---|---|---|
| Mac agent (`Mac Remote.app`, menu bar) | Your Mac, as your user | Worker (WebSocket), iPhone (WebRTC) | Its key, paired iPhones, actions, settings |
| iPhone app (`Mac Remote`) | Your iPhone | Worker (WebSocket), Mac (WebRTC) | Its key, paired Macs, language |
| Signaling Worker (`mac-remote-signaling`) | Your Cloudflare account | Both devices | One Durable Object per Mac: the allowed iPhones and any open pairing |
| Virtual microphone (`MacRemoteMic.driver`) | Core Audio on the Mac | The agent | Nothing |

What each piece needs to work:

- The Worker only introduces the devices. Once WebRTC connects, control, video and audio flow directly
  between them, encrypted with DTLS. NAT traversal uses public STUN servers (Cloudflare and Google).
  There is **no TURN relay**, so networks that block peer-to-peer traffic can't connect.
- The Worker has three routes: `/health` (returns `ok`), `/time` (server time, used to sign) and
  `/ws` (the signed WebSocket). It has no secrets and no environment variables; its only binding is
  the `ROOMS` Durable Object namespace (`signaling/wrangler.toml`).
- The iPhone keeps the server URL from the QR code it scanned. The Mac's URL comes from the build
  (`MACREMOTE_SERVER_HOST`) or from its settings.

## First-time setup

### 1. Tools and Apple signing

1. Install Xcode 27, then `brew install xcodegen` and Node.js.
2. Add your Apple ID in **Xcode → Settings → Accounts**. A free account works; the iPhone app then
   expires after 7 days.
3. Find your team ID (Xcode → Settings → Accounts → your team, or the Apple developer portal).

### 2. `Config/Local.xcconfig`

This file is git-ignored and included by `Config/Base.xcconfig`. It holds two keys:

| Key | Value | Written by |
|---|---|---|
| `DEVELOPMENT_TEAM` | Your Apple team ID | You |
| `MACREMOTE_SERVER_HOST` | The Worker's host, without `https://`, e.g. `mac-remote-signaling.<account>.workers.dev` | `scripts/deploy.sh server` (or you) |

Without `MACREMOTE_SERVER_HOST`, the agent defaults to `http://localhost:8787`, which only works with
the simulator on the same Mac.

> The agent must be signed with your team. With the hardened runtime, macOS only loads
> `WebRTC.framework` if it's signed by the same team as the app; an ad hoc signature won't launch.

### 3. WebRTC and the Xcode project

```bash
scripts/fetch-webrtc.sh     # WebRTC M158 into Vendor/WebRTC.xcframework, SHA-256 checked
xcodegen generate           # MacRemote.xcodeproj from project.yml (the project is not in git)
```

### 4. Cloudflare and the Worker

1. Create a Cloudflare account. The free Workers plan, with SQLite-backed Durable Objects, is enough
   for personal use; check Cloudflare's current limits if you serve several Macs.
2. Log in once:

   ```bash
   cd signaling && npm ci --ignore-scripts && npx wrangler login
   ```

3. Deploy:

   ```bash
   scripts/deploy.sh server
   ```

   It type-checks, runs `wrangler deploy` (the first time wrangler asks you to choose a `workers.dev`
   subdomain), writes `MACREMOTE_SERVER_HOST` into `Config/Local.xcconfig`, and runs the server test
   suite against the deployed URL. Output goes to `build/deploy.log`.

No secrets or variables need to be set. The Durable Object migration (`v1`, class `Room`) is applied
by the first deploy.

### 5. Mac agent

```bash
scripts/deploy.sh mac
```

It builds the Release agent with your team, replaces `/Applications/Mac Remote.app`, writes the
deployed server into the agent's defaults (`signalingServer`), verifies the code signature and
launches it. Build log: `build/mac-build.log`.

Then, sitting at the Mac, grant what the agent asks for. All of it is in **Ajustes… → Permisos**
(Settings… → Permissions) or the permissions assistant:

| Permission | Needed for | Where macOS shows it |
|---|---|---|
| Screen Recording | Viewing the screen and hearing the Mac's sound | Privacy & Security → Screen & System Audio Recording. macOS may ask you to quit and reopen. |
| Accessibility | Mouse and keyboard control | Privacy & Security → Accessibility |
| Automation → System Events | Restart from the iPhone | Asked once when you click «Conceder permiso» |
| Administrator password (once) | Installing the virtual microphone; enabling closed-lid mode | A macOS password prompt |

The Mac does **not** need microphone permission: the iPhone's voice is played into the virtual device.

Optional, also in Settings:

- **Micrófono del iPhone → Instalar…** installs `MacRemoteMic.driver` into
  `/Library/Audio/Plug-Ins/HAL/` and restarts `coreaudiod`.
- **Arranque → Abrir Mac Remote al iniciar sesión** registers a login item. Without it, there is no
  agent after a restart.
- **Experimental → closed-lid mode** installs `/private/etc/sudoers.d/macremote-lidclosed`.

### 6. iPhone app

Connect the iPhone by cable (or the same Wi-Fi), unlock it, accept "Trust This Computer" and turn on
**Developer Mode** (Settings → Privacy & Security). Then:

```bash
scripts/deploy.sh iphone
```

The first time, on the iPhone: **Settings → General → VPN & Device Management → your Apple ID →
Trust**. Build log: `build/iphone-build.log`. The app asks for Camera (QR), Face ID, Microphone and
Local Network when it first needs them.

`scripts/deploy.sh` with no argument runs server, Mac and iPhone in that order.

### 7. Pair

Mac menu → **Emparejar iPhone…**, scan the QR code with the app, check the 6-digit codes match,
click **Permitir**. The pairing window shows which server the QR code points to.

### Local development without Cloudflare

```bash
cd signaling && npm ci --ignore-scripts && npm run dev   # wrangler dev on port 8787
```

Run `MacRemoteAgent` and `MacRemote` (simulator) from Xcode. In Debug, the agent prints the pairing
link to stderr (`PAIRING_LINK …`) and the app accepts it at launch:

```bash
SIMCTL_CHILD_MACREMOTE_PAIR_LINK="macremote://pair?d=…" xcrun simctl launch booted com.joseojalvo.macremote.ios
```

## Deploying updates

| Command | What it updates | Re-pair needed? |
|---|---|---|
| `scripts/deploy.sh server` | The Worker, then tests it live | No, unless the URL changed |
| `scripts/deploy.sh mac` | The agent in `/Applications` | No. Permissions may need repairing (see troubleshooting) |
| `scripts/deploy.sh iphone` | The app on the connected iPhone | No |
| `scripts/deploy.sh` | All three | No |

Order for a change that touches the protocol: Worker first, then Mac, then iPhone. An older agent
ignores requests it doesn't know and the iPhone times out after 15 s (see
[Playbook → Play 3](PLAYBOOK.md#play-3-add-a-control-request-between-iphone-and-mac)).

With a free Apple account, re-run `scripts/deploy.sh iphone` every 7 days.

## Routine checks

| Check | How | Healthy |
|---|---|---|
| Worker up | `curl https://<host>/health` | `ok` |
| Worker clock | `curl https://<host>/time` | `{"now":<ms>}` close to real time |
| Worker deployments | `cd signaling && npx wrangler deployments list` | The version you expect is active |
| Worker live log | `cd signaling && npx wrangler tail` | Requests to `/ws`, `/time`; no exceptions. The Worker doesn't log messages of its own. |
| Agent connected | Mac menu header | «Disponible para conexiones remotas» (Available for remote connections) |
| Agent log | `log stream --predicate 'subsystem == "com.joseojalvo.macremote.agent"'` or Console.app, filter "Mac Remote" | Categories `agent`, `screen`, `sound`, `microphone` |
| Agent crashes | `~/Library/Logs/DiagnosticReports/Mac Remote-*.ips` | None |
| iPhone log | Console.app → your iPhone → filter subsystem `com.joseojalvo.macremote.ios` | Categories `screen`, `pip`, `audio` |
| Paired iPhones | Mac menu → «iPhones emparejados» | Only devices you recognise |
| Closed-lid rule | `ls /private/etc/sudoers.d/macremote-lidclosed` | Present only if you enabled the mode |

## Troubleshooting

| Symptom | Likely cause | Check | Fix |
|---|---|---|---|
| iPhone shows «Mac no disponible» (Mac unavailable) | Agent not running, Mac asleep, or Mac at the FileVault unlock screen after a restart | Is the menu-bar icon there? Menu header says «Sin conexión con el servidor»? | Start the agent, enable **Abrir al iniciar sesión** and keep awake. After a FileVault restart someone must unlock the Mac in person. |
| iPhone can't connect, Mac shows "Available" | No direct path between the networks (CGNAT, corporate firewall); there's no TURN relay | Does it connect on the same Wi-Fi? | Use another network, or a VPN that puts both devices on one network. TURN is on the roadmap. |
| iPhone says «Este Mac ya no reconoce este iPhone» (This Mac no longer recognises this iPhone) | The iPhone was removed on the Mac (the server closes it with code 4003), or the Mac's key changed | Mac menu → paired iPhones | Forget the Mac on the iPhone and pair again. |
| Pairing QR code fails or "expired" | Older than 5 minutes, already used, or rejected | Pairing window | **Generar otro** (Generate another) and scan within 5 minutes. |
| Pairing never reaches the Mac | QR points to a server the iPhone can't reach (often `http://localhost:8787` because `MACREMOTE_SERVER_HOST` was empty at build time) | Pairing window → «Servidor: …» | Run `scripts/deploy.sh server` then `mac`, or set the URL in **Ajustes… → Servidor de enlace**. |
| Black screen or no video | Screen Recording missing or stale after an update; built-in display off with the lid closed | **Ajustes… → Permisos**: «Ver la pantalla» granted? | Assistant → **Reparar**, then quit and reopen. With the lid closed, connect a monitor or use an HDMI dummy plug. |
| View works but taps do nothing ("Solo ver") | Accessibility missing or stale | **Ajustes… → Permisos**: «Controlar ratón y teclado» | Assistant → **Reparar** (resets the entry with `tccutil`) and grant again. |
| No Mac sound on the iPhone | Screen Recording missing; nothing playing | iPhone shows an audio problem under the top bar | Grant Screen Recording and reopen the agent. |
| Mac apps don't hear the iPhone's mic | Virtual mic not installed; calling app uses another input; iOS microphone permission denied | **Ajustes… → Micrófono del iPhone** says «Instalado»? | Install it; choose «Mac Remote (iPhone)» in the calling app; on the iPhone, Settings → Mac Remote → Microphone. |
| Audio stops when the iPhone locks | Neither sound nor mic was on, so the app closed the connection | Dashboard audio indicator | Turn sound or mic on before locking. |
| Picture in Picture doesn't appear | It only starts from the open screen view, after video arrives; system setting off; device unsupported | iPhone Settings → General → Picture in Picture | Open **Ver pantalla**, wait for the image, then leave the app. Turn on **Start Automatically**. |
| High latency or choppy video | Slow or congested network; the stream caps at 30 fps and 6 Mbps and drops frame rate first | Same Wi-Fi vs. cellular | Use 5 GHz Wi-Fi or a better signal; close heavy apps on the Mac. |
| Agent won't start after an update | Signature mismatch (WebRTC.framework not signed by your team) | `codesign --verify --deep --strict "/Applications/Mac Remote.app"`; crash reports | Check `DEVELOPMENT_TEAM`, rebuild with `scripts/deploy.sh mac`. |
| Permissions look granted but don't work after an update | macOS ties the grant to the old signature | Settings shows a grant, the iPhone says it's missing | Assistant → **Reparar** for each permission, then reopen the agent. |
| Restart from the iPhone fails | Automation permission for System Events not granted | **Ajustes… → Permisos → Reiniciar desde el iPhone** | **Conceder permiso**, accept the macOS prompt at the Mac. |
| iPhone shows a hint instead of the closed-lid switch | The sudo rule isn't installed | **Ajustes… → Experimental** status | Enable it there (admin password). |
| Signaling down | Worker not deployed, failing, or over the free-plan limit | `curl https://<host>/health`; `npx wrangler tail`; Cloudflare dashboard metrics | Redeploy (`scripts/deploy.sh server`) or roll back (below). |
| `deploy.sh server` says you're not logged in | Wrangler session expired | `cd signaling && npx wrangler whoami` | `npx --no-install wrangler login`. |
| `deploy.sh iphone`: "No iPhone found" | Locked, not trusted, or Developer Mode off | `xcrun devicectl list devices` | Unlock, trust, enable Developer Mode. |
| CI: SwiftLint or SwiftFormat fails | Style or size budget exceeded; local SwiftFormat isn't 0.62.1 | Run `swiftlint lint --strict` and `swiftformat --lint .` locally | Fix the code or split the type. Don't raise limits ([AGENTS.md](../AGENTS.md)). |
| CI: layer check fails | A file depends on a layer below it | `scripts/graph/generate.py --check` | Move the code to its layer or add a port. |
| CI: coverage gate fails | A module is under 80 % (`MIN_COVERAGE`, a repository variable, default 80) | `MIN_COVERAGE=80 scripts/coverage.sh` | Add unit tests in the module's test target. |
| CI: "Translations are complete" fails | `.strings` files not regenerated or not committed | `python3 scripts/localization/update.py && git status` | Run `scripts/localization/update.py --extract`, fill every language, commit. |
| CI: jobs stay queued ("waiting for a runner") | No runner with the `xcode-27` label is available | The job's queue page | Bring the runner online, or point `runs-on` at an available macOS runner with Xcode 27. |
| CI: SonarCloud job does nothing | No `SONAR_TOKEN` secret | Workflow log | Add the secret (only needed for SonarCloud). |

## Recovery procedures

### Lost or stolen iPhone

1. On the Mac: menu → «iPhones emparejados» → remove button next to that iPhone («Quitar acceso a este
   iPhone»). The agent updates its trusted list and the Worker disconnects the iPhone immediately.
2. If you can't reach the Mac, it's still protected by Face ID on the iPhone app; revoke as soon as
   you can. Quitting the agent also cuts all access.
3. Optionally rotate the Mac's key (below) if you think the iPhone's key was extracted.

### Rotate keys and re-pair

- **Mac key.** Quit the agent, move `~/Library/Application Support/MacRemote/identity.key` and
  `trusted-devices.json` aside, start the agent. The Mac gets a new id and room; every iPhone must
  **Olvidar este Mac** and pair again.
- **iPhone key.** The app has no button to regenerate it. Forgetting a Mac removes only that pairing.
  The key is a Keychain item; iOS may keep Keychain items after the app is deleted.

### Worker rollback

```bash
cd signaling
npx wrangler deployments list     # find the previous good version
npx wrangler rollback <version-id>
curl https://<host>/health
```

The URL doesn't change, so no device needs re-pairing. Room data in Durable Objects is kept.

### Reset the agent's state

Quit the agent first. Then, depending on how far you need to go:

| Reset | Command | Effect |
|---|---|---|
| Settings only | `defaults delete com.joseojalvo.macremote.agent` | Server URL, keep awake, closed-lid preference and language back to defaults |
| Paired iPhones | Remove `~/Library/Application Support/MacRemote/trusted-devices.json` | Every iPhone must pair again |
| Everything | Remove `~/Library/Application Support/MacRemote/` | New Mac key and id; all iPhones re-pair; your `actions.json` is lost |
| Permissions | `tccutil reset ScreenCapture com.joseojalvo.macremote.agent` (also `Accessibility`, `AppleEvents`) | macOS asks again |
| Closed-lid rule | Settings → Experimental off, or `sudo rm /private/etc/sudoers.d/macremote-lidclosed && sudo pmset -a disablesleep 0` | Normal sleep restored |
| Virtual mic | Settings → Micrófono del iPhone → **Quitar**, or `sudo rm -rf /Library/Audio/Plug-Ins/HAL/MacRemoteMic.driver && sudo killall coreaudiod` | Device removed |

If `trusted-devices.json` can't be read, the agent moves it aside as
`trusted-devices.corrupt-<timestamp>.json` instead of overwriting it.

## Where state lives

### Mac

| What | Where | Notes |
|---|---|---|
| Mac private key (Ed25519) | `~/Library/Application Support/MacRemote/identity.key` | File mode 0600, folder 0700. Not in the Keychain yet (see roadmap). Never replaced automatically. |
| Paired iPhones | `~/Library/Application Support/MacRemote/trusted-devices.json` | 0600. Public keys, names, last seen. |
| Quick actions | `~/Library/Application Support/MacRemote/actions.json` | Yours to edit. |
| Settings | Defaults domain `com.joseojalvo.macremote.agent` | `signalingServer`, `keepAwake`, `lidClosedWanted`, `language`, `reopenPermissionsAssistant` |
| Login item | `SMAppService` (System Settings → General → Login Items) | |
| Permissions | macOS TCC database | Screen Recording, Accessibility, Automation |
| Closed-lid sudo rule | `/private/etc/sudoers.d/macremote-lidclosed` | Only `pmset -a disablesleep 1` and `0` |
| Virtual microphone | `/Library/Audio/Plug-Ins/HAL/MacRemoteMic.driver` | |
| Test mode (Debug only) | The folder in `MACREMOTE_TEST_HOME`, defaults suite `com.joseojalvo.macremote.agent.tests` | Never touches your real data |

### iPhone

| What | Where | Notes |
|---|---|---|
| iPhone private key (Ed25519) | Keychain, generic password, service `com.joseojalvo.macremote.identity` | `AfterFirstUnlockThisDeviceOnly`: not synced to iCloud, not restored to another iPhone |
| Paired Macs | App defaults, key `pairedMacs` | Public keys, names, server URL, pairing date. Nothing secret. |
| Language | App defaults, key `language` | |

### Signaling Worker

One Durable Object per Mac (named by the Mac's id) keeps the list of allowed iPhone ids (up to 64)
and, while a pairing is open, a room password and its expiry (at most 15 minutes). No content, keys
or tokens are stored.

## Severity and escalation

Mac Remote has no on-call team. You operate your own installation; the maintainers fix the code.

| Severity | Examples | What to do |
|---|---|---|
| **S1: security** | An unknown iPhone in the paired list; a pairing you didn't approve; a way around the 6-digit check or signatures | Remove the device on the Mac, quit the agent if in doubt, rotate the Mac key. Report privately per [SECURITY.md](../SECURITY.md). Don't open a public issue. |
| **S2: no access** | Worker down, agent won't start, every connection fails | Follow the troubleshooting table; roll back the Worker or reinstall the agent. If it's a bug, open a GitHub issue with logs (redact ids and hostnames). |
| **S3: degraded** | No audio, no PiP, high latency, one permission stale | Troubleshooting table. Open an issue if it reproduces. |
| **S4: cosmetic** | Wrong translation, layout glitch | Open an issue or a pull request. |
