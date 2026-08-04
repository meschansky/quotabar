# Continuity Mode Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let a QuotaBar user preview and copy a local, privacy-conscious handoff from a recent Claude Code or Codex session to a different provider when the current provider is likely to run out.

**Architecture:** Add a bounded transcript-tail reader behind provider-specific `HandoffSessionSource` adapters, a read-only Git evidence probe, and pure engines that choose a capacity-safe target and build deterministic Markdown. A `ContinuityCoordinator` owns all sensitive in-memory state and exposes a pure presentation to a new dashboard page and menu-bar warning card. Clipboard and Terminal actions sit behind injected AppKit seams; nothing sends a prompt, runs an AI CLI, changes a repository, or persists conversation text.

**Tech Stack:** Swift 6, SwiftUI, AppKit, Foundation `Process`, CryptoKit SHA-256, XcodeGen, XCTest, existing QuotaBar domain/advisor/palette patterns; macOS 13+; no third-party dependency.

## Global Constraints

- Work from the current repository only after its existing dashboard/redesign changes have been committed or otherwise resolved by their owner. Never discard them.
- At plan-writing time `main` is ahead of `origin/main` and dirty. Before implementation, run `git status --short --branch`, preserve every listed path, and create an isolated worktree/branch such as `continuity-mode` using the `superpowers:using-git-worktrees` skill.
- Never run `git reset`, `git restore`, `git checkout --`, `git clean`, or a rebase to simplify the worktree.
- Swift 6 strict concurrency, macOS 13.0, bundle ID `app.quotabar.QuotaBar`, and the existing XcodeGen project remain unchanged.
- Transcript-text access has its own explicit opt-in, default **off**. Do not reuse `sessionEvidenceEnabled`; consent to tool-name aggregation is not consent to retain message excerpts for a handoff preview.
- With Continuity Mode off, do not enumerate `~/.claude/projects` for this feature and do not open Codex conversation records beyond the existing quota parser's behavior.
- V1 extracts message text only from Claude Code and Codex. Grok and Gemini can appear as targets only when existing advisor evidence permits; Gemini's approximate quota can never become the definitive target.
- Read only the newest 20 candidate transcript files per source and at most the last 524,288 bytes of each file. Discard a leading partial JSONL record.
- A manual handoff may use a session modified within 24 hours. A proactive suggestion requires a session modified within 15 minutes.
- Retain at most 4,000 Unicode characters from the latest user text and 4,000 from the latest assistant prose. Never extract tool inputs, tool outputs, command output, environment values, credentials, source-file contents, or full diffs.
- Handoff text, transcript paths, project paths, Git evidence, and risk findings live in the coordinator's private memory only. Published UI state carries redacted session summaries. Never put sensitive fields in SQLite, `UserDefaults`, logs, analytics, crash reports, or diagnostics.
- Any identifier persisted for notification debounce is a one-way SHA-256 fingerprint. It must not contain a vendor session ID, provider ID, transcript path, project path, branch, or message text in plaintext.
- The user must see and be able to edit the complete handoff before copying it. Never send it automatically.
- Do not write a handoff file into the repository. V1 copies text to the clipboard only.
- Do not use AppleScript, Accessibility automation, shell interpolation, or simulated keystrokes. “Open Terminal” may launch Terminal.app, but it must not execute the copied command.
- Git evidence is collected with `/usr/bin/git` plus an argument array, never `/bin/sh -c`. Each command has a 3-second deadline and 32 KiB output ceiling.
- Target ranking is about available capacity only. Copy must never claim that one model is smarter, faster, cheaper, or better for the task.
- Do not alter existing forecast, task-planner, subscription, or Context Ledger maths.
- Preserve existing `Palette`, `DashboardCard`, presentation-model, fixture, accessibility, reduced-motion, and keyboard-focus patterns.
- Add no network request and no third-party package.
- Every task follows RED → focused GREEN → full `QuotaBarTests` gate → review → commit. Stage only the task's files and never stage unrelated work.

## Current Worktree Preservation List

The following paths were already modified or untracked when this plan was written. Treat this as a minimum, not an exhaustive future list; the live `git status` at execution time is authoritative.

```text
NativeApp/QuotaBar/Advisor/SubscriptionEngine.swift
NativeApp/QuotaBar/App/QuotaBarApp.swift
NativeApp/QuotaBar/Features/Dashboard/DashboardPresentation.swift
NativeApp/QuotaBar/Features/Dashboard/DashboardView.swift
NativeApp/QuotaBar/Features/Dashboard/OverviewPresentation.swift
NativeApp/QuotaBar/Features/Dashboard/OverviewView.swift
NativeApp/QuotaBar/Features/Dashboard/SubscriptionReportView.swift
NativeApp/QuotaBar/Features/Dashboard/TodayPlanCard.swift
NativeApp/QuotaBar/Features/Planner/TaskPlannerView.swift
NativeApp/QuotaBarTests/Context/DocumentationTests.swift
NativeApp/QuotaBarTests/Features/DashboardViewTests.swift
NativeApp/QuotaBarTests/Features/OverviewPresentationTests.swift
NativeApp/QuotaBarTests/Features/SubscriptionTablePresentationTests.swift
NativeApp/QuotaBarTests/Features/V2SnapshotScratch.swift
README.md
docs/superpowers/specs/2026-08-03-quotabar-redesign-handoff.md
docs/superpowers/specs/redesign-prototype/
```

## Product Contract

The feature has five user-visible states:

1. **Off:** explain exactly what would be read and offer “Enable Continuity Mode.”
2. **No recent work:** enabled, but no parseable Claude/Codex session within 24 hours; no false suggestion.
3. **Ready:** a recent session and at least one capacity-safe target exist; a manual handoff can be prepared.
4. **At risk:** a session is active within 15 minutes, its source provider is unsafe or cannot fit a typical feature, and a measured non-approximate target can; show the proactive card.
5. **Preview:** show editable objective/state excerpts, read-only workspace evidence, risk warnings, exact target rationale, and explicit copy/open actions.

The primary copy is:

```text
Claude may run out before this work is finished.
Codex has room for a typical feature. Prepare a handoff without re-explaining the project.
```

When exact time-to-empty exists, use:

```text
Claude may run out in about 24 minutes.
Codex has about 7.8 hours available. Prepare a handoff without re-explaining the project.
```

Never say “will run out,” “Codex is best,” or “Codex can finish it.” Forecasts and task readiness are evidence, not guarantees.

## File Map

### New production files

- `NativeApp/QuotaBar/Continuity/ContinuityModels.swift` — Sendable domain types, limits, state, risks, and source protocol.
- `NativeApp/QuotaBar/Continuity/TranscriptTailReader.swift` — bounded regular-file tail reading and complete-line extraction.
- `NativeApp/QuotaBar/Continuity/ClaudeHandoffSessionSource.swift` — Claude JSONL parsing only.
- `NativeApp/QuotaBar/Continuity/CodexHandoffSessionSource.swift` — Codex rollout JSONL parsing only.
- `NativeApp/QuotaBar/Continuity/GitWorkspaceProbe.swift` — four bounded read-only Git commands behind an injected runner.
- `NativeApp/QuotaBar/Continuity/HandoffRiskScanner.swift` — conservative warning detection; never claims content is safe.
- `NativeApp/QuotaBar/Continuity/HandoffPackBuilder.swift` — deterministic Markdown and launch-command generation.
- `NativeApp/QuotaBar/Continuity/ContinuitySuggestionEngine.swift` — pure source-risk and target-capacity decision.
- `NativeApp/QuotaBar/Continuity/ContinuityCoordinator.swift` — opt-in scans, in-memory state, preview lifecycle, and refresh orchestration.
- `NativeApp/QuotaBar/Continuity/HandoffActionService.swift` — pasteboard and Terminal seams.
- `NativeApp/QuotaBar/Features/Continuity/ContinuityPresentation.swift` — all display copy and accessibility strings.
- `NativeApp/QuotaBar/Features/Continuity/ContinuityView.swift` — dashboard page and preview editor.
- `NativeApp/QuotaBar/Features/Continuity/ContinuityCard.swift` — compact proactive menu-bar card.
- `NativeApp/QuotaBar/Services/ContinuityNotificationPlanning.swift` — pure one-per-session notification planning.

### Existing production files to modify

- `NativeApp/QuotaBar/Persistence/SettingsStore.swift` — consent, proactive-alert preference, and non-sensitive alert memory.
- `NativeApp/QuotaBar/App/AppEnvironment.swift` — construct and refresh `ContinuityCoordinator`; clear on opt-out.
- `NativeApp/QuotaBar/App/QuotaBarApp.swift` — inject coordinator into menu-bar, dashboard, and Settings roots.
- `NativeApp/QuotaBar/Features/Dashboard/DashboardNavigation.swift` — `.continuity` destination.
- `NativeApp/QuotaBar/Features/Dashboard/DashboardView.swift` — Continuity rail row and route.
- `NativeApp/QuotaBar/Features/MenuBar/MenuBarView.swift` — optional proactive card and callback.
- `NativeApp/QuotaBar/Features/Settings/SettingsControls.swift` — Continuity settings pane.
- `NativeApp/QuotaBar/Features/Settings/SettingsView.swift` — purpose-specific opt-in and warning toggle.
- `NativeApp/QuotaBar/Services/NotificationService.swift` — accept Continuity alert kind and suppress the old duplicate switch suggestion when Continuity is active.
- `NativeApp/QuotaBar/App/UIFixture.swift` — safe, synthetic ready/at-risk/no-session states.
- `NativeApp/QuotaBar/Services/DiagnosticsExporter.swift` — at most export booleans/counts; add no sensitive field.
- `README.md`, `docs/privacy.md`, `docs/trust.md`, `docs/support.md`, `website/index.html` — truthful product and privacy copy.

### New test files and fixtures

- `NativeApp/QuotaBarTests/Continuity/TranscriptTailReaderTests.swift`
- `NativeApp/QuotaBarTests/Continuity/ClaudeHandoffSessionSourceTests.swift`
- `NativeApp/QuotaBarTests/Continuity/CodexHandoffSessionSourceTests.swift`
- `NativeApp/QuotaBarTests/Continuity/GitWorkspaceProbeTests.swift`
- `NativeApp/QuotaBarTests/Continuity/HandoffRiskScannerTests.swift`
- `NativeApp/QuotaBarTests/Continuity/HandoffPackBuilderTests.swift`
- `NativeApp/QuotaBarTests/Continuity/ContinuitySuggestionEngineTests.swift`
- `NativeApp/QuotaBarTests/Continuity/ContinuityCoordinatorTests.swift`
- `NativeApp/QuotaBarTests/Continuity/HandoffActionServiceTests.swift`
- `NativeApp/QuotaBarTests/Features/ContinuityPresentationTests.swift`
- `NativeApp/QuotaBarTests/Features/ContinuityViewTests.swift`
- `NativeApp/QuotaBarTests/Services/ContinuityNotificationPlanningTests.swift`
- `NativeApp/QuotaBarTests/Fixtures/continuity-home/.claude/projects/-tmp-fixture-project/claude-session.jsonl`
- `NativeApp/QuotaBarTests/Fixtures/continuity-home/.codex/sessions/2026/08/04/rollout-fixture.jsonl`
- `NativeApp/QuotaBarTests/Fixtures/continuity-home/tmp/fixture-project/AGENTS.md`

## Gate Commands

Run after every task. Run `xcodegen generate` whenever files were added or removed.

```bash
cd NativeApp
xcodegen generate
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' \
  -only-testing:QuotaBarTests CODE_SIGNING_ALLOWED=NO
```

Before every commit:

```bash
git status --short
git var GIT_AUTHOR_IDENT
git diff --cached --check
git diff --cached --name-only
```

Expected identity for this GitHub repository:

```text
bbastia <biswajitbastia2@gmail.com>
```

No commit may contain AI attribution or a `Co-Authored-By` trailer.

---

### Task 1: Pure Continuity domain and target suggestion

**Files:**
- Create: `NativeApp/QuotaBar/Continuity/ContinuityModels.swift`
- Create: `NativeApp/QuotaBar/Continuity/ContinuitySuggestionEngine.swift`
- Create: `NativeApp/QuotaBarTests/Continuity/ContinuitySuggestionEngineTests.swift`

**Interfaces:**
- Consumes: existing `ProviderID`, `UsageForecast`, `ForecastState`, `AdvisorSummary`, `RankedProvider`, `TaskSize.feature`, and `ConnectionState`.
- Produces: `HandoffSession`, `HandoffSessionSummary`, `WorkspaceEvidence`, `ContinuitySuggestion`, `ContinuityState`, `ContinuityAlertMemory`, `ContinuityFingerprint`, `HandoffSessionSource`, and `ContinuitySuggestionEngine.suggest(...)` used by every later task.

- [ ] **Step 1: Write the failing suggestion tests**

Use fixed dates and explicit advisor data. Cover: recent unsafe Claude → measured Codex; source session older than 15 minutes; source safe; target disconnected; target disabled; target approximate; target readiness unknown; same-provider target; no sessions; newest eligible session wins; exact 15-minute boundary; stable result across repeated calls. Also assert fingerprints are deterministic, 64 lowercase hexadecimal characters, and contain none of their provider/path/session inputs in plaintext.

```swift
func testRecentUnsafeClaudeSuggestsMeasuredReadyCodex() throws {
    let session = HandoffSessionSummary(
        id: ContinuityFingerprint.make(["claude-1"]), provider: .claude,
        projectName: "project", modifiedAt: now.addingTimeInterval(-60),
        hasUserText: true, hasAssistantText: true)
    var advisor = AdvisorSummary()
    advisor.taskSizes = [.quickFix: 0.5, .feature: 2, .longRun: 5]
    advisor.readiness = [
        .claude: [.feature: .notReady],
        .codex: [.feature: .ready],
    ]
    advisor.ranked = [
        RankedProvider(provider: .codex, capacityHours: 7.8,
                       approximate: false, estimated: false),
    ]

    let result = ContinuitySuggestionEngine().suggest(
        sessions: [session], forecasts: [:], advisor: advisor,
        enabledProviders: [.claude, .codex],
        connectionStates: [.claude: .connected, .codex: .connected], now: now)

    XCTAssertEqual(result?.source, .claude)
    XCTAssertEqual(result?.target, .codex)
    XCTAssertEqual(result?.sessionID, session.id)
    XCTAssertEqual(result?.reason, .cannotFitTypicalFeature)
    XCTAssertEqual(result?.targetCapacityHours, 7.8)
}
```

- [ ] **Step 2: Run the focused test and verify RED**

```bash
cd NativeApp
xcodegen generate
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' \
  -only-testing:QuotaBarTests/ContinuitySuggestionEngineTests \
  CODE_SIGNING_ALLOWED=NO
```

Expected: compile failure because Continuity types do not exist.

- [ ] **Step 3: Add the exact domain types and constants**

```swift
import CryptoKit
import Foundation

enum ContinuityLimits {
    static let manualSessionHorizon: TimeInterval = 24 * 3_600
    static let proactiveSessionRecency: TimeInterval = 15 * 60
    static let candidateFilesPerSource = 20
    static let transcriptTailBytes = 512 * 1_024
    static let excerptCharacters = 4_000
    static let maximumPackCharacters = 12_000
    static let gitOutputBytes = 32 * 1_024
    static let commandTimeout: TimeInterval = 3
}

struct HandoffSession: Equatable, Identifiable, Sendable {
    let id: String
    let provider: ProviderID
    let transcriptURL: URL
    let projectURL: URL
    let modifiedAt: Date
    let latestUserText: String?
    let latestAssistantText: String?
}

/// Safe to publish to SwiftUI. The coordinator keeps the corresponding full
/// HandoffSession in a private dictionary keyed by this opaque fingerprint.
struct HandoffSessionSummary: Equatable, Identifiable, Sendable {
    let id: String
    let provider: ProviderID
    let projectName: String
    let modifiedAt: Date
    let hasUserText: Bool
    let hasAssistantText: Bool
}

struct WorkspaceEvidence: Equatable, Sendable {
    let branch: String?
    let statusLines: [String]
    let diffStat: String?
    let lastCommitSubject: String?
    let unavailableReason: String?
}

enum ContinuityReason: Equatable, Sendable {
    case forecastRunningOut(emptyIn: TimeInterval?, leadTime: TimeInterval?)
    case cannotFitTypicalFeature
}

struct ContinuitySuggestion: Equatable, Sendable {
    let sessionID: String
    let source: ProviderID
    let target: ProviderID
    let targetCapacityHours: Double
    let targetRateEstimated: Bool
    let reason: ContinuityReason
    var id: String { ContinuityFingerprint.make([sessionID, target.rawValue]) }
}

/// The only Continuity state allowed to survive a relaunch. It contains no
/// transcript, project, provider, Git, or handoff content.
struct ContinuityAlertMemory: Codable, Equatable, Sendable {
    var lastSuggestionID: String?
    var lastDeliveredAt: Date?
}

enum ContinuityState: Equatable, Sendable {
    case disabled
    case scanning
    case noRecentSession
    case ready(sessions: [HandoffSessionSummary], suggestion: ContinuitySuggestion?)
    case failed(message: String)
}

protocol HandoffSessionSource: Sendable {
    var provider: ProviderID { get }
    func recentSessions(home: URL, since: Date) async -> [HandoffSession]
}

enum ContinuityFingerprint {
    static func make(_ parts: [String]) -> String {
        let data = Data(parts.joined(separator: "\u{1F}").utf8)
        return SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }.joined()
    }
}
```

- [ ] **Step 4: Implement the pure decision rules**

`ContinuitySuggestionEngine` must:

1. accept `[HandoffSessionSummary]` and keep summaries within `proactiveSessionRecency` using `now.timeIntervalSince(modifiedAt)` in `0...900`;
2. require the source provider to be enabled and connected;
3. classify risk when a non-approximate source forecast is `.unsafe`, otherwise when feature readiness is `.notReady`;
4. walk `advisor.ranked` in its existing order;
5. exclude source, disabled, disconnected, approximate, and non-`.ready` targets;
6. allow `estimated == true` only when quota itself is authoritative (`approximate == false`) and disclose it in the result;
7. return nil rather than guess if any required evidence is absent.

- [ ] **Step 5: Run focused and full gates**

Expected: all boundary and ranking tests pass, followed by the full `QuotaBarTests` gate.

- [ ] **Step 6: Commit only Task 1 files**

```bash
git add NativeApp/QuotaBar/Continuity/ContinuityModels.swift \
  NativeApp/QuotaBar/Continuity/ContinuitySuggestionEngine.swift \
  NativeApp/QuotaBarTests/Continuity/ContinuitySuggestionEngineTests.swift
git commit -m "feat(continuity): add capacity-safe handoff decisions"
```

---

### Task 2: Bounded Claude and Codex session extraction

**Files:**
- Create: `NativeApp/QuotaBar/Continuity/TranscriptTailReader.swift`
- Create: `NativeApp/QuotaBar/Continuity/ClaudeHandoffSessionSource.swift`
- Create: `NativeApp/QuotaBar/Continuity/CodexHandoffSessionSource.swift`
- Create: `NativeApp/QuotaBarTests/Continuity/TranscriptTailReaderTests.swift`
- Create: `NativeApp/QuotaBarTests/Continuity/ClaudeHandoffSessionSourceTests.swift`
- Create: `NativeApp/QuotaBarTests/Continuity/CodexHandoffSessionSourceTests.swift`
- Create: synthetic fixture files under `NativeApp/QuotaBarTests/Fixtures/continuity-home/`

**Interfaces:**
- Consumes: `HandoffSessionSource`, `HandoffSession`, and `ContinuityLimits` from Task 1.
- Produces: `TranscriptTailReader.completeLines(at:maximumBytes:)`, `ClaudeHandoffSessionSource`, and `CodexHandoffSessionSource` for the coordinator.

- [ ] **Step 1: Write tail-reader RED tests**

Cover: absent file; directory instead of file; symlink skipped; file smaller than limit; file larger than limit; leading partial record discarded; trailing complete record kept; incomplete final record discarded; invalid UTF-8 replaced; byte ceiling enforced.

```swift
func testAClippedLeadingJSONLineIsDiscarded() throws {
    let url = try fixtureFile(String(repeating: "x", count: 64)
        + "\n{\"type\":\"user\"}\n")
    let lines = TranscriptTailReader.completeLines(at: url, maximumBytes: 32)
    XCTAssertEqual(lines, [#"{"type":"user"}"#])
}
```

- [ ] **Step 2: Write Claude-source RED tests**

Synthetic Claude records must include `cwd`, `timestamp`, and `message.content` text blocks. Assert newest user and assistant text, project path, modification date, ID stability, character cap, tool input/output exclusion, malformed-line tolerance, missing/non-directory project rejection, 20-file ceiling, and 24-hour filtering.

```json
{"type":"user","timestamp":"2026-08-04T08:00:00Z","cwd":"/tmp/fixture-project","sessionId":"claude-fixture","message":{"content":[{"type":"text","text":"Finish the parser"}]}}
{"type":"assistant","timestamp":"2026-08-04T08:02:00Z","cwd":"/tmp/fixture-project","sessionId":"claude-fixture","message":{"content":[{"type":"text","text":"The domain tests pass."},{"type":"tool_use","name":"Bash","input":{"command":"SECRET=do-not-retain"}}]}}
```

- [ ] **Step 3: Write Codex-source RED tests**

Use the actual rollout envelope QuotaBar already expects: `turn_context` supplies `cwd`; `response_item` message payloads supply user `input_text` and assistant `output_text`. Assert the same safety and bound cases as Claude.

```json
{"timestamp":"2026-08-04T08:00:00Z","type":"turn_context","payload":{"cwd":"/tmp/fixture-project"}}
{"timestamp":"2026-08-04T08:01:00Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Finish the parser"}]}}
{"timestamp":"2026-08-04T08:02:00Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"The domain tests pass."}]}}
```

- [ ] **Step 4: Run all three focused suites and verify RED**

Expected: compile failures for the missing reader and sources.

- [ ] **Step 5: Implement the bounded reader**

Use `URLResourceValues` to require `isRegularFile == true` and `isSymbolicLink != true`. Seek to `max(0, fileSize - maximumBytes)`, read at most the ceiling, discard the first record when the read started after byte zero, and discard bytes after the final newline. Never call `Data(contentsOf:)` on a whole transcript.

- [ ] **Step 6: Implement provider parsers with shared extraction helpers**

Rules:

- Enumerate only `.jsonl` files under the provider's documented root.
- Sort by content modification date descending before applying `.prefix(20)`.
- Parse tail lines from oldest to newest so the final matching user/assistant text wins.
- Accept only text blocks for the expected role. Ignore every tool, reasoning, metadata, and command-output shape.
- Trim whitespace and cap with `String(text.prefix(4_000))`.
- Require `projectURL` to exist and be a directory.
- Compute every public session ID with `ContinuityFingerprint.make(...)`. Feed it the provider, vendor session ID when present, standardized transcript path, and modification-time string; never expose or persist those raw inputs.
- Return an empty list on missing roots or parse drift; never throw a user transcript error into app launch.

- [ ] **Step 7: Run focused and full gates**

Expected: fixture-only tests pass; no test reads the real home directory.

- [ ] **Step 8: Commit only Task 2 files**

```bash
git add NativeApp/QuotaBar/Continuity/TranscriptTailReader.swift \
  NativeApp/QuotaBar/Continuity/ClaudeHandoffSessionSource.swift \
  NativeApp/QuotaBar/Continuity/CodexHandoffSessionSource.swift \
  NativeApp/QuotaBarTests/Continuity/TranscriptTailReaderTests.swift \
  NativeApp/QuotaBarTests/Continuity/ClaudeHandoffSessionSourceTests.swift \
  NativeApp/QuotaBarTests/Continuity/CodexHandoffSessionSourceTests.swift \
  NativeApp/QuotaBarTests/Fixtures/continuity-home
git commit -m "feat(continuity): read recent sessions within strict bounds"
```

---

### Task 3: Read-only workspace evidence, risk warnings, and deterministic handoff

**Files:**
- Create: `NativeApp/QuotaBar/Continuity/GitWorkspaceProbe.swift`
- Create: `NativeApp/QuotaBar/Continuity/HandoffRiskScanner.swift`
- Create: `NativeApp/QuotaBar/Continuity/HandoffPackBuilder.swift`
- Create: `NativeApp/QuotaBarTests/Continuity/GitWorkspaceProbeTests.swift`
- Create: `NativeApp/QuotaBarTests/Continuity/HandoffRiskScannerTests.swift`
- Create: `NativeApp/QuotaBarTests/Continuity/HandoffPackBuilderTests.swift`

**Interfaces:**
- Consumes: `HandoffSession`, `WorkspaceEvidence`, and `ContinuitySuggestion`.
- Produces: `GitWorkspaceProbing.evidence(for:)`, `HandoffRiskScanner.scan(_:)`, `HandoffPack`, `HandoffDraft`, and `HandoffPackBuilder.build(...)`.

- [ ] **Step 1: Write Git-probe RED tests with an injected runner**

```swift
protocol GitCommandRunning: Sendable {
    func run(arguments: [String], in directory: URL,
             timeout: TimeInterval, maximumBytes: Int) async -> GitCommandResult
}

struct GitCommandResult: Equatable, Sendable {
    let exitCode: Int32
    let stdout: String
    let timedOut: Bool
    let truncated: Bool
}
```

Assert the runner receives exactly these argument arrays, each with the project URL as working directory:

```swift
["rev-parse", "--abbrev-ref", "HEAD"]
["status", "--short", "--untracked-files=normal"]
["diff", "--stat", "--", "."]
["log", "-1", "--pretty=%s"]
```

Cover non-Git directory, timeout, truncated status, detached HEAD, empty repository, and partial success. No failure should blank evidence that did succeed.

- [ ] **Step 2: Write risk-scanner RED tests**

Define warnings, not redaction guarantees:

```swift
enum HandoffRisk: String, Equatable, Sendable, CaseIterable {
    case possibleAPIKey
    case possibleBearerToken
    case possiblePrivateKey
    case possibleEnvironmentSecret
    case credentialPath
}
```

Test `sk-...`, `Bearer ...`, `-----BEGIN ... PRIVATE KEY-----`, assignments such as `OPENAI_API_KEY=...`, and `.credentials.json`. Also test ordinary source identifiers do not trigger. The preview must say “Review carefully; pattern checks cannot prove content is safe.”

- [ ] **Step 3: Write builder RED tests for exact Markdown**

```swift
struct HandoffDraft: Equatable, Sendable {
    var objective: String
    var previousState: String
    var userNotes: String
}

struct HandoffPack: Equatable, Sendable {
    let source: ProviderID
    let target: ProviderID
    let projectURL: URL
    let generatedAt: Date
    let markdown: String
    let risks: [HandoffRisk]
    let launchCommand: String
}
```

Expected section order:

```markdown
# Continue this task

## Safety first
- Work in the existing repository and read its nearest instruction files.
- Preserve all uncommitted and untracked work. Do not reset, restore, clean, or overwrite it.
- Verify the current state before editing; continue from it instead of restarting.

## Objective
Finish the parser.

## Previous assistant state
The domain tests pass.

## Workspace evidence
- Project: /tmp/fixture-project
- Branch: continuity-mode
- Last commit: feat: add parser domain
- Working tree:
  - M NativeApp/QuotaBar/Parser.swift

## User notes
Keep the public API stable.

## Capacity context
QuotaBar suggested moving from Claude to Codex because Claude may not have room for a typical feature; Codex has about 7.8 hours available. This is a capacity estimate, not a model-quality judgment or a guarantee of completion.

## First action
Inspect the repository instructions and current diff, confirm what is already complete, then continue the remaining work and run the relevant tests.
```

Test missing branch, clean tree, unavailable Git, empty excerpts, multiline notes, 12,000-character final cap, stable output, and the absence of banned claims: `best model`, `smarter`, `faster model`, `will finish`, `guaranteed`.

- [ ] **Step 4: Run focused suites and verify RED**

Expected: missing Git probe, risk scanner, and builder.

- [ ] **Step 5: Implement `/usr/bin/git` runner without a shell**

Use `Process.executableURL = URL(fileURLWithPath: "/usr/bin/git")`, set `arguments` directly, set `currentDirectoryURL`, use separate stdout/stderr pipes, enforce the deadline, and terminate on timeout. Bound retained stdout to 32 KiB and mark truncation. Never include stderr in the handoff because it can contain paths or environment details.

- [ ] **Step 6: Implement warnings and Markdown building**

Do not mutate or silently redact the user's excerpts. Return risks, show them before copy, and let the user edit the draft. Shell-quote only the project path for a command the user may copy:

```swift
static func shellSingleQuote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

// Example only; the provider executable comes from ProviderCatalog.
let launchCommand = "cd -- \(shellSingleQuote(projectURL.path)) && codex"
```

The command is text only. This task must not execute it.

- [ ] **Step 7: Run focused and full gates**

Expected: Git failures degrade to disclosed evidence gaps; Markdown remains usable.

- [ ] **Step 8: Commit only Task 3 files**

```bash
git add NativeApp/QuotaBar/Continuity/GitWorkspaceProbe.swift \
  NativeApp/QuotaBar/Continuity/HandoffRiskScanner.swift \
  NativeApp/QuotaBar/Continuity/HandoffPackBuilder.swift \
  NativeApp/QuotaBarTests/Continuity/GitWorkspaceProbeTests.swift \
  NativeApp/QuotaBarTests/Continuity/HandoffRiskScannerTests.swift \
  NativeApp/QuotaBarTests/Continuity/HandoffPackBuilderTests.swift
git commit -m "feat(continuity): build previewable local handoff packs"
```

---

### Task 4: Purpose-specific consent and in-memory coordination

**Files:**
- Create: `NativeApp/QuotaBar/Continuity/ContinuityCoordinator.swift`
- Create: `NativeApp/QuotaBarTests/Continuity/ContinuityCoordinatorTests.swift`
- Modify: `NativeApp/QuotaBar/Persistence/SettingsStore.swift`
- Modify: `NativeApp/QuotaBarTests/Persistence/SettingsStoreTests.swift`
- Modify: `NativeApp/QuotaBarTests/Persistence/SettingsStoreObservationTests.swift`
- Modify: `NativeApp/QuotaBar/App/AppEnvironment.swift`
- Modify: `NativeApp/QuotaBarTests/Features/ContextWiringTests.swift`

**Interfaces:**
- Consumes: session sources, Git probe, risk scanner, builder, suggestion engine, advisor state, forecasts, enabled providers, and connection states.
- Produces: `ContinuityCoordinator.state`, `draft`, `preview`, `refresh(...)`, `prepare(...)`, `updateDraft(...)`, `dismissPreview()`, and `clearSensitiveState()`.

- [ ] **Step 1: Write SettingsStore RED tests**

Add keys and accessors:

```swift
var continuityEnabled: Bool                 // default false
var continuityAlertsEnabled: Bool           // default true
var continuityAlertMemory: ContinuityAlertMemory
```

Assert defaults, round trips, `objectWillChange` for both visible toggles, and legacy defaults compatibility. `ContinuityAlertMemory` may persist only a stable suggestion ID and notification date—never provider transcript text, project path, or Git evidence.

- [ ] **Step 2: Write coordinator RED tests**

Inject fake sources and a fake Git probe. Cover:

- disabled refresh never calls either source or Git;
- enabling scans only Claude/Codex sources;
- sessions older than 24 hours disappear;
- newest sessions are ordered first;
- source failure does not erase another source's sessions;
- preparing loads Git evidence only for the selected session;
- draft changes rebuild the preview without rescanning transcripts;
- closing preview releases the draft, built pack, and workspace evidence;
- turning the feature off calls `clearSensitiveState()` immediately;
- two concurrent refreshes cannot let an older result overwrite a newer one;
- no coordinator method prints, logs, or includes message text in an error string.

```swift
func testDisabledRefreshNeverTouchesTranscriptSources() async {
    let source = RecordingHandoffSource(provider: .claude)
    let coordinator = ContinuityCoordinator(
        sources: [source], git: StubGitWorkspaceProbe(),
        suggestionEngine: ContinuitySuggestionEngine(),
        packBuilder: HandoffPackBuilder())

    await coordinator.refresh(
        enabled: false, home: fixtureHome, snapshots: [], forecasts: [:],
        advisor: AdvisorSummary(), enabledProviders: [],
        connectionStates: [:], now: now)

    XCTAssertEqual(await source.callCount, 0)
    XCTAssertEqual(coordinator.state, .disabled)
}
```

- [ ] **Step 3: Run focused tests and verify RED**

Expected: missing settings and coordinator interfaces.

- [ ] **Step 4: Implement settings and coordinator**

Make `ContinuityCoordinator` `@MainActor final class ...: ObservableObject`. Run source scanning in child tasks, publish only `HandoffSessionSummary` values, and keep `[String: HandoffSession]` in a private ephemeral cache. Use a monotonically increasing refresh generation to reject stale results. `dismissPreview()` clears the draft, built pack, and workspace evidence; `clearSensitiveState()` additionally empties the full-session cache on opt-out. App termination naturally releases the same memory.

The coordinator's default live sources are exactly:

```swift
[ClaudeHandoffSessionSource(), CodexHandoffSessionSource()]
```

Do not add Grok or Gemini transcript readers under a generic fallback.

- [ ] **Step 5: Wire AppEnvironment without weakening existing transcript consent**

Construct `ContinuityCoordinator` once. After a successful usage refresh, call a separate `refreshContinuity()` that passes current forecasts/advisor/settings. `refreshContext()` and `sessionEvidenceEnabled` remain unchanged.

Add:

```swift
func setContinuityEnabled(_ enabled: Bool) async {
    settings.continuityEnabled = enabled
    if enabled {
        await refreshContinuity()
    } else {
        continuity.clearSensitiveState()
    }
}
```

Do not scan at app launch while the flag is false.

- [ ] **Step 6: Run focused, Context safety, and full gates**

Explicitly re-run `ContextWiringTests` so the old Context Ledger toggle still opens no transcript when off. Add a parallel assertion that Continuity's toggle controls message extraction independently.

- [ ] **Step 7: Commit only Task 4 files**

```bash
git add NativeApp/QuotaBar/Continuity/ContinuityCoordinator.swift \
  NativeApp/QuotaBarTests/Continuity/ContinuityCoordinatorTests.swift \
  NativeApp/QuotaBar/Persistence/SettingsStore.swift \
  NativeApp/QuotaBarTests/Persistence/SettingsStoreTests.swift \
  NativeApp/QuotaBarTests/Persistence/SettingsStoreObservationTests.swift \
  NativeApp/QuotaBar/App/AppEnvironment.swift \
  NativeApp/QuotaBarTests/Features/ContextWiringTests.swift
git commit -m "feat(continuity): add explicit consent and ephemeral state"
```

---

### Task 5: Continuity settings, dashboard workflow, and proactive menu card

**Files:**
- Create: `NativeApp/QuotaBar/Features/Continuity/ContinuityPresentation.swift`
- Create: `NativeApp/QuotaBar/Features/Continuity/ContinuityView.swift`
- Create: `NativeApp/QuotaBar/Features/Continuity/ContinuityCard.swift`
- Create: `NativeApp/QuotaBarTests/Features/ContinuityPresentationTests.swift`
- Create: `NativeApp/QuotaBarTests/Features/ContinuityViewTests.swift`
- Modify: `NativeApp/QuotaBar/Features/Settings/SettingsControls.swift`
- Modify: `NativeApp/QuotaBar/Features/Settings/SettingsView.swift`
- Modify: `NativeApp/QuotaBarTests/Features/SettingsPresentationTests.swift`
- Modify: `NativeApp/QuotaBarTests/Features/SettingsViewTests.swift`
- Modify: `NativeApp/QuotaBar/Features/Dashboard/DashboardNavigation.swift`
- Modify: `NativeApp/QuotaBar/Features/Dashboard/DashboardView.swift`
- Modify: `NativeApp/QuotaBarTests/Features/DashboardNavigationTests.swift`
- Modify: `NativeApp/QuotaBarTests/Features/DashboardViewTests.swift`
- Modify: `NativeApp/QuotaBar/Features/MenuBar/MenuBarView.swift`
- Modify: `NativeApp/QuotaBarTests/Features/MenuBarPresentationTests.swift`
- Modify: `NativeApp/QuotaBar/App/QuotaBarApp.swift`

**Interfaces:**
- Consumes: coordinator state/draft/preview and pure `ContinuityPresentation`.
- Produces: full manual/preview workflow, `.continuity` dashboard route, proactive menu card, and callbacks for later action wiring.

- [ ] **Step 1: Write presentation RED tests for every product state**

`ContinuityPresentation` must be pure and `Equatable`. Assert exact headline, body, button labels, target disclosure, risk warning, relative time, empty state, disabled state, Git-unavailable disclosure, copy success text, and accessibility labels.

Copy requirements:

```text
Off: “Continuity Mode is off”
Consent: “QuotaBar will read recent Claude Code and Codex conversation text only after you enable this. Text stays in memory and is never sent.”
No session: “No recent Claude Code or Codex work found in the last 24 hours.”
Risk: “Review carefully; pattern checks cannot prove content is safe.”
Approximation: “Target capacity uses an estimated pace.”
```

- [ ] **Step 2: Write view RED tests**

Render off, scanning, no-session, ready, at-risk, preview-with-risk, and Git-unavailable fixtures. Assert callbacks for enable, refresh, session selection, target selection, prepare, draft editing, dismiss, copy, copy command, and open Terminal. Include keyboard traversal and accessibility labels; never assert secrets or real paths from the machine.

- [ ] **Step 3: Write routing and Settings RED tests**

Add `SettingsPane.continuity` with title “Continuity” and a distinct tile color. Add `DashboardSelection.continuity` beside Planner. Assert the rail order:

```text
Overview, Planner, Continuity, Providers..., Subscriptions, Context
```

Settings copy must be purpose-specific:

```text
Read recent session text for handoffs
When enabled, QuotaBar may read the latest Claude Code and Codex messages so you can preview and copy a handoff. Text is held in memory, never stored, and never sent.
```

The proactive warning toggle is disabled while Continuity or global alerts are off.

- [ ] **Step 4: Run focused suites and verify RED**

Expected: missing presentation, views, settings pane, and route.

- [ ] **Step 5: Implement presentation and views with existing components**

Use `Palette`, `DashboardCard`, `ProviderMark`, `SettingsGroup`, and `SettingsRow`. The preview editor uses two bounded `TextEditor`s for objective and previous state, a smaller notes editor, and a read-only selectable Markdown preview. Show project basename by default; reveal the full path only inside the preview's workspace evidence.

The primary action is “Prepare handoff.” Copy actions remain disabled until a preview exists. A risk finding adds an amber warning and a confirmation step; it never disables editing.

- [ ] **Step 6: Wire dashboard navigation without breaking current dirty redesign work**

Merge against the resolved redesign baseline rather than copying an older `DashboardView`. Add only one rail row and one switch case. To let the menu card open the correct page, move selection ownership to an injected binding while preserving a default initializer for tests:

```swift
@Binding private var selection: DashboardSelection
```

`AppEnvironment` owns `@Published var dashboardSelection: DashboardSelection = .default`; `DashboardRoot` passes its binding. The menu callback sets `.continuity` before opening the existing dashboard window.

- [ ] **Step 7: Add the proactive menu card**

Render only when `continuityEnabled` and `ContinuityState.ready(... suggestion: nonnil)`. It shows source, conditional time-to-empty, target capacity, and “Prepare handoff.” It does not parse, build, or rank in the view.

- [ ] **Step 8: Run focused, full, and offscreen render gates**

Expected: every state renders at the existing dashboard minimum size and 364-point menu width, with no horizontal clipping at 200% accessibility text where SwiftUI supports it.

- [ ] **Step 9: Commit only Task 5 files**

```bash
git add NativeApp/QuotaBar/Features/Continuity \
  NativeApp/QuotaBarTests/Features/ContinuityPresentationTests.swift \
  NativeApp/QuotaBarTests/Features/ContinuityViewTests.swift \
  NativeApp/QuotaBar/Features/Settings/SettingsControls.swift \
  NativeApp/QuotaBar/Features/Settings/SettingsView.swift \
  NativeApp/QuotaBarTests/Features/SettingsPresentationTests.swift \
  NativeApp/QuotaBarTests/Features/SettingsViewTests.swift \
  NativeApp/QuotaBar/Features/Dashboard/DashboardNavigation.swift \
  NativeApp/QuotaBar/Features/Dashboard/DashboardView.swift \
  NativeApp/QuotaBarTests/Features/DashboardNavigationTests.swift \
  NativeApp/QuotaBarTests/Features/DashboardViewTests.swift \
  NativeApp/QuotaBar/Features/MenuBar/MenuBarView.swift \
  NativeApp/QuotaBarTests/Features/MenuBarPresentationTests.swift \
  NativeApp/QuotaBar/App/QuotaBarApp.swift
git commit -m "feat(continuity): add the handoff preview workflow"
```

---

### Task 6: Safe clipboard and Terminal actions

**Files:**
- Create: `NativeApp/QuotaBar/Continuity/HandoffActionService.swift`
- Create: `NativeApp/QuotaBarTests/Continuity/HandoffActionServiceTests.swift`
- Modify: `NativeApp/QuotaBar/Features/Continuity/ContinuityView.swift`
- Modify: `NativeApp/QuotaBar/App/AppEnvironment.swift`
- Modify: `NativeApp/QuotaBar/App/QuotaBarApp.swift`

**Interfaces:**
- Consumes: `HandoffPack.markdown` and `launchCommand`.
- Produces: `ClipboardWriting`, `ApplicationOpening`, and `HandoffActionService.copyHandoff`, `copyLaunchCommand`, and `openTerminal`.

- [ ] **Step 1: Write RED tests using fake side-effect seams**

```swift
@MainActor protocol ClipboardWriting {
    @discardableResult func replace(with text: String) -> Bool
}

@MainActor protocol ApplicationOpening {
    @discardableResult func openApplication(at url: URL) -> Bool
}
```

Cover: exact handoff copy; exact command copy; failed pasteboard write; Terminal missing; Terminal launch failure; risk confirmation enforced by the view; no method combines copying with execution; no repository path is written to disk.

- [ ] **Step 2: Run the focused test and verify RED**

Expected: action seams and service do not exist.

- [ ] **Step 3: Implement AppKit adapters**

Use `NSPasteboard.general.clearContents()` plus `setString(_:forType:.string)`. Open only `/System/Applications/Utilities/Terminal.app` through `NSWorkspace`; if absent, show “Terminal.app was not found. Copy the launch command instead.”

“Open Terminal” only opens the app. “Copy launch command” only copies text. Never call `Process` with the provider executable, never inject the command into Terminal, and never overwrite the clipboard without a user click.

- [ ] **Step 4: Wire actions and transient success feedback**

After copy, show “Handoff copied” or “Launch command copied” for two seconds using SwiftUI state. Do not log the copied string. After the preview closes, clear success state and coordinator-sensitive state.

- [ ] **Step 5: Run focused and full gates**

Expected: tests exercise only fakes; they do not open Terminal or touch the real pasteboard.

- [ ] **Step 6: Commit only Task 6 files**

```bash
git add NativeApp/QuotaBar/Continuity/HandoffActionService.swift \
  NativeApp/QuotaBarTests/Continuity/HandoffActionServiceTests.swift \
  NativeApp/QuotaBar/Features/Continuity/ContinuityView.swift \
  NativeApp/QuotaBar/App/AppEnvironment.swift \
  NativeApp/QuotaBar/App/QuotaBarApp.swift
git commit -m "feat(continuity): add explicit copy and Terminal actions"
```

---

### Task 7: One-per-session proactive notification without duplicates

**Files:**
- Create: `NativeApp/QuotaBar/Services/ContinuityNotificationPlanning.swift`
- Create: `NativeApp/QuotaBarTests/Services/ContinuityNotificationPlanningTests.swift`
- Modify: `NativeApp/QuotaBar/Services/NotificationService.swift`
- Modify: `NativeApp/QuotaBarTests/Services/NotificationServiceTests.swift`
- Modify: `NativeApp/QuotaBar/Persistence/SettingsStore.swift`
- Modify: `NativeApp/QuotaBar/Continuity/ContinuityCoordinator.swift`
- Modify: `NativeApp/QuotaBar/App/AppEnvironment.swift`

**Interfaces:**
- Consumes: `ContinuitySuggestion`, global alert authorization, and continuity alert preferences.
- Produces: `ContinuityAlertMemory`, `ContinuityNotificationPlanning.plan(...)`, and one `NotificationPlanning.Alert` with kind `.continuity`.

- [ ] **Step 1: Write RED tests for debounce and exact copy**

Cover the Task 1 `ContinuityAlertMemory`: first suggestion fires; identical suggestion does not repeat; new session fires; new target for same session fires; disabled Continuity; disabled continuity alerts; disabled global alerts; approximate target absent by construction; no suggestion; app relaunch memory; existing switch-provider alert suppressed only while Continuity Mode is active.

Exact body:

```text
Claude may not have room for a typical feature. Codex has about 7.8 hours available. Open QuotaBar to prepare a handoff.
```

For a forecast with time-to-empty:

```text
Claude may run out in about 24 minutes. Codex has about 7.8 hours available. Open QuotaBar to prepare a handoff.
```

- [ ] **Step 2: Run focused tests and verify RED**

Expected: missing planner, memory, and alert kind.

- [ ] **Step 3: Implement pure planning and duplicate suppression**

Add `.continuity` to `NotificationPlanning.Kind`. Add a `switchSuggestionsEnabled` argument defaulting to true on the existing planner; `UsageCoordinator` passes `!settings.continuityEnabled` so old users retain existing behavior and Continuity users get one richer alert, not two.

The Continuity planner updates memory only when it returns an alert. Persist only `lastSuggestionID` and `lastDeliveredAt`.

- [ ] **Step 4: Deliver only after the coordinator publishes a suggestion**

`AppEnvironment.refreshContinuity()` asks the pure planner after refresh, then calls existing `NotificationService.deliver`. Do not request notification authorization solely because Continuity was enabled; respect the global Alerts flow.

- [ ] **Step 5: Run notification, coordinator, and full gates**

Expected: existing threshold/running-out/reset tests remain unchanged except the explicit suppression case.

- [ ] **Step 6: Commit only Task 7 files**

```bash
git add NativeApp/QuotaBar/Services/ContinuityNotificationPlanning.swift \
  NativeApp/QuotaBarTests/Services/ContinuityNotificationPlanningTests.swift \
  NativeApp/QuotaBar/Services/NotificationService.swift \
  NativeApp/QuotaBarTests/Services/NotificationServiceTests.swift \
  NativeApp/QuotaBar/Persistence/SettingsStore.swift \
  NativeApp/QuotaBar/Continuity/ContinuityCoordinator.swift \
  NativeApp/QuotaBar/App/AppEnvironment.swift
git commit -m "feat(continuity): warn once when a handoff can prevent blocking"
```

---

### Task 8: Fixtures, privacy contract, diagnostics guard, and final verification

**Files:**
- Modify: `NativeApp/QuotaBar/App/UIFixture.swift`
- Modify: `NativeApp/QuotaBarTests/Features/ReadmeSnapshotTests.swift`
- Modify: `NativeApp/QuotaBarTests/Context/DocumentationTests.swift`
- Modify: `NativeApp/QuotaBarTests/Context/ContextSafetyTests.swift`
- Modify: `NativeApp/QuotaBar/Services/DiagnosticsExporter.swift`
- Modify: `NativeApp/QuotaBarTests/Services/DiagnosticsExporterTests.swift`
- Modify: `README.md`
- Modify: `docs/privacy.md`
- Modify: `docs/trust.md`
- Modify: `docs/support.md`
- Modify: `website/index.html`

**Interfaces:**
- Consumes: finished Continuity feature.
- Produces: inspectable UI fixtures, enforceable disclosures, and release evidence.

- [ ] **Step 1: Add RED documentation and diagnostics tests before editing copy**

Documentation tests must assert:

- `~/.claude/projects/**/*.jsonl` and `~/.codex/sessions/**/rollout-*.jsonl` are named;
- Continuity Mode is opt-in and off by default;
- message excerpts are held only in memory while Continuity is enabled and are exposed to the UI only inside the preview;
- nothing is sent and no AI CLI is run automatically;
- the Context Ledger scanner's narrower tool-name behavior remains separately explained;
- the old blanket claim “prompts, conversations, source code, file names and project names are never read” is absent or correctly scoped to Continuity being off;
- deletion instructions explain that closing the preview clears the built pack and workspace evidence, disabling Continuity clears cached excerpts, quitting releases all in-memory state, and there is no handoff file to delete.

Diagnostics tests create a pack containing unique markers for user prompt, assistant text, project path, branch, file name, Git subject, and possible secret, then assert none appears in exported JSON. The report may include only:

```swift
let continuityEnabled: Bool
let continuityAlertsEnabled: Bool
```

Do not export source provider, target provider, session count, project count, risk count, or “last handoff” metadata.

- [ ] **Step 2: Add synthetic UI fixtures**

Add `continuityReady`, `continuityAtRisk`, `continuityNoSession`, and `continuityRiskWarning`. Fixtures inject domain values directly; they must never read transcript fixtures, real Git state, clipboard, or Terminal.

- [ ] **Step 3: Update public copy truthfully**

`docs/privacy.md` must clearly separate:

1. always-on provider quota parsing;
2. Context Ledger's existing opt-in tool-name/token aggregation;
3. Continuity Mode's separate opt-in extraction of the latest user and assistant text.

State exact bounds and retention. Update the website and README without claiming that handoffs are AI-generated—they are deterministic local summaries of selected evidence.

`docs/trust.md` should provide a practical check: disable Continuity, relaunch QuotaBar, and verify transcript access times do not move because of Continuity. It must also say Codex quota parsing still reads rate-limit records regardless of Continuity, so access-time checks on Codex logs cannot prove the whole file was ignored.

- [ ] **Step 4: Run all unit tests and Release build**

```bash
cd NativeApp
xcodegen generate
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' \
  -only-testing:QuotaBarTests CODE_SIGNING_ALLOWED=NO
xcodebuild build -project QuotaBar.xcodeproj -scheme QuotaBar \
  -configuration Release -destination 'generic/platform=macOS' \
  CODE_SIGNING_ALLOWED=NO
```

Expected: `** TEST SUCCEEDED **`, `** BUILD SUCCEEDED **`, no Swift warnings introduced by Continuity Mode.

- [ ] **Step 5: Run UI tests where the environment permits**

```bash
cd NativeApp
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' \
  -only-testing:QuotaBarUITests CODE_SIGNING_ALLOWED=NO
```

If the runner exits before establishing a UI-test connection because macOS Accessibility permission is unavailable, report that exact environmental limitation. Do not call it a pass.

- [ ] **Step 6: Perform interactive fixture verification**

Launch each synthetic fixture and verify:

- disabled consent copy is readable without scrolling at default size;
- proactive card does not dominate the quota popover;
- target capacity carries `about` and estimated-pace disclosure where applicable;
- full handoff is visible before copy;
- risk confirmation is keyboard accessible;
- closing preview removes the built pack and workspace evidence from UI state;
- reduced motion introduces no essential hidden transition;
- no console output contains fixture prompt text or paths;
- Terminal and clipboard actions occur only after explicit clicks.

- [ ] **Step 7: Run repository hygiene checks**

```bash
git diff --check
rg -n "PLACEHOLDER|XXX" \
  NativeApp/QuotaBar/Continuity \
  NativeApp/QuotaBar/Features/Continuity \
  NativeApp/QuotaBarTests/Continuity
rg -n "print\(|debugPrint\(|NSLog\(" \
  NativeApp/QuotaBar/Continuity \
  NativeApp/QuotaBar/Features/Continuity
git status --short
```

Expected: no placeholders, attribution, debug logging, or unrelated staged files.

- [ ] **Step 8: Commit Task 8 files only**

```bash
git add NativeApp/QuotaBar/App/UIFixture.swift \
  NativeApp/QuotaBarTests/Features/ReadmeSnapshotTests.swift \
  NativeApp/QuotaBarTests/Context/DocumentationTests.swift \
  NativeApp/QuotaBarTests/Context/ContextSafetyTests.swift \
  NativeApp/QuotaBar/Services/DiagnosticsExporter.swift \
  NativeApp/QuotaBarTests/Services/DiagnosticsExporterTests.swift \
  README.md docs/privacy.md docs/trust.md docs/support.md website/index.html
git commit -m "docs(continuity): publish and enforce the privacy contract"
```

## Required Final Report From Claude

Claude's final response must contain:

1. the branch/worktree used and confirmation that pre-existing work was preserved;
2. commits created, one line each;
3. exact unit-test count, failures, and skips from the final run;
4. Release build result;
5. UI-test result or exact environmental limitation;
6. manual fixture states checked;
7. every deviation from this plan and why;
8. confirmation that no conversation text, project path, Git evidence, or handoff content is persisted, logged, exported, or sent;
9. remaining risks, especially vendor transcript-format drift and the limits of pattern-based secret warnings.

## Explicit Non-Goals

- Automatically send a prompt to Claude, Codex, Grok, Gemini, or any API.
- Automatically execute an AI CLI or paste into Terminal.
- AI-generated summarization or additional quota consumption.
- Transcript support for Grok or Gemini.
- Reading source-file contents or full Git diffs.
- Writing `HANDOFF.md` or any other repository artifact.
- Cross-device sync, accounts, telemetry, cloud storage, or collaboration.
- Model-quality benchmarking or routing by claimed intelligence.
- Automatic commit, stash, branch, push, pull request, or repository cleanup.
- A persistent handoff history or Continuity timeline.
- Returning automatically to the original provider after reset.

## Acceptance Checklist

- [ ] Feature is inert and opens no new transcript content while off.
- [ ] Consent is separate from Context Ledger evidence consent.
- [ ] Only bounded Claude/Codex tails and expected text records are parsed.
- [ ] Manual handoff works for a recent session without requiring an at-risk forecast.
- [ ] Proactive suggestion appears only with recent source activity, source risk, and a trustworthy ready target.
- [ ] Gemini is never a definitive target while its quota is approximate.
- [ ] Complete editable preview precedes every handoff copy.
- [ ] Git inspection is read-only, bounded, and shell-free.
- [ ] Risk warnings never claim perfect secret detection.
- [ ] Clipboard and Terminal require explicit separate clicks.
- [ ] No provider command is automatically executed.
- [ ] Preview draft, built pack, and workspace evidence clear on dismissal; cached excerpts clear on opt-out and app termination.
- [ ] Diagnostics and public documentation enforce the privacy contract.
- [ ] Full unit suite and Release build pass.
- [ ] Existing dashboard redesign, forecasts, planner, subscriptions, Context Ledger, and notifications remain green.
