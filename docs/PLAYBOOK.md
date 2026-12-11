# Playbook

Step-by-step procedures for contributors, human or AI. Each play says when to use it, what to do,
which files to touch, which checks must pass and when you're done.

The rules behind these plays are in [AGENTS.md](../AGENTS.md) and
[ARCHITECTURE.md](architecture/ARCHITECTURE.md). This document doesn't repeat them; it applies them.

- [The standard checks](#the-standard-checks)
- [Play 1: Add a feature to the iPhone app (MVI)](#play-1-add-a-feature-to-the-iphone-app-mvi)
- [Play 2: Add a Mac capability (hexagonal)](#play-2-add-a-mac-capability-hexagonal)
- [Play 3: Add a control request between iPhone and Mac](#play-3-add-a-control-request-between-iphone-and-mac)
- [Play 4: Add or update a language or translation](#play-4-add-or-update-a-language-or-translation)
- [Play 5: Add a status card or a quick action](#play-5-add-a-status-card-or-a-quick-action)
- [Play 6: Cut a release](#play-6-cut-a-release)
- [Play 7: Respond to a security report](#play-7-respond-to-a-security-report)
- [Play 8: Onboard as a new contributor or fork](#play-8-onboard-as-a-new-contributor-or-fork)

## The standard checks

Every play ends with these. Run them **one at a time**: the reference machine has 16 GB of RAM.

| # | Command | Gate | In CI |
|---|---|---|---|
| C1 | `swiftlint lint --strict` | Zero violations, warnings included | Yes |
| C2 | `swiftformat --lint .` | Zero files off-style (SwiftFormat 0.62.1) | Yes |
| C3 | `scripts/graph/generate.py --check` | No layer violations; commit the regenerated `docs/architecture/graph.*` | Yes |
| C4 | `MIN_COVERAGE=80 scripts/coverage.sh` | ≥ 80 % line coverage per module and overall | Yes |
| C5 | `scripts/periphery.sh` | Zero dead-code findings | No, run locally |
| C6 | `scripts/localization/update.py --extract` | No new text without an English translation; every language filled | Partly (CI checks the `.strings` are up to date) |
| C7 | `scripts/test-all.sh` | Server, unit, end-to-end and UI layers all green (about 8 minutes) | No (needs a real Mac session), run before the PR |

`scripts/test-all.sh` accepts a subset: `scripts/test-all.sh server unit e2e ui`. Useful variables:
`E2E_FILTER`, `UI_FILTER` (a single test), `MACREMOTE_SIMULATOR` (default `iPhone 16`), `COVERAGE=1`.

## Play 1: Add a feature to the iPhone app (MVI)

**When.** A new screen or a new behaviour on the iPhone.

**Steps.**

1. Model the feature in `PhoneCore`, which imports only Foundation, Observation and RemoteKit:
   - `XState`: a value type (`Equatable`) with everything the view shows.
   - `XIntent`: an enum of everything that can happen.
   - `XFeature`: holds the ports it needs and exposes
     `func reduce(_ state: inout XState, _ intent: XIntent) -> Effect<XIntent>`. `reduce` is pure and
     synchronous; anything asynchronous is an `Effect` that sends another intent. Input that must
     keep its order uses `.immediate`.
2. If the feature needs something from outside (the Mac, the clock, the system), use an existing port
   in `PhoneCore/Ports/` (`MacControlling`, `ScreenControlling`, `MacAudio`, `MacPairing`,
   `PairingStoring`, `PictureInPicture`, `Sleep`) or add a small new protocol there.
3. Implement a new port in `iOSApp/Sources/Adapters/`. Requests to the Mac go in
   `MacConnection+Requests.swift`. Adapters translate; they don't decide.
4. Create the store in the composition root, `iOSApp/Sources/App/MacSession.swift`: a long-lived
   store as a property (like `dashboard` and `audio`), or a `makeX()` factory for a store that lives
   with its view.
5. Write the view in `iOSApp/Sources/Features/X/`. It reads `store.state` and calls
   `store.send(...)`. No rules, no adapter calls. User-facing text is Spanish source text.
   Floating controls use the helpers in `iOSApp/Sources/Shared/LiquidGlass.swift`.
6. Test the reducer in `Packages/RemoteKit/Tests/PhoneCoreTests/XTests.swift` with the fake Mac in
   `PhoneCoreTests/Fakes.swift`. Add a UI test in `iOSApp/UITests/` only for what a reducer test
   can't prove.

**Files.** `Packages/RemoteKit/Sources/PhoneCore/Features/X/`, `PhoneCore/Ports/` (if needed),
`iOSApp/Sources/Adapters/`, `iOSApp/Sources/App/MacSession.swift`, `iOSApp/Sources/Features/X/`,
`Packages/RemoteKit/Tests/PhoneCoreTests/`, `Localization/translations.json`.

**Checks.** C1 to C7.

**Done when.** The reducer is covered by unit tests; the view has no logic; the graph shows the new
files in the right layers; translations are complete; `scripts/test-all.sh ui` passes.

## Play 2: Add a Mac capability (hexagonal)

**When.** The agent needs to do or read something new on macOS.

**Steps.**

1. Declare a port in `Packages/RemoteKit/Sources/AgentCore/Ports/`: a small protocol named for what
   the core needs (`SystemReading`, `PowerControlling`, `TrashStoring`…), not for how it's done.
2. Put the rule in a use case in `AgentCore/Control/` (for example `StatusUseCase`, `TrashUseCase`),
   or pure logic in `AgentCore/Reports/`, `Pairing/` or `Actions/`. `AgentCore` imports only
   Foundation and RemoteKit; never name an adapter type here.
3. Implement the port in `MacAgent/Sources/Adapters/<System>/` with the real framework (IOKit,
   ScreenCaptureKit, CoreAudio, `Process`…). If the action changes the Mac (power, input), record it
   instead in test mode, as `PowerControl` does with `power.log`.
4. Wire it in `MacAgent/Sources/App/CompositionRoot.swift`, the only place that knows concrete types.
5. A new folder under `MacAgent/Sources/` or `AgentCore/` must map to a layer in
   `scripts/graph/layers.json`.
6. Test the use case in `Packages/RemoteKit/Tests/AgentCoreTests/` with a fake in `Fakes.swift`.
   If the iPhone can reach it, add an end-to-end test (Play 3).
7. If it needs a new macOS permission, add a usage description in `project.yml` (and its translations
   under `InfoPlist-Mac` in `translations.json`), and document it in the
   [Runbook](RUNBOOK.md#5-mac-agent).

**Files.** `AgentCore/Ports/`, `AgentCore/Control/` (or `Reports/`), `MacAgent/Sources/Adapters/`,
`MacAgent/Sources/App/CompositionRoot.swift`, `AgentCoreTests/`, possibly `scripts/graph/layers.json`
and `project.yml`.

**Checks.** C1 to C7.

**Done when.** The core depends only on the port; the adapter is thin; the use case is unit-tested
with a fake; test mode never touches the real Mac's state.

## Play 3: Add a control request between iPhone and Mac

**When.** The iPhone needs to ask the Mac for something new. Read rule 4 in [AGENTS.md](../AGENTS.md)
first: never a request that runs arbitrary commands.

**How the wire format works.** `ControlFrame`, `ControlRequest`, `ControlResponse` and `ControlEvent`
in `Packages/RemoteKit/Sources/RemoteKit/ControlProtocol.swift` use Swift's synthesized `Codable`, as
JSON on the data channel. Each enum case is keyed by its name, with associated values by label or as
`_0`, `_1`. For example: `{"request":{"id":7,"_1":{"status":{}}}}`.

**Backwards compatibility.**

- Add new cases; never rename or remove a case, an associated-value label or a model field.
- New fields in models (`MacStatus`, `ScreenInfo`…) are optional, so older peers can omit them. See
  `MacStatus.fileVault`: `nil` means "older agent, unknown".
- An older agent can't decode a new request. It drops the frame silently, and the iPhone's
  `ControlClient.request` fails with a timeout after 15 s. The iPhone must show a useful message in
  that case.
- An older iPhone drops unknown events the same way; an unknown response makes its request time out.

**Steps.**

1. Add the case to `ControlRequest` (and to `ControlResponse` or `ControlEvent` if needed), with a doc
   comment saying what it responds.
2. Route it in `AgentCore/Control/ControlDispatcher.swift` to exactly one use case. The dispatcher
   only routes. Requests that need the iPhone's session go in `performMedia`; the rest in `performMac`.
3. Implement it in the use case (Play 2), and on the iPhone in a `PhoneCore` port plus
   `iOSApp/Sources/Adapters/MacConnection+Requests.swift` (Play 1).
4. Tests:
   - Encoding round trip in `Packages/RemoteKit/Tests/RemoteKitTests/ControlProtocolCoverageTests.swift`.
   - Routing and authorization in `Packages/RemoteKit/Tests/AgentCoreTests/ControlDispatcherTests.swift`.
   - End to end against the real agent in test mode, in
     `Packages/RemoteKit/Tests/EndToEndTests/AgentEndToEndTests+<Area>.swift`, using
     `pairedPhone()` and `phone.request(...)`.
5. If the request touches pairing or signatures (`PairingInvite`, `EnvelopeVerifier`, the 6-digit
   code), stop and re-read rule 5 in AGENTS.md. Such changes need explicit tests and review.

**Files.** `ControlProtocol.swift`, `ControlDispatcher.swift`, a use case, a PhoneCore port and
feature, `MacConnection+Requests.swift`, the three test files above.

**Checks.** C1 to C7, with `scripts/test-all.sh e2e` passing.

**Done when.** The request is in the closed list, authorized on the Mac, tested at unit and
end-to-end level, and an old agent produces a clear error on the iPhone instead of a hang.

## Play 4: Add or update a language or translation

**When.** You added or changed user-facing text, or want a new language.

Spanish is the source language: the text in the code is the key. Literals in SwiftUI views are
picked up automatically; everything else goes through `L("…")`.

**Update translations.**

1. Write or change the Spanish text in the code.
2. Run `scripts/localization/update.py --extract`. It builds both apps, adds new keys to
   `Localization/translations.json`, removes unused ones, lists missing translations and writes the
   `.strings` files.
3. Fill every language for each new key in `translations.json` (`Localizable`; Info.plist texts are
   under `InfoPlist-iOS` and `InfoPlist-Mac`). English is mandatory: the script fails without it.
   A missing translation in another language falls back to English.
4. Run `scripts/localization/update.py` again (no build) to rewrite the `.strings` files, and commit
   them with `translations.json`.

**Add a language.**

1. Add a case to `AppLanguage` in `Packages/RemoteKit/Sources/RemoteKit/Localization.swift`, with its
   `nativeName`.
2. Add its code to `LANGUAGES` in `scripts/localization/update.py`.
3. Fill its column for every key in `translations.json`, then run the script. It creates the
   `.lproj` folders under `Localization/`, `iOSApp/Localization/` and `MacAgent/Localization/`.
4. Update the language list in [README.md](../README.md) and [USER-GUIDE.md](USER-GUIDE.md#languages).

**Files.** `Localization/translations.json`, the generated `*.lproj/*.strings`, and for a new
language `Localization.swift` and `update.py`.

**Checks.** C6, then C1 to C3. Run `scripts/test-all.sh unit` (it includes `LocalizationTests`).

**Done when.** The script reports no missing translations and `git status` shows the regenerated
`.strings` files staged. CI's "Translations are complete" step would pass.

## Play 5: Add a status card or a quick action

**Quick action (no code).** Quick actions are user configuration, not features. Add one to
`~/Library/Application Support/MacRemote/actions.json` as described in the
[User guide](USER-GUIDE.md#quick-actions). Don't add sample actions to `ActionCatalog.defaults`:
the project ships none on purpose.

**Status card or detail section.**

**When.** The iPhone should show a new kind of Mac information.

**Steps.**

1. On the wire: add a `MacTool` case in `ControlProtocol.swift` for a new detail view. If the card's
   summary needs a new figure, add an **optional** field to `MacStatus`. Follow Play 3 for
   compatibility.
2. On the Mac:
   - A report computed by the agent: a pure builder in `AgentCore/Reports/` (like `BatteryReport`),
     fed by measured facts from `SystemReading`; the adapter is in
     `MacAgent/Sources/Adapters/System/`. Route it in `AgentCore/Control/ToolsUseCase.swift`.
   - A fixed terminal command: add it to `BuiltInTools.definition` in
     `AgentCore/Actions/BuiltInTools.swift`. Never pass translated text into a shell command;
     localize the output afterwards as `localizeOutput` does.
3. On the iPhone: add the sheet in `PhoneCore/Features/Tools/ToolSheet.swift` (title, parts, note),
   the summary text in `PhoneCore/Features/Dashboard/StatusText.swift`, and the card in
   `iOSApp/Sources/Features/Dashboard/StatusGrid.swift`.
4. Tests: the report in `AgentCoreTests/ReportTests.swift`, the sheet and texts in
   `PhoneCoreTests/ToolsTests.swift` and `TextTests.swift`, and an end-to-end request in
   `AgentEndToEndTests+Status.swift`.

**Checks.** C1 to C7.

**Done when.** The card shows real data on a real Mac, degrades cleanly when a figure is missing,
and every text is translated.

## Play 6: Cut a release

**When.** `main` has changes worth shipping to users of forks and self-hosted installs.

**Steps.**

1. Make sure `main` is green in CI and run C5 and C7 locally.
2. Bump the version in `project.yml`: `MARKETING_VERSION` (semantic version, today `0.1.0`) and
   `CURRENT_PROJECT_VERSION` (build number, +1). Run `xcodegen generate`.
3. Write the release notes: user-visible changes, protocol changes and their compatibility,
   new permissions, and any manual step (for example "re-run the permissions assistant"). There is no
   `CHANGELOG.md` today: the notes go in the GitHub release.
4. Merge the version bump, then tag the merge commit: `git tag -a vX.Y.Z -m "vX.Y.Z"` and
   `git push origin vX.Y.Z`. Create the GitHub release from the tag with the notes.
5. Deploy in order, Worker first: `scripts/deploy.sh server`, `scripts/deploy.sh mac`,
   `scripts/deploy.sh iphone`.
6. Verify on real devices with [TESTING.md](../TESTING.md). Never skip these, because no automated
   test covers them:
   - Picture in Picture: open the screen view, go home; the screen floats. Return to the app; the
     view comes back. Close the floating window; the Mac's eye icon goes away.
   - Audio in the background: with AirPods, turn on «Oír el Mac» and lock the iPhone; you still hear
     the Mac. Turn on the microphone and record in Voice Memos on the Mac with «Mac Remote (iPhone)».
   - Pairing with confirm and reject, screen control over cellular data, restart with FileVault.
7. If something fails after deploying, roll back the Worker
   ([Runbook](RUNBOOK.md#worker-rollback)) and reinstall the previous tag's apps.

**Files.** `project.yml`, the GitHub release.

**Checks.** C1 to C7, plus the TESTING.md checklist.

**Done when.** The tag and release exist, the Worker is deployed and healthy (`/health` returns `ok`)
and the real-device checklist passed.

## Play 7: Respond to a security report

**When.** Someone reports a vulnerability through a private advisory, as asked in
[SECURITY.md](../SECURITY.md), or you find one yourself.

**Steps.**

1. Acknowledge the report in the advisory within the time SECURITY.md promises. Keep all discussion
   in the private advisory, never in public issues or PRs.
2. Reproduce it. Rate severity with CVSS in the advisory form, and identify the affected component:
   pairing or signatures (`RemoteKit`), the Worker, the agent, the app or the mic driver.
3. Fix it in the advisory's temporary private fork. Add a test that fails before the fix: unit for
   `RemoteKit`/`AgentCore`, `signaling/test/` for the Worker, end-to-end for agent behaviour.
4. Run C1 to C7 on the fix.
5. If the fix changes the wire format or invalidates existing pairings, say so in the advisory and
   plan the rollout (Worker first, Play 6).
6. Merge, cut a release (Play 6), then publish the advisory, request a CVE if warranted, and credit
   the reporter unless they asked not to be named.
7. If users must act (revoke devices, rotate keys, update), say exactly how, linking the
   [Runbook](RUNBOOK.md#recovery-procedures).

**Files.** Depends on the issue; always a regression test.

**Done when.** The fix is released, the advisory is published and users know what to do.

## Play 8: Onboard as a new contributor or fork

**When.** You're setting up the project for the first time, or running your own copy.

**Contributor (working on this repo).**

1. Read [AGENTS.md](../AGENTS.md), [ARCHITECTURE.md](architecture/ARCHITECTURE.md) and
   [CONTRIBUTING.md](../CONTRIBUTING.md).
2. Install Xcode 27, XcodeGen, Node.js, SwiftLint, SwiftFormat 0.62.1 and Periphery.
3. Follow the [Runbook first-time setup](RUNBOOK.md#first-time-setup) up to step 3, then run
   `scripts/test-all.sh` once to see everything green.
4. Query `docs/architecture/graph.json` to find your way around instead of reading the whole tree.

**Fork (your own installation under your name).**

1. Replace the identifier prefix `com.joseojalvo.macremote` everywhere it appears. With a free Apple
   account every bundle id must be unique. Today it is in:

   | File | What |
   |---|---|
   | `project.yml` | `bundleIdPrefix`, every `PRODUCT_BUNDLE_IDENTIFIER`, the URL type name |
   | `scripts/deploy.sh` | `AGENT_ID` and the iPhone app id it launches |
   | `scripts/test-all.sh` | The iPhone app id granted the microphone in the simulator |
   | `MacAgent/Sources/Adapters/Storage/Storage.swift` | Test-mode defaults suite |
   | `iOSApp/Sources/Adapters/Storage.swift` | Keychain service of the iPhone key |
   | Swift files with `Logger(subsystem:)` | Log subsystems (agent and app) |

   Find them all with `grep -rn "com.joseojalvo" --exclude-dir=build --exclude-dir=node_modules .`.
   Changing the Keychain service on an existing install creates a new iPhone key, so pair again.
2. Put your team in `Config/Local.xcconfig` (`DEVELOPMENT_TEAM`).
3. Deploy your own Worker (`scripts/deploy.sh server`). Optionally rename it in
   `signaling/wrangler.toml` (`name`). The script writes your `MACREMOTE_SERVER_HOST`.
4. For CI on your fork: the macOS jobs use `runs-on: xcode-27`; point them at a runner you have.
   For SonarCloud, change `sonar.organization` and `sonar.projectKey` in `sonar-project.properties`
   and add `SONAR_TOKEN`. Codecov uploads through GitHub OIDC and needs no token.
5. Update the badges in your README to your repository.

**Checks.** C1 to C3 after renaming, then C7.

**Done when.** Your agent and app install with your ids, pair through your Worker, and CI runs on
your fork.
