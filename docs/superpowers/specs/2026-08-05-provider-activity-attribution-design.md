# Provider Activity Attribution — design specification

**Date:** 2026-08-05  
**Status:** Approved by user; ready for implementation  
**Surface:** Provider detail → below History

## 0. Purpose

QuotaBar already answers how much provider quota has been used. This feature
answers the next question:

> Where did that usage go?

For a selected provider quota window, the Activity Breakdown divides the
provider-reported total into purpose-based categories. If Claude reports 10.0%
used in its current 5-hour window, the rows shown by QuotaBar must add back to
exactly 10.0%:

```text
Build & edit          4.2%
Debug & test          2.3%
Plan & design         1.5%
Review & explain      0.9%
Research & explore    0.6%
Unclassified          0.5%
                     -----
Total                 10.0%
```

The provider-reported total remains authoritative. Category values are local,
estimated attribution and must never be presented as vendor-reported facts.

This is a personal capacity-insight feature. It does not score model quality,
judge whether work was successful, inspect source-file contents, or influence
provider recommendations in its first version.

## 1. Product contract

### 1.1 Categories

Every activity segment receives at most one dominant purpose:

| Category | Included work |
|---|---|
| **Build & edit** | Creating or modifying code, documentation, configuration, or assets |
| **Debug & test** | Investigating failures, reproducing problems, running checks, and repairing defects |
| **Plan & design** | Architecture, specifications, brainstorming, UX design, and implementation planning |
| **Review & explain** | Code or document review, analysis, summaries, explanations, and feedback |
| **Research & explore** | Searching documentation, comparing options, and exploring an unfamiliar codebase or system |
| **Unclassified** | Usage for which QuotaBar has insufficient, ambiguous, missing, or unsupported evidence |

`Agent`, `Chat`, and `Coding` are not peer categories. Agent and chat describe
execution or interaction styles, while coding describes purpose; they overlap
and therefore cannot form an additive breakdown. The approved taxonomy uses
purpose at one consistent level.

The category identifiers are stable English enum cases. Display strings may be
localized later without migrating stored rows.

### 1.2 Activity segment

An **activity segment** begins with one real user message and ends immediately
before the next real user message in the same provider session. The segment may
include the following assistant response and tool calls. Injected system
reminders, hook payloads, skill instructions, tool results, and subagent control
messages do not start segments.

One segment gets one dominant category or `unclassified`. This boundary is
small enough to handle a session that moves from planning to implementation,
without pretending individual tokens can be assigned to every tool call.

### 1.3 Language and confidence

The UI uses these terms consistently:

- **Measured total:** the provider's exact quota figure, when authoritative.
- **Approximate total:** the existing Gemini-style estimate.
- **Estimated attribution:** QuotaBar's local allocation of that total.
- **Classified coverage:** the share of the selected total assigned to the five
  named purposes.
- **Unclassified:** the reconciled remainder, never an error hidden from view.

QuotaBar never says a category is exact, never says a model is better for a
category, and never equates quota consumed with productivity or completed work.

## 2. Privacy and consent

### 2.1 Separate opt-in

Activity Breakdown is off by default and has its own purpose-specific setting:

```text
Activity Breakdown
Estimate what your Claude and Codex quota was used for.

When enabled, QuotaBar reads recent user messages and permitted usage metadata
from local Claude Code and Codex session logs. Classification happens on this
Mac. Conversation text is never stored or sent.
```

This consent is separate from Context Ledger session evidence and Continuity
Mode. Enabling either existing feature must not silently enable Activity
Breakdown, and enabling Activity Breakdown must not enable either of them.

### 2.2 Data that may be read

For Claude Code and Codex, the scanner may read:

- real user message text, only while classifying the containing segment;
- message and segment timestamps;
- assistant token-usage totals when the local format supplies them;
- tool **names** and timestamps, to distinguish read-heavy from write-heavy
  activity when the names themselves are non-sensitive.

It must not extract or retain:

- assistant response text;
- tool inputs or outputs;
- shell commands or command output;
- environment values or credentials;
- source-file contents, file names, repository paths, or project names;
- Git diffs;
- vendor session IDs in plaintext.

User text exists only inside the parse/classify call and is released before the
scanner returns. The returned `ActivitySegmentEvidence` contains only provider,
timestamps, category, confidence, and an optional non-negative usage weight.

### 2.3 Data that may be stored

SQLite stores only aggregate attribution intervals:

- provider ID;
- quota-window label and reset timestamp;
- interval start and end timestamps;
- category;
- attributed quota delta;
- confidence/provenance enum.

No prompt, response, command, tool name, path, project, session identifier, or
activity description is persisted. Activity rows follow the existing 14-day raw
history retention. Turning Activity Breakdown off deletes all stored activity
attribution rows and clears in-memory scanner offsets.

Diagnostics export includes only whether the feature is enabled and whether its
last scan succeeded. It excludes category totals, quota percentages, coverage,
segment counts, and every source identifier.

### 2.4 Network and model boundary

Classification is deterministic and local. It uses no AI API, remote model,
telemetry service, downloaded classifier, or new third-party dependency. The
feature adds no outbound host.

## 3. Provider support

| Provider | Initial support | Reason |
|---|---|---|
| Claude Code | Supported with opt-in | Local transcripts contain real user turns, tool names, timestamps, and optional usage totals; the aggregate quota remains vendor-reported |
| Codex | Supported with opt-in | Local rollout logs contain user turns and rate-limit snapshots in the same session family |
| Grok | Not classifiable initially | The currently verified local source exposes billing percentage, not trustworthy activity evidence |
| Gemini CLI | Not classifiable initially | The current parser has request types and timestamps only, and its quota total is already approximate |

Unsupported providers still render an Activity Breakdown card so the layout is
predictable. Their entire visible total is `Unclassified`, accompanied by:

```text
Not enough local evidence to classify Grok activity.
QuotaBar will not guess from billing data alone.
```

If a future provider exposes adequate local evidence, it must receive its own
source adapter, fixtures, privacy documentation, and live-format verification.
Support is never inferred merely because a provider has a usage adapter.

## 4. Classification

### 4.1 Pure classifier

`ActivityClassifier` is a pure, deterministic component. It consumes bounded
segment evidence and returns:

```swift
struct ActivityClassification: Equatable, Sendable {
    let category: ActivityCategory
    let confidence: ActivityConfidence
}

enum ActivityConfidence: String, Codable, Sendable {
    case high
    case medium
    case unclassified
}
```

Classification combines:

1. explicit intent in the real user message;
2. safe tool-name patterns and their counts;
3. whether the segment contains write-capable activity;
4. ambiguity penalties when evidence supports multiple purposes.

No individual keyword is sufficient by itself. The classifier uses scored
signals with a documented minimum margin between the winning and runner-up
categories. A low score or insufficient margin returns `unclassified`.

### 4.2 Dominance rules

The following rules resolve common overlaps:

- A bug fix whose primary intent is diagnosing or repairing a failure is
  **Debug & test**, even when it edits code.
- A feature request that includes routine tests remains **Build & edit** unless
  failure investigation becomes the primary user intent.
- A request to inspect and report findings without changing files is
  **Review & explain**.
- Open-ended information gathering is **Research & explore**; producing an
  architecture or implementation decision is **Plan & design**.
- A segment that combines two strong purposes without a clear dominant one is
  **Unclassified** rather than split by guesswork.

The classifier does not inspect assistant prose to decide whether work was
completed. It classifies the requested activity, not the result.

### 4.3 Bounds

The scanner follows the existing local-log safety posture:

- regular files only; symbolic links rejected;
- newest relevant files first;
- incremental offsets so unchanged content is not reread;
- bounded candidate count, bytes per refresh, segment text, segments per file,
  and retained aggregate keys;
- complete JSON lines only;
- malformed or oversized records skipped into an aggregate skipped-count;
- injected/meta/sidechain messages excluded using the established Continuity
  rules.

Limits live in `ActivityAttributionLimits` and are boundary-tested. A skipped or
truncated segment contributes no classification; corresponding quota remains
Unclassified.

## 5. Attribution math

### 5.1 Authoritative total

Attribution is computed independently for each tuple:

```text
(provider, window label, reset timestamp)
```

This prevents Claude's 5-hour and weekly windows from being mixed. The selected
window's latest `usedPercent` is the authoritative displayed total.

The UI says **Current 5-hour window**, not **Today**, because a quota window may
not align with the calendar day. Window selection defaults to the shortest
authoritative window and offers every window currently shown in that provider's
header cards.

### 5.2 Interval allocation

For adjacent history samples in the same window period:

```text
delta = max(0, current.usedPercent - previous.usedPercent)
```

- One classified segment in the interval: assign the delta to its category.
- Multiple classified segments with complete positive usage weights: split the
  delta proportionally by those weights.
- Multiple segments without comparable weights: assign the delta to
  Unclassified.
- No segment, malformed evidence, stale snapshot, or ambiguous classification:
  assign the delta to Unclassified.
- A reset closes the old period. No delta crosses a reset boundary.

When QuotaBar first observes a window after it already contains usage, the
unobserved baseline is Unclassified. It is never retroactively guessed from a
later prompt.

### 5.3 Reconciliation

The raw classified allocations are reconciled to the latest provider total:

1. Sum all positive category allocations for the selected current period.
2. If their sum is less than the reported total, add the difference to
   Unclassified.
3. If a provider correction makes the sum exceed the reported total, scale the
   allocations proportionally down to the total and mark the result as
   reconciled.
4. Round displayed rows to one decimal place with a largest-remainder method so
   the displayed rows add to the displayed total exactly.

The reconciliation invariant is mandatory:

```text
sum(displayed category percentages) == displayed provider total
```

Subject to normal floating-point tolerance before display rounding.

### 5.4 Coverage

```text
classified coverage =
    sum(five named categories) / provider-reported total
```

When the total is zero, coverage is unavailable rather than 100%. Coverage is
descriptive, not a quality score. The UI shows the number of classified
segments only when non-zero.

## 6. Storage and data flow

### 6.1 Domain boundaries

```text
Claude/Codex local session logs
        │  bounded, opt-in scan; raw text dies inside classifier
        ▼
ActivityEvidenceSource → ActivityClassifier
        │  category + confidence + timestamp + optional weight only
        ▼
ActivityAttributionEngine ◀── HistoryStore usage samples
        │  provider/window/category quota deltas
        ▼
HistoryStore activity_attribution table
        │
        ▼
ActivityBreakdownPresentation → ActivityBreakdownView
```

The classifier knows nothing about SQLite or SwiftUI. The attribution engine is
pure over samples and classified segment evidence. The store knows nothing
about prompt parsing. The view renders a presentation model and performs no
math.

### 6.2 SQLite extension

`HistoryStore` adds an `activity_attribution` table conceptually equivalent to:

```sql
CREATE TABLE activity_attribution (
  interval_start REAL NOT NULL,
  interval_end REAL NOT NULL,
  provider TEXT NOT NULL,
  label TEXT NOT NULL,
  resets_at REAL NOT NULL,
  category TEXT NOT NULL,
  quota_delta REAL NOT NULL,
  confidence TEXT NOT NULL,
  PRIMARY KEY (
    interval_start, interval_end, provider, label, resets_at, category
  )
);
```

Each sample interval is replaced transactionally: delete every category row for
the exact `(interval_start, interval_end, provider, label, resets_at)` key, then
insert the newly computed aggregate rows. This lets a still-growing segment gain
evidence without leaving its earlier category behind, and makes repeated scans
idempotent. A row stores the lowest confidence of the segments contributing to
it; a reconciled remainder uses `unclassified`. Activity rows are pruned in the
same transaction family and with the same 14-day cutoff as raw usage samples.

### 6.3 Refresh order

When enabled:

1. `UsageCoordinator` fetches provider usage as it does today.
2. New snapshots are appended to `HistoryStore`.
3. The incremental activity sources scan new Claude/Codex records.
4. The classifier returns aggregate-safe segment evidence.
5. The attribution engine reconciles new sample intervals.
6. Idempotent aggregate rows are persisted.
7. `AppEnvironment` publishes refreshed presentation data on the main actor.

An activity-scan failure must not fail usage refresh, forecasting,
notifications, Context Ledger, Planner, or Continuity. The card can become
stale or Unclassified while the rest of QuotaBar stays functional.

## 7. User interface

### 7.1 Placement

`ProviderDetailView` keeps its existing order:

1. provider header;
2. quota-window cards;
3. History card;
4. **Activity Breakdown card**.

The new card is separate from History rather than embedded in the line chart.
History answers *when* usage changed; Activity Breakdown answers *why QuotaBar
thinks it changed*.

### 7.2 Data state

The approved card contains:

- title: **Activity breakdown**;
- subtitle: selected current window and **estimated from local session
  evidence**;
- quota-window picker when the provider has multiple windows;
- authoritative total used;
- one stacked total bar;
- classified coverage and classified segment count;
- one horizontal bar per category with both quota percentage and share of the
  selected total;
- Unclassified as a visible final row;
- a short explanation of why attribution is estimated;
- a sum check in accessibility output, not as celebratory UI chrome.

Rows stay in the fixed taxonomy order rather than resorting on every refresh,
so colour and position remain learnable. Bar length represents share of the
selected provider total, not a second 0–100 quota scale.

### 7.3 States

The component has explicit states:

| State | Presentation |
|---|---|
| Disabled | Privacy explanation and **Enable Activity Breakdown** action |
| Scanning | Existing card skeleton/progress treatment; History remains usable |
| No usage | `No usage in this window yet` and no fake zero bars |
| Learning | Total shown, with its current Unclassified remainder and `Learning from local sessions` |
| Data | Full stacked bar, rows, coverage, and estimated wording |
| Unsupported provider | Entire total Unclassified plus `QuotaBar will not guess from billing data alone` |
| Stale usage | Existing stale provenance carried into the card; no new allocation |
| Approximate total | Both total and attribution marked approximate/estimated |
| Scan error | Last safe aggregate retained with `Activity evidence could not refresh` |

### 7.4 Accessibility and motion

- Every row has category, quota percentage, and share in its accessibility
  label; colour is never the only carrier.
- The stacked bar exposes a combined textual value.
- Window selection is keyboard reachable and announces selection.
- Visible focus follows existing QuotaBar patterns.
- Bars animate only when reduced motion is off; animation never delays the
  numeric update.
- The card remains usable at the dashboard's minimum supported width.

## 8. Settings, documentation, and trust

Settings adds Activity Breakdown to the privacy-relevant pane with:

- an off-by-default toggle;
- exact paths and fields read for Claude and Codex;
- explicit statements that classification is local and estimated;
- `Delete activity history` action when aggregate rows exist;
- per-provider support status.

Update `README.md`, `docs/privacy.md`, `docs/trust.md`, `docs/support.md`, and
provider-support documentation. Trust documentation must include source-search
commands demonstrating that category data is not included in diagnostics and
that the feature adds no network destination.

Marketing copy may say `See an estimated breakdown of what consumed your
quota`. It may not say `Track exact usage by task`, `AI productivity`, or
`Know which work was successful`.

## 9. File-level design

Expected new production units:

```text
NativeApp/QuotaBar/Activity/ActivityAttributionModels.swift
NativeApp/QuotaBar/Activity/ActivityClassifier.swift
NativeApp/QuotaBar/Activity/ActivityEvidenceSource.swift
NativeApp/QuotaBar/Activity/ClaudeActivityEvidenceSource.swift
NativeApp/QuotaBar/Activity/CodexActivityEvidenceSource.swift
NativeApp/QuotaBar/Activity/ActivityAttributionEngine.swift
NativeApp/QuotaBar/Activity/ActivityAttributionCoordinator.swift
NativeApp/QuotaBar/Features/Dashboard/ActivityBreakdownPresentation.swift
NativeApp/QuotaBar/Features/Dashboard/ActivityBreakdownView.swift
```

Expected existing production units to change:

```text
NativeApp/QuotaBar/Persistence/HistoryStore.swift
NativeApp/QuotaBar/Persistence/SettingsStore.swift
NativeApp/QuotaBar/Services/UsageCoordinator.swift
NativeApp/QuotaBar/App/AppEnvironment.swift
NativeApp/QuotaBar/App/QuotaBarApp.swift
NativeApp/QuotaBar/App/UIFixture.swift
NativeApp/QuotaBar/Features/Dashboard/DashboardView.swift
NativeApp/QuotaBar/Features/Dashboard/ProviderDetailView.swift
NativeApp/QuotaBar/Features/Settings/SettingsControls.swift
NativeApp/QuotaBar/Features/Settings/SettingsView.swift
NativeApp/QuotaBar/Services/DiagnosticsExporter.swift
```

The implementation plan must re-check this map against the active Continuity
relay changes before editing. Several listed integration files are currently
modified in the worktree; no task may overwrite or discard those changes.

## 10. Testing and verification

### 10.1 Classifier tests

- one clear fixture for each category;
- debug-versus-build and research-versus-plan dominance;
- review without writes;
- conflicting purposes become Unclassified;
- injected/meta/sidechain messages ignored;
- Unicode, empty, oversized, malformed, and adversarial inputs bounded;
- no returned model contains source text, path, command, response, or session
  identifier.

### 10.2 Attribution-engine tests

- one segment receives one positive delta;
- multiple fully weighted segments split proportionally;
- incomplete weights become Unclassified;
- first-observed baseline becomes Unclassified;
- no delta crosses a reset;
- 5-hour and weekly windows remain independent;
- stale, approximate, zero, decreasing, corrected, and malformed samples;
- reconciliation under- and over-allocation paths;
- largest-remainder rounding at 0.1%;
- displayed categories sum exactly to the displayed total;
- zero total has no coverage percentage.

### 10.3 Scanner and privacy tests

- incremental offsets and idempotent rescans;
- regular-file and symbolic-link rules;
- candidate, byte, text, line, and segment caps;
- complete-line recovery after a partial write;
- Claude and Codex sanitized fixtures;
- sentinel secrets in prompts, responses, commands, paths, and tool payloads do
  not appear in scanner results, SQLite, settings, diagnostics, logs, or errors;
- disabling the feature clears offsets and stored attribution;
- enabling Activity Breakdown does not enable Continuity or Context evidence,
  and vice versa.

### 10.4 Persistence and UI tests

- schema creation and migration on existing databases;
- idempotent interval upserts;
- 14-day pruning and explicit deletion;
- every presentation state in §7.3;
- fixed category order, values, coverage, window selection, and approximate
  wording;
- accessibility labels and keyboard selection;
- UI fixture and screenshot coverage at minimum and standard dashboard widths.

### 10.5 Gates

Generate the Xcode project after adding files, then run focused suites followed
by the full unit and Release gates:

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

Relevant macOS UI automation must also be green before the feature is called
complete. Existing Continuity/provider-management changes remain outside this
feature's staging scope.

## 11. Delivery sequence

The implementation plan should preserve these dependency boundaries:

1. domain models and pure classifier;
2. pure attribution and reconciliation engine;
3. SQLite aggregate storage, retention, and deletion;
4. bounded Claude evidence source;
5. bounded Codex evidence source;
6. coordinator and opt-in settings;
7. presentation model and standalone Activity Breakdown component;
8. provider-detail integration and every UI state;
9. privacy, trust, support, README, and diagnostics guarantees;
10. full tests, Release build, and visual/UI verification.

Each step begins with focused failing tests, makes the smallest implementation
change, and reruns the full unit gate before proceeding. Tasks that touch files
already modified by the active Continuity work must be serialized and reviewed
against the live diff immediately before editing.

## 12. Out of scope

- Grok or Gemini semantic classification without newly verified local evidence;
- remote or local generative-model classification;
- storing or displaying individual prompts, projects, files, or sessions;
- assistant-response, command-content, tool-input, or tool-output analysis;
- manual labels and category corrections;
- per-tool, per-file, per-agent, or per-project quota breakdowns;
- team analytics, productivity scoring, success detection, or employee
  monitoring;
- using categories to rank providers or alter capacity forecasts;
- historical attribution before the opt-in was enabled;
- changing the existing 14-day raw-history retention.

## 13. Acceptance criteria

The feature is ready only when all of the following are true:

1. A provider detail page shows Activity Breakdown directly below History.
2. The user can select any currently reported quota window.
3. Displayed rows add exactly to the selected provider-reported total.
4. Every non-authoritative value is labelled estimated or approximate.
5. Uncertain, missing, unsupported, and pre-observation usage remains visibly
   Unclassified.
6. Claude and Codex classification requires separate explicit consent.
7. No source text or identifier survives classification or enters persistence,
   diagnostics, errors, or logs.
8. Turning the feature off deletes aggregate activity history and stops
   transcript scanning.
9. Grok and Gemini do not receive fabricated categories.
10. Existing usage, forecasting, notifications, Context, Planner, Continuity,
    and provider-management behavior remains unchanged.
11. Focused tests, the full QuotaBar unit suite, Release build, UI automation,
    and visual verification are green.
