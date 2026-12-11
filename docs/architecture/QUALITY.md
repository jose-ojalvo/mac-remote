# Quality baseline and targets

Baseline measured on 2026-12-11, before the architecture migration. "Now" measured on 2026-12-11
at the end of phase 5 (all gates on, blocking in CI).

| Metric | Baseline | Target | Now |
|---|---:|---:|---:|
| SwiftLint violations, `--strict` | 213 (17 errors) | 0, `--strict` in CI | 0 (blocking in CI) |
| SwiftFormat | 54 of 56 files off-style | 0 | 0 of 151 files |
| Layer violations (`scripts/graph/generate.py --check`) | n/a (no layers yet) | 0 | 0 |
| Largest type | `AgentStore` 627 lines | ≤ 300 per type | `ScreenStreamer` 220 lines (production); `ControlDispatcherTests` 265 (tests) |
| Largest file | `DashboardView.swift` 989 lines | ≤ 500 per file | `ScreenStreamer.swift` 380 lines |
| Coverage — RemoteKit (unit) | 68.8 % (RemoteKit + RemoteKitRTC) | ≥ 80 % | 97.6 % |
| Coverage — RemoteKitRTC (unit) | (included above) | ≥ 80 % | 95.2 % |
| Coverage — AgentCore, Mac agent core (unit) | n/a (no core yet) | ≥ 80 % | 99.0 % |
| Coverage — PhoneCore, iPhone core (unit) | n/a (no core yet) | ≥ 80 % | 99.0 % |
| Coverage — whole package (unit, `scripts/coverage.sh`) | 68.8 % | ≥ 80 %, enforced in CI | 98.0 % |
| Coverage — Mac agent adapters and UI (end-to-end + UI) | 47.5 % (core included) | ≥ 40 % (was 70 % while the logic lived here; adapters drive real hardware that test mode can't reach) | 42.4 % |
| Coverage — iPhone app (UI tests) | 89.9 % | keep ≥ 85 % | 90.0 % |
| Dead code (Periphery, both apps in one scan) | 5 findings (Mac agent only) | 0 | 0 |

The Mac agent's end-to-end + UI coverage now only counts `MacAgent/` (the logic moved to AgentCore,
covered by unit tests): what's left uncovered is mostly macOS-only paths the test mode can't drive
(ScreenCaptureKit, CoreAudio devices, privileged helpers).

How to measure:

```bash
swiftlint lint --strict
```

```bash
swiftformat --lint .
```

```bash
scripts/graph/generate.py --check
```

```bash
MIN_COVERAGE=80 scripts/coverage.sh
```

```bash
COVERAGE=1 scripts/test-all.sh e2e ui
```

```bash
scripts/periphery.sh
```
