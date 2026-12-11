# Quality baseline and targets

Measured on 2026-12-11, before the architecture migration. Updated at the end of each phase.

| Metric | Baseline | Target |
|---|---:|---:|
| SwiftLint violations (errors) | 213 (17) | 0, `--strict` in CI |
| SwiftFormat | 54 of 56 files off-style | 0 |
| Layer violations (`scripts/graph/generate.py --check`) | n/a (no layers yet) | 0 |
| Largest type | `AgentStore` 627 lines, `DashboardView.swift` 989 lines | ≤ 300 per type, ≤ 500 per file |
| Coverage — shared core (unit) | 68.8 % | ≥ 80 % |
| Coverage — Mac agent (end-to-end + UI) | 47.5 % | ≥ 70 %, core ≥ 80 % (unit) |
| Coverage — iPhone app (UI tests) | 89.9 % | keep ≥ 85 %, core ≥ 80 % (unit) |
| Dead code (Periphery, Mac agent) | 5 findings | 0 |

How to measure:

```bash
swiftlint lint --quiet | wc -l
```

```bash
scripts/coverage.sh
```

```bash
COVERAGE=1 scripts/test-all.sh e2e ui
```

```bash
periphery scan
```
