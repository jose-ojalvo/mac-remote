# Contributing

Thanks for helping. Bug reports, fixes, translations and features are all welcome.

## Workflow

1. For anything bigger than a small fix, open an issue first to agree on the approach.
2. Fork the repository and set it up: [Runbook → First-time setup](docs/RUNBOOK.md#first-time-setup)
   and [Playbook → Play 8](docs/PLAYBOOK.md#play-8-onboard-as-a-new-contributor-or-fork).
3. Create a branch from `main`.
4. Make the change following the matching play in the [Playbook](docs/PLAYBOOK.md).
5. Run the checks below, one at a time.
6. Open a pull request against `main` that says what changes and why, and how you tested it
   (including on real devices if you touched screen, audio, Picture in Picture or power).

Security issues go through [SECURITY.md](SECURITY.md), not pull requests.

## Checks

```bash
swiftlint lint --strict
swiftformat --lint .
scripts/graph/generate.py --check
MIN_COVERAGE=80 scripts/coverage.sh
scripts/periphery.sh
scripts/localization/update.py --extract
scripts/test-all.sh
```

CI runs the first four, both app builds, the signaling server tests and a translation check on every
pull request. The end-to-end and UI suites need a real Mac session, so run `scripts/test-all.sh`
locally before opening the PR.

## Conventions

- Architecture: hexagonal on the Mac, MVI on the iPhone, a pure shared core. The rules are in
  [AGENTS.md](AGENTS.md) and [ARCHITECTURE.md](docs/architecture/ARCHITECTURE.md); they apply to
  human contributors too.
- Code, comments, commit messages and docs are in English. User-facing text in the code is Spanish
  source text, translated through `Localization/translations.json`.
- Stay within the SwiftLint budgets. If a type grows too large, split it; don't raise the limit.
- Every behaviour change comes with tests at the cheapest level that proves it.
- Changes to pairing, signatures or the control protocol need tests that cover them and a note on
  wire compatibility.
- Commit messages: a short imperative subject line, for example "Picture in Picture follows the
  screen video".

By contributing you agree that your contribution is licensed under the [MIT License](LICENSE).
