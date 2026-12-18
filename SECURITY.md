# Security policy

Mac Remote gives an iPhone control of a Mac, so we take security reports seriously.

## Reporting a vulnerability

**Please don't report vulnerabilities in public issues, pull requests or discussions.**

Report privately through GitHub Security Advisories:

1. Go to the repository's **Security** tab → **Advisories** → **Report a vulnerability**
   ([direct link](https://github.com/jose-ojalvo/mac-remote/security/advisories/new)).
2. Describe the issue, the affected component and version or commit, how to reproduce it, and the
   impact you expect.

What to expect:

- An acknowledgement within 7 days.
- An assessment and, if confirmed, a plan within 30 days.
- A fix released before the advisory is published, and credit in the advisory unless you prefer
  otherwise.

This is a volunteer-maintained project, so these are goals, not guarantees. The full process the
maintainers follow is [Playbook → Play 7](docs/PLAYBOOK.md#play-7-respond-to-a-security-report).

## Supported versions

There are no tagged releases yet. Only the latest commit on `main` receives security fixes. Once
releases exist, the latest release and `main` are supported.

| Version | Supported |
|---|---|
| `main` (latest commit) | Yes |
| Anything older | No: update to `main` |

## Scope

In scope:

- Pairing and identity: `PairingInvite`, the 6-digit confirmation, device keys, signed envelopes
  (`Packages/RemoteKit/`).
- The signaling Worker (`signaling/`): room access control, authentication, rate limits.
- The Mac agent (`MacAgent/`, `AgentCore`): authorization of control requests, quick actions,
  clipboard, the closed-lid sudo rule, the virtual microphone installer.
- The iPhone app (`iOSApp/`, `PhoneCore`): key storage, the Face ID lock, link handling.
- The screen broadcast (`iOSBroadcast/`, `ScreenCaster`, `registerScreenCaster`): its key is shared
  with the app through a keychain group and may only send video to the Mac that registered it.
- The virtual microphone driver (`MicDriver/`).
- Build and CI scripts and workflows (`scripts/`, `.github/workflows/`).

Out of scope:

- Commands you put in your own `actions.json`: they run as your user by design.
- Attacks that need the Mac already unlocked in front of the attacker, or a jailbroken iPhone.
- Denial of service against your own Cloudflare account's limits.
- Vulnerabilities in third-party components (WebRTC, Cloudflare Workers, macOS, iOS): report them
  upstream. Tell us if Mac Remote uses them in an unsafe way.

## For users

If you suspect a paired device is compromised, remove it from the Mac's menu right away and follow
[Runbook → Recovery procedures](docs/RUNBOOK.md#recovery-procedures).
