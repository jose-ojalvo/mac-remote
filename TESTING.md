# Real-device testing

What the automated tests can't cover. About 20 minutes.

## Before you start

- [ ] `cd signaling && npx wrangler login` (once)
- [ ] Apple ID in Xcode → Settings → Accounts (once)
- [ ] iPhone connected by cable, unlocked, Developer Mode on
- [ ] `scripts/deploy.sh` finishes with "Done"

## At home, sitting at the Mac

1. [ ] **Pair.** Mac Remote menu → **Emparejar iPhone** (Pair iPhone). Scan the QR code. The iPhone shows a 6-digit code and the Mac asks you to confirm the same code. Click **Permitir** (Allow).
2. [ ] **Reject.** On the iPhone, open the dashboard's **…** menu → «Olvidar este Mac» (Forget This Mac); generate a new QR code on the Mac and scan it. This time click **Rechazar** (Reject) on the Mac: the iPhone should say «Se rechazó en el Mac» (Rejected on the Mac). That QR code no longer works: generate another one and pair properly.
3. [ ] **Restart permission.** Agent settings → **Permisos** (Permissions) → **Conceder permiso** (Grant permission). Accept the macOS dialog.
4. [ ] **Closed-lid mode.** Agent settings → **Experimental** → turn it on. macOS asks for your password. The status should change to «Permitido» (Allowed).
5. [ ] **Screen.** Agent settings → Permisos → grant «Ver la pantalla» (View the screen) and «Controlar ratón y teclado» (Control mouse and keyboard). If macOS asks, quit and reopen Mac Remote. Both should end up as «Concedido» (Granted).
6. [ ] **Open at login.** Agent settings → **Arranque** (Startup), turn it on. Without this, there's no agent after a restart.

## Away from home Wi-Fi (cellular data)

7. [ ] The iPhone connects and the dashboard shows real battery, disk and memory figures.
8. [ ] **Ver pantalla** (View Screen): the Mac's screen appears. On the Mac, the menu bar icon is an eye.
9. [ ] Tap a Dock icon (click), touch and hold on the desktop (right click), drag a window, scroll a web page with two fingers, pinch to zoom.
10. [ ] Keyboard: type in Notes with accents; try ⌘ + "a" to select all.
11. [ ] **With an external monitor connected:** the picker with both displays appears at the top; switch to the monitor and check that clicks land on it.
12. [ ] While viewing the built-in display with the monitor connected, close the lid: the view switches to the monitor on its own and says so.
13. [ ] On the Mac, menu → **Cortar** (Stop): the iPhone reports that sharing has stopped.
14. [ ] Open the **Disco** (Disk) and **CPU** cards: the details show as data, and the CPU card lists the top processes as a table, not as console text. If you have quick actions, run one: «…» → «Ver texto original» (View raw text) shows the text as is.
15. [ ] Lock screen works.
16. [ ] Turn on closed-lid mode from the iPhone, close the lid (no monitor), wait 2 minutes: the iPhone stays connected and «Ver pantalla» explains that no display is on. Turn it off when you're done.
17. [ ] Restart: the iPhone warns about FileVault. After restarting, macOS will ask for your password on the Mac; until then the iPhone can't connect. That's expected.

## Audio and calls

18. [ ] On the Mac: Mac Remote settings → **Micrófono del iPhone** (iPhone Microphone) → **Instalar…** (Install…) (enter your password). It should show «Instalado» (Installed).
19. [ ] On the iPhone, with AirPods in: open **Ver pantalla**, tap the speaker button (**Oír el Mac**, Hear the Mac) in the top bar and play a video on the Mac. You hear it in the AirPods; lock the iPhone: you can still hear it.
20. [ ] Tap the microphone button (**Micrófono**) in the top bar (accept the microphone permission the first time). On the Mac, open Voice Memos or Teams → microphone «Mac Remote (iPhone)» and speak: your voice is heard/recorded.
21. [ ] A Teams test call from the Mac, talking and listening only through the iPhone.

## Picture in Picture

22. [ ] Open **Ver pantalla** and wait for the image. Go to the Home Screen: the Mac's screen keeps floating.
23. [ ] Tap the floating window's button to return to the app: the floating window closes and the screen view is back.
24. [ ] Float it again, then close the floating window: on the Mac, the eye icon goes away (sharing stopped). Sound, if on, keeps playing.

## iPhone screen on the Mac

28. [ ] Open the app connected to the Mac, tap **Mostrar el iPhone en el Mac** → **Iniciar emisión**. A window with the iPhone's screen opens on the Mac within a few seconds.
29. [ ] Turn the iPhone to landscape in an app that rotates (Photos): the window turns too. Go to another app: it keeps going.
30. [ ] Mac menu → «Pantalla del iPhone» → **Cortar**: the broadcast ends on the iPhone with «Se dejó de mostrar desde el Mac». Start it again and stop it from the iPhone's status bar: the window closes.

31. [ ] Scroll a long list fast (Settings, Mail): text stays readable while it moves, with no visible lag behind the iPhone. The agent's `video` log shows the frame rate that arrives (about 60 fps on home Wi-Fi).

To measure quality, delay and the frame rate that really arrives on the Mac without the iPhone (a detailed screen scrolling at 60 fps, iPhone → Mac over a local WebRTC link; prints QP, bitrate, delay percentiles and fps shown; `MACREMOTE_BENCH_FPS` and `MACREMOTE_BENCH_KBPS` change the rate and cap the bandwidth):

```bash
cd Packages/RemoteKit && MACREMOTE_BENCH=1 swift test --filter PhoneScreenBenchmark 2>&1 | grep BENCH
```

## Clipboard history

25. [ ] With the screen open, copy three different texts on the Mac. Open the history button (next to paste): the three are there, newest first, marked «Del Mac».
26. [ ] Put the cursor in Notes on the Mac and tap an older text: it's pasted and moves to the top.
27. [ ] Pin one, tap **Borrar** (Clear): only the pinned one remains. Close and reopen the app: it's still there.

## If something goes wrong

- Agent log: Console.app, filtering by "Mac Remote".
- Deployment log: `build/deploy.log`. iPhone build log: `build/iphone-build.log`.
- To stop using closed-lid mode: Agent settings → Experimental → turn it off (removes the sudo permission).
- More symptoms and fixes: [Runbook → Troubleshooting](docs/RUNBOOK.md#troubleshooting).
