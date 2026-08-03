# Security policy

QuotaBar reads credentials that other tools own. That makes it a higher-value
target than its size suggests, and it is why the credential-handling code is
deliberately small and easy to audit.

## Reporting a vulnerability

**Please do not open a public issue for a security problem.**

Use GitHub's private reporting — the *Security* tab → **Report a vulnerability**
— or email **biswajitbastia2@gmail.com** with `SECURITY` in the subject.

Please include what you can reproduce and what you think the impact is. You will
get an acknowledgement within 72 hours. If a fix is warranted I will credit you
in the release notes unless you would rather I did not.

## What counts

Anything that would let a token, log line, or file belonging to one of the CLIs
reach somewhere it should not. In particular:

- a credential reaching any host other than the one that issued it;
- a credential appearing in a log, a crash report, or an exported diagnostics
  file;
- a path that writes to, moves, or deletes another tool's files;
- an update that could be installed without a valid Sparkle signature.

## What the app promises

These are the invariants. A change that breaks one is a bug, not a feature:

| Invariant | Where it lives |
|---|---|
| The Claude token is sent only to `api.anthropic.com`, and nowhere else | `QuotaBar/Providers/ClaudeProvider.swift` |
| No token is ever written to disk or into a log | same |
| No OAuth refresh is performed — rotating a CLI's refresh token would log the user out of it | same |
| Other CLIs' files are opened read-only and never modified | `QuotaBar/Providers/`, `QuotaBar/Persistence/LegacyImporter.swift` |
| Diagnostics are built by inclusion, and redact tokens, emails and home paths | `QuotaBar/Services/DiagnosticsExporter.swift` |
| Nothing else leaves the machine — no telemetry, no analytics | the whole app |

Every one of those has tests. `DiagnosticsExporterTests` asserts that a report
built from deliberately leaky inputs contains no credential material, and
`UsageCoordinatorTests` asserts that no provider error string can carry one.

## Scope

The Sparkle update path, the release scripts, and anything under `QuotaBar/` are
in scope. `python-widget/` is the superseded SwiftBar implementation, kept only
as a reference; report issues there if you like, but it is not shipped.

## Supported versions

The latest released version. There are no long-term support branches.
