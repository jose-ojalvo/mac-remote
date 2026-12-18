# User guide

Everything Mac Remote does, feature by feature. The apps' source language is Spanish, so each
on-screen label is quoted in Spanish with its English meaning; with the app set to English you'll
see the English text.

To install it, see the [Quick start](../README.md#quick-start) or the [Runbook](RUNBOOK.md).

- [Pairing](#pairing)
- [Viewing and controlling the screen](#viewing-and-controlling-the-screen)
- [Picture in Picture](#picture-in-picture)
- [Showing the iPhone's screen on the Mac](#showing-the-iphones-screen-on-the-mac)
- [Shared clipboard](#shared-clipboard)
- [Status cards](#status-cards)
- [Quick actions](#quick-actions)
- [Power actions](#power-actions)
- [Audio and microphone (for calls)](#audio-and-microphone-for-calls)
- [Keeping the Mac reachable away from home](#keeping-the-mac-reachable-away-from-home)
- [Face ID lock](#face-id-lock)
- [Languages](#languages)
- [Mac agent settings](#mac-agent-settings)
- [How security works](#how-security-works)

## Pairing

1. On the Mac: menu-bar icon → **Emparejar iPhone…** (Pair iPhone…). A window shows a QR code and
   the signaling server it points to. **Generar otro** (Generate another) makes a new one.
2. On the iPhone: scan the QR code with Mac Remote. You can also paste the `macremote://pair?…`
   link, or open it from outside the app (the app then asks you to confirm before pairing).
3. Both devices show a 6-digit code. Click **Permitir** (Allow) on the Mac only if the codes match.
   **Rechazar** (Reject) refuses the request and invalidates that QR code.

A QR code is single-use and expires after 5 minutes. One Mac can have several iPhones. The iPhone
controls the last Mac it paired with.

**Removing an iPhone.** On the Mac, the menu lists the paired iPhones («Conectado ahora» or
«Última vez…»). The remove button next to each one revokes it at once. On the iPhone, **…** →
**Olvidar este Mac** (Forget This Mac) deletes the pairing; if the Mac is connected at that moment
it also revokes the iPhone there. If not, remove it later from the Mac's menu.

## Viewing and controlling the screen

On the dashboard, tap **Ver pantalla** (View Screen). The Mac streams a display as video over the
encrypted connection: up to 1920 px on the long side, 30 fps, 6 Mbps at most. On a slow network it
drops frame rate before sharpness.

| Gesture | On the Mac |
|---|---|
| Tap | Click |
| Double tap | Double click |
| Touch and hold | Right click |
| One-finger drag | Drag (select, move windows) |
| Two-finger drag | Scroll |
| Pinch | Zoom on the iPhone (to read or aim). A zoom badge in the top bar resets it. |

**Top bar.** A floating bar (Liquid Glass on iOS 26 or later) holds, from left to right: close,
the display picker (with more than one display), zoom reset (while zoomed), «Solo ver · Arreglar»
(View only · Fix, when the Mac lacks the control permission), **hear the Mac**, **microphone**,
paste and keyboard.

**Keyboard.** The keyboard button opens the iPhone keyboard plus a bar with esc, ⇥, ⌘ ⌥ ⌃ ⇧,
arrow keys and ⌦. Modifiers apply to the next key: ⌘ then «c» sends ⌘C. Text is sent as typed,
accents and emoji included, whatever the Mac's keyboard layout.

**Permissions on the Mac.** Granted once, while sitting at the Mac, in **Ajustes… → Permisos**
(Settings… → Permissions) or the assistant (**Abrir asistente…**):

- **Screen Recording**, to view (and to hear the Mac). macOS may ask you to quit and reopen Mac Remote.
- **Accessibility**, to control. Without it you can still watch; the iPhone says it's view-only.

If the iPhone asks to view the screen and a permission is missing, the Mac opens the assistant on its own.

**Multiple displays.** With more than one display, a picker with each display's name appears at the
top. Mouse and keyboard go to the display you're viewing. Each iPhone can watch a different one.

**Closed lid.** Closing the lid turns off the built-in display. If you were viewing it and a monitor
is connected, the view moves to the monitor and tells you so. With no monitor, the view closes with
an explanation; status, actions and restart keep working. To see the Mac with the lid closed and no
monitor, you need an HDMI dummy plug.

**On the Mac.** While someone is watching, the menu-bar icon becomes an eye and macOS shows its own
screen-recording indicator. The menu shows who is watching, listening or talking, with **Cortar**
(Stop). Only the iPhone viewing the screen can move the mouse or type, and sharing stops as soon as
the view closes or the connection drops.

## Picture in Picture

While the screen view is open, leaving the app (home, another app, locking the iPhone) floats the
Mac's screen in iOS's Picture in Picture window.

- Tapping the "back to app" button in the floating window reopens the screen view.
- Returning to the app closes the floating window and shows the screen view again.
- Closing the floating window stops the video. Sound and microphone, if on, keep going.
- Closing the screen view inside the app stops the video, so nothing floats afterwards.
- After a reconnection, the floating screen asks the Mac for the video again.

iOS decides when Picture in Picture is allowed. It needs the video to have started, a device that
supports it, and the system setting **Settings → General → Picture in Picture → Start Automatically**.

## Showing the iPhone's screen on the Mac

The other direction: the iPhone's screen in a window on the Mac, for a demo or to share it in a
video call. It's what iPhone Mirroring does, which isn't available in the EU.

1. Open Mac Remote on the iPhone, connected to the Mac (the first connection with this version
   registers the broadcast on the Mac).
2. Tap **Mostrar el iPhone en el Mac** (Show iPhone on Mac), under **Ver pantalla**. iOS shows its
   broadcast sheet with Mac Remote chosen: tap **Iniciar emisión** (Start Broadcast).
3. After the 3-second countdown, a window «Pantalla de *your iPhone*» opens on the Mac. It follows
   the iPhone as it turns. Go to any app: everything on screen is sent, notifications included.

To stop: the red indicator in the iPhone's status bar or Control Center, or **Cortar** (Stop) next to
«Pantalla del iPhone» in the Mac's menu. Closing the window only hides it; **Mostrar** (Show) in
the menu brings it back.

What it can't do:

- **Control the iPhone from the Mac.** iOS doesn't allow it for any app; only Apple's own iPhone
  Mirroring can.
- **Sound.** Only the image is sent.
- **Apps that block recording** (video streaming, some banking apps) show black, as in any screen
  recording.

How it stays safe: iOS runs the broadcast in a separate extension that can't use the app's key or
connection, so the app gives it its own key and registers it on the Mac over its encrypted session.
The Mac lets that key into its room only to send video: it can't make requests or pair, and
forgetting the iPhone on the Mac removes it too.

## Shared clipboard

While you're viewing the Mac's screen:

- What you copy on the Mac (⌘C) lands on the iPhone's clipboard, with a «Copiado del Mac» (Copied
  from Mac) notice.
- The paste button in the top bar sends what you copied on the iPhone to the Mac and pastes it at
  the cursor (⌘V). It's the system paste button, so iOS doesn't prompt.

Text only, up to 64 KB. Anything password managers mark as concealed or transient never leaves the
Mac. Sharing stops when you close the screen view.

### Clipboard history

Like Windows' clipboard history (⊞V), the iPhone keeps what passes through the shared clipboard so
you can paste it again later. Open it with the **Historial del portapapeles** (Clipboard History)
button in the screen view's top bar, next to paste.

- It records what you copy on the Mac and what you paste from the iPhone, newest first, with where
  it came from and when. Copying the same text again moves it to the top instead of repeating it.
- **Tap** a text to paste it at the Mac's cursor. If the Mac can't be controlled (Accessibility
  missing), tapping copies it to the iPhone instead.
- **Touch and hold** for more: **Pegar en el Mac** (Paste on Mac), **Copiar en el iPhone** (Copy to
  iPhone), **Fijar** (Pin) and **Eliminar** (Delete). Swipe right to pin, left to delete.
- It keeps the last 25 texts. **Pinned** texts don't count and stay until you unpin them.
  **Borrar** (Clear) empties the history but keeps the pinned ones.
- The history stays on the iPhone only: in a file that can only be read while the iPhone is
  unlocked, left out of iCloud and computer backups, and behind the app's Face ID lock.

## Status cards

The dashboard shows four cards. Each opens a detail view:

- **Batería** (Battery): state, charge, health (capacity versus the original), cycle count, capacity
  in mAh, the Mac's power draw, current in or out, voltage, temperature and charger wattage.
- **CPU**: processor, usage (apps and system), load average, performance and efficiency cores,
  temperature (average and maximum), thermal state, process count, and the processes using the most CPU.
- **Memoria** (Memory): memory pressure, an Activity Monitor-style breakdown (app, wired, compressed,
  cached, free), swap, and the apps using the most memory.
- **Disco** (Disk): one block per volume (startup disk first), with capacity, used, free, space macOS
  can free on its own, trash, format, type and health; the startup disk also shows the SSD
  temperature when available. Each volume's trash can be emptied from here.

When the connection drops, the last figures stay on screen, dimmed.

## Quick actions

Quick actions are your own shell commands. None ship by default; the useful built-ins (disk,
processes, trash) live in the status cards. When you add some, a **Acciones rápidas** (Quick actions)
section appears on the dashboard.

They live in `~/Library/Application Support/MacRemote/actions.json`. Open it from the Mac menu →
**Editar acciones rápidas…** (Edit Quick Actions…) or Settings → **Este Mac → Acciones → Mostrar en
Finder**. The file is read on every request, so changes apply without restarting the agent.

```json
[
  {
    "id": "uptime",
    "title": "Uptime",
    "symbol": "clock",
    "command": "uptime",
    "confirm": false,
    "timeout": 30
  }
]
```

| Field | Meaning |
|---|---|
| `id` | Unique id. The iPhone only ever sends this id. |
| `title` | Text on the iPhone. |
| `symbol` | An SF Symbol name. |
| `command` | Runs with `/bin/zsh -lc` (your usual PATH). Output is capped at 16 KB. |
| `confirm` | Optional. `true` makes the iPhone ask before running it. |
| `timeout` | Optional, in seconds. Default 60, maximum 80. The whole process group is stopped on timeout. |

The iPhone formats the output: a single line is a message, `Key: value` lines become a data card
(values with `%` get a bar), `df`- or `ps`-style columns become a table, and JSON is pretty-printed.
The result's «…» menu shows the raw text and copies it.

## Power actions

From the dashboard's system section:

| Action | What it does on the Mac |
|---|---|
| **Mantener despierto** (Keep awake) | Prevents idle sleep. Also in the Mac menu («Mantener el Mac despierto»). |
| **Bloquear pantalla** (Lock screen) | Locks the session, like ⌃⌘Q. |
| **Apagar la pantalla** (Turn display off) | `pmset displaysleepnow`. |
| **Tapa cerrada** (Closed lid, experimental) | Keeps the Mac awake with the lid closed. See below. |
| **Reiniciar** (Restart) | Restarts through System Events. The iPhone warns first if FileVault is on. |

Restart needs the Automation permission for System Events: grant it once at the Mac in **Ajustes… →
Permisos → Reiniciar desde el iPhone** (Restart from the iPhone).

## Audio and microphone (for calls)

Both buttons are in the screen view's top bar. Once on, they keep going after you close the screen
view; the dashboard then shows what's on, where it sounds, and buttons to turn each one off.

- **Oír el Mac** (Hear the Mac): whatever plays on the Mac (all apps) comes out of the iPhone's
  speaker, headphones or AirPods. Opus at 96 kbps. Uses the Mac's Screen Recording permission.
- **Micrófono** (Microphone): the iPhone's microphone (or your AirPods') becomes the Mac's microphone.
  In the calling app, pick **«Mac Remote (iPhone)»**. With the microphone on, the iPhone uses call
  mode (`voiceChat`), which cancels echo. iOS asks for microphone access the first time.

While you're listening or talking, the connection stays up with the iPhone locked or in another app.
The app itself still locks and asks for Face ID when you return.

**Installing the virtual microphone.** «Mac Remote (iPhone)» is an audio driver, like the ones Zoom
or Loopback install. Install it once from **Ajustes… → Micrófono del iPhone → Instalar…** (macOS asks
for your password) and remove it from the same place. It's copied to
`/Library/Audio/Plug-Ins/HAL/MacRemoteMic.driver` and Core Audio restarts, so sound on the Mac cuts out
for a moment. The output side can't be chosen as a speaker, so it doesn't appear in **System Settings
→ Sound → Output**.

**Camera.** A virtual camera needs a system extension, which needs the paid Apple developer program.
To use the iPhone's camera on the Mac, use Apple's Continuity Camera with the iPhone nearby.

## Keeping the Mac reachable away from home

- Turn on «Mantener el Mac despierto» (Keep the Mac awake), on the Mac or from the iPhone.
- Leave it **plugged in with the lid open**. Keep awake stops idle sleep, but closing the lid always
  puts macOS to sleep unless an external display is connected.
- For the lid closed, use **closed-lid mode (experimental)**. Enable it once at the Mac in
  **Ajustes… → Experimental**. macOS asks for the administrator password and installs a sudo rule,
  `/private/etc/sudoers.d/macremote-lidclosed`, that only allows `pmset -a disablesleep 1` and `0`.
  Then turn it on and off from the iPhone.
  - With the mode on the Mac never sleeps: don't put it in a sleeve or bag.
  - It turns itself off when the battery drops to 20 % or less without a charger, and when you quit
    the agent. It turns back on when the agent starts if it was on.
  - Turning the setting off deletes the rule and restores normal sleep.
- You can turn the display off from the iPhone so it doesn't stay lit.
- With FileVault on, after a restart or power cut the Mac waits at the unlock screen until someone
  types the password in person. Mac Remote can't reach it until then. Only restart if someone can
  unlock it.
- Turn on **Abrir Mac Remote al iniciar sesión** (Open Mac Remote at login) in **Ajustes… → Arranque**.
- Grant the restart permission (above) while you're at the Mac.

## Face ID lock

The iPhone app asks for Face ID, Touch ID or the passcode before showing anything, and again every
time it comes back from the background. If you cancel, it waits until you tap the unlock button.
Locking the app closes the connection, unless sound, the microphone or Picture in Picture is in use.

## Languages

Both apps come in Spanish, English, French, German, Italian, Catalan and Portuguese. On the iPhone the
language is in the **…** menu (and behind the globe button before pairing); on the Mac, in
**Ajustes… → Idioma**. **Automático** (Automatic) follows the device and falls back to English. The
Mac answers each iPhone in that iPhone's language, so reports and messages match the app.

To add or change translations, see the [Playbook](PLAYBOOK.md#play-4-add-or-update-a-language-or-translation).

## Mac agent settings

The menu-bar icon → **Ajustes…** (Settings…):

| Section | What it does |
|---|---|
| **Idioma** (Language) | The agent's language. |
| **Servidor de enlace** (Signaling server) | The Worker URL. Already-paired iPhones keep the address from their QR code: if you change it, pair them again. |
| **Arranque** (Startup) | Open Mac Remote at login. |
| **Permisos** (Permissions) | Restart from the iPhone (Automation), view the screen (Screen Recording), control mouse and keyboard (Accessibility), and the permissions assistant, which can also reset a permission that went stale after an update. |
| **Micrófono del iPhone** (iPhone microphone) | Install or remove the virtual microphone. |
| **Experimental** | Allow closed-lid mode from the iPhone. |
| **Este Mac** (This Mac) | The Mac's id and the actions file. |

## How security works

1. Each device has an Ed25519 key pair that never leaves it. Its id is the first 16 bytes of the
   SHA-256 of its public key, in hex.
2. The Mac's QR code contains its public key, its name, the server URL and a single-use token that
   expires after 5 minutes.
3. The iPhone sends back the signed token. If it's valid, the Mac **asks whoever is at it to confirm**
   and shows a 6-digit code that the iPhone shows too, derived from both keys and the token. If
   someone copied the link, their code won't match: the request is rejected and the link stops
   working. Once accepted, the Mac stores the iPhone as trusted and sends a signed reply; the iPhone
   only accepts it if it's signed by the Mac from the QR code.
4. On every connection, the WebRTC offer and answer (which carry the DTLS fingerprint) are signed.
   The signaling server can't read anything or impersonate anyone.
5. When connecting to the signaling server, each device signs the room, its id, its role and the
   time. The server verifies the signature, so nobody can pose as your Mac or iPhone even if they
   know its id.
6. The Mac tells the server which iPhones it has paired, and only those can join its room. A new
   iPhone can only join while a pairing is open, with a room password derived from the current QR
   code (the server never sees the token). Knowing your Mac's id isn't enough to fill its room and
   lock you out. Removing an iPhone kicks it out immediately.
7. Devices sign with the server's time (`/time`), so a wrong clock doesn't stop them from connecting.
   Trusting that time gives the server no extra power: at worst it can stop relaying messages.
8. Control data, video and audio are end-to-end encrypted (DTLS) and go directly between the devices
   whenever the network allows it.
9. The iPhone can only request operations from a fixed list. Quick actions are defined on the Mac and
   the iPhone only picks one by id.
10. A pairing link opened from outside the app asks for confirmation before pairing.
11. «Olvidar este Mac» (Forget This Mac) on the iPhone also revokes its access on the Mac, if the Mac
    is connected at the time.

Where keys and pairings are stored, and how to revoke or rotate them:
[Runbook → Where state lives](RUNBOOK.md#where-state-lives).
