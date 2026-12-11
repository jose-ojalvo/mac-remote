# Guide for AI coding agents

Read this before changing code. It is short on purpose; the details are in
[`docs/architecture/ARCHITECTURE.md`](docs/architecture/ARCHITECTURE.md), and step-by-step procedures
for each kind of change are in [`docs/PLAYBOOK.md`](docs/PLAYBOOK.md).

## Orient yourself

- **Code map**: `docs/architecture/graph.json` lists every file with its module, layer, the types it
  declares and the types it uses (`edges`). Query it instead of reading the whole tree, e.g. "who
  uses `PeerLink`?" → edges where `type == "PeerLink"`. Regenerate it after your change:
  `scripts/graph/generate.py`.
- **Architecture**: hexagonal on the Mac (core + ports + adapters), MVI on the iPhone, a pure
  shared core in `RemoteKit`. Dependencies point inwards only.

## Rules

1. Put code in its layer. Domain and application code never import UI or OS frameworks; adapters
   implement ports; views only render state and send intents.
2. Keep types and functions within the SwiftLint budgets (`.swiftlint.yml`). If a change would
   exceed them, split the type — don't raise the limit.
3. All user-facing text is Spanish source text: literals in SwiftUI views, `L("…")` everywhere else.
   Then run `scripts/localization/update.py --extract` and fill in every language in
   `Localization/translations.json`.
4. The iPhone may only request operations from the closed `ControlRequest` list, and every request
   is authorized on the Mac. Never add a request that runs arbitrary commands.
5. Never weaken pairing or signatures (`PairingInvite`, `EnvelopeVerifier`, the 6-digit confirmation).
6. Every behaviour change comes with tests at the cheapest level that proves it: domain unit test >
   end-to-end against the agent > UI test.

## Before you finish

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
scripts/test-all.sh
```

The machine this project is developed on has 16 GB of RAM: run one build or test suite at a time.
