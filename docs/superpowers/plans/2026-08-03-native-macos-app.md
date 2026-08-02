# Native macOS App Migration Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (- [ ]) syntax for tracking.

**Goal:** Replace the SwiftBar plus Python/tkinter delivery layer with a native, signed, notarized macOS application while preserving the verified provider, forecasting, advisor, subscription-report, and local-first behavior.

**Architecture:** Build a new Swift 6 and SwiftUI application in NativeApp while keeping the Python implementation unchanged as the executable reference during migration. A provider-adapter layer produces one common domain model; a pure Swift advisor module consumes persisted samples; one coordinator owns refresh, stale fallback, notifications, and UI state. Ship as a direct-download Developer ID application with Hardened Runtime, Sparkle updates, and a notarized DMG.

**Tech Stack:** Swift 6, SwiftUI, minimal AppKit, Foundation URLSession, Security Keychain Services, SQLite3, UserNotifications, ServiceManagement SMAppService, Sparkle 2.9.2, XCTest, Xcode 26.6, XcodeGen 2.45.4, macOS 13+.

## Global Constraints

- Preserve the current Python files and their tests until native parity and live-provider verification are complete.
- Do not discard, restore, rename, overwrite, or clean any pre-existing dirty or untracked file. In particular, preserve .coach and Claude's capacity-advisor work.
- Begin the native implementation only from a clean, fully committed capacity-advisor branch. If it is not clean, stop and finish or preserve that work before creating the native worktree.
- Create the native implementation in a separate worktree and branch named native-macos-app. Do not develop the rewrite directly on main or capacity-advisor.
- Product name: LLM Usage. Bundle identifier: com.biswajitbastia.LLMUsage. Deployment target: macOS 13.0.
- Direct distribution is the v1 target. Do not enable App Sandbox; enable Hardened Runtime and use only required capabilities.
- Support Apple Silicon and Intel with a universal arm64 plus x86_64 release binary.
- The application remains local-first: no telemetry, no analytics SDK, no prompt or transcript collection, and no credential relay.
- Provider credentials may be sent only to the provider that issued them. Never print, persist, export, or include credentials in diagnostics.
- Codex and Grok prefer local logs. Claude may read its existing Keychain or credentials entry. Gemini remains explicitly approximate.
- Provider errors are isolated. One failed provider must not blank healthy providers. Last-known-good data becomes stale data with an age.
- The native app must import, but never delete, existing data from ~/.cache/llm-usage/state.json and ~/.cache/llm-usage/history.jsonl.
- Keep the Python tests green throughout migration. Native parity is proven with shared sanitized fixtures and Swift tests.
- Use TDD for every behavior change: failing test, observed expected failure, minimal implementation, passing focused test, complete relevant suite, then commit.
- Stage only files named by the current task. Use commit identity bbastia <biswajitbastia2@gmail.com>. Do not add AI attribution.
- No commercial DRM in v1. Sell access to the notarized download. Revisit signed licenses only after real sharing or abuse is observed.
- Source product specification: docs/superpowers/specs/2026-08-03-capacity-advisor-design.md.

## Target File Structure

    NativeApp/
      project.yml
      Config/
        Debug.xcconfig
        Release.xcconfig
        LLMUsage.entitlements
      LLMUsage/
        App/
          LLMUsageApp.swift
          AppEnvironment.swift
        Domain/
          ProviderID.swift
          UsageModels.swift
          AdvisorModels.swift
        Advisor/
          Statistics.swift
          ForecastEngine.swift
          AdvisorEngine.swift
          SubscriptionEngine.swift
        Providers/
          UsageProvider.swift
          ProviderError.swift
          ClaudeProvider.swift
          CodexProvider.swift
          GrokProvider.swift
          GeminiProvider.swift
        Persistence/
          SQLiteDatabase.swift
          HistoryStore.swift
          LegacyImporter.swift
          SettingsStore.swift
        Services/
          UsageCoordinator.swift
          NotificationService.swift
          LoginItemService.swift
          DiagnosticsExporter.swift
          UpdateController.swift
        Features/
          MenuBar/MenuBarView.swift
          Dashboard/DashboardView.swift
          Dashboard/ProviderDetailView.swift
          Dashboard/SubscriptionReportView.swift
          Settings/SettingsView.swift
          Onboarding/OnboardingView.swift
        Resources/
          Assets.xcassets/
      LLMUsageTests/
        Fixtures/
        Domain/
        Advisor/
        Providers/
        Persistence/
        Services/
      LLMUsageUITests/
        OnboardingUITests.swift
        MenuBarSmokeTests.swift
      scripts/
        generate_app_icons.sh
        build_release.sh
        create_dmg.sh
        notarize.sh
        publish_update.sh
    docs/
      privacy.md
      support.md
      release-checklist.md

---

### Task 1: Preserve Claude's work and scaffold the isolated native project

**Files:**
- Create: NativeApp/project.yml
- Create: NativeApp/Config/Debug.xcconfig
- Create: NativeApp/Config/Release.xcconfig
- Create: NativeApp/Config/LLMUsage.entitlements
- Create: NativeApp/LLMUsage/App/LLMUsageApp.swift
- Create: NativeApp/LLMUsageTests/AppLaunchTests.swift
- Create: NativeApp/LLMUsageUITests/NativeLaunchUITests.swift
- Create: NativeApp/scripts/generate_app_icons.sh
- Create: NativeApp/LLMUsage/Resources/Assets.xcassets/Contents.json
- Create: NativeApp/LLMUsage/Resources/Assets.xcassets/AppIcon.appiconset/Contents.json

**Interfaces:**
- Produces: LLMUsage.xcodeproj, LLMUsage application target, LLMUsageTests unit-test target, LLMUsageUITests UI-test target.
- Consumes: existing assets/llm-usage-icon.png without modifying it.

- [ ] **Step 1: verify and preserve the active implementation**

Run:

    git status --short
    git branch --show-current
    python3 test_llm_usage.py
    python3 test_llm_panel.py
    python3 test_llm_advisor.py

Expected: all three Python suites pass. If status contains uncommitted work, do not create or switch worktrees until the owner has preserved it.

- [ ] **Step 2: create the isolated worktree after capacity-advisor is clean**

Run:

    git worktree add ../LLMUsages-native -b native-macos-app capacity-advisor
    cd ../LLMUsages-native
    git status --short

Expected: empty status on native-macos-app.

- [ ] **Step 3: write the failing native launch test**

Create NativeApp/LLMUsageTests/AppLaunchTests.swift:

    import XCTest
    @testable import LLMUsage

    final class AppLaunchTests: XCTestCase {
        func testProductIdentityIsStable() {
            XCTAssertEqual(AppIdentity.name, "LLM Usage")
            XCTAssertEqual(AppIdentity.bundleIdentifier, "com.biswajitbastia.LLMUsage")
            XCTAssertEqual(AppIdentity.minimumSystemVersion, "13.0")
        }
    }

- [ ] **Step 4: create project.yml and minimal application**

NativeApp/project.yml must define:

    name: LLMUsage
    options:
      bundleIdPrefix: com.biswajitbastia
      deploymentTarget:
        macOS: "13.0"
    packages:
      Sparkle:
        url: https://github.com/sparkle-project/Sparkle
        exactVersion: 2.9.2
    settings:
      base:
        SWIFT_VERSION: 6.0
        SWIFT_STRICT_CONCURRENCY: complete
        MACOSX_DEPLOYMENT_TARGET: 13.0
    targets:
      LLMUsage:
        type: application
        platform: macOS
        sources: [LLMUsage]
        configFiles:
          Debug: Config/Debug.xcconfig
          Release: Config/Release.xcconfig
        settings:
          base:
            PRODUCT_BUNDLE_IDENTIFIER: com.biswajitbastia.LLMUsage
            PRODUCT_NAME: LLM Usage
            GENERATE_INFOPLIST_FILE: YES
            ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon
            CODE_SIGN_ENTITLEMENTS: Config/LLMUsage.entitlements
            ENABLE_HARDENED_RUNTIME: YES
            INFOPLIST_KEY_LSUIElement: YES
            INFOPLIST_KEY_CFBundleDisplayName: LLM Usage
        dependencies:
          - package: Sparkle
            product: Sparkle
          - sdk: libsqlite3.tbd
      LLMUsageTests:
        type: bundle.unit-test
        platform: macOS
        sources: [LLMUsageTests]
        dependencies:
          - target: LLMUsage
      LLMUsageUITests:
        type: bundle.ui-testing
        platform: macOS
        sources: [LLMUsageUITests]
        dependencies:
          - target: LLMUsage

Create NativeApp/LLMUsage/App/LLMUsageApp.swift:

    import SwiftUI

    enum AppIdentity {
        static let name = "LLM Usage"
        static let bundleIdentifier = "com.biswajitbastia.LLMUsage"
        static let minimumSystemVersion = "13.0"
    }

Create NativeApp/LLMUsageUITests/NativeLaunchUITests.swift:

    import XCTest

    final class NativeLaunchUITests: XCTestCase {
        func testMenuBarApplicationLaunches() {
            let app = XCUIApplication()
            app.launch()
            XCTAssertNotEqual(app.state, .notRunning)
        }
    }

    @main
    struct LLMUsageApp: App {
        var body: some Scene {
            MenuBarExtra(AppIdentity.name, systemImage: "chart.bar.fill") {
                Text("Native migration in progress")
                    .padding()
            }
            .menuBarExtraStyle(.window)
        }
    }

Config/Debug.xcconfig:

    CODE_SIGNING_ALLOWED = NO
    ONLY_ACTIVE_ARCH = YES

Config/Release.xcconfig:

    ONLY_ACTIVE_ARCH = NO
    ARCHS = arm64 x86_64
    ENABLE_HARDENED_RUNTIME = YES

Config/LLMUsage.entitlements:

    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict/>
    </plist>

- [ ] **Step 5: generate the asset catalog from the approved icon**

generate_app_icons.sh must use sips to create 16, 32, 128, 256, 512 and 1024 pixel PNGs from ../../assets/llm-usage-icon.png and must fail if the source is absent. AppIcon Contents.json must map the 1x and 2x macOS slots to those files. Copy provider logos and the template menu icon into a ProviderLogos image set and MenuBarIcon template image set.

Run:

    cd NativeApp
    bash scripts/generate_app_icons.sh
    xcodegen generate

Expected: NativeApp/LLMUsage.xcodeproj exists and AppIcon.appiconset contains all ten macOS icon slots.

- [ ] **Step 6: run the test and build**

Run:

    xcodebuild test -project LLMUsage.xcodeproj -scheme LLMUsage -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
    xcodebuild build -project LLMUsage.xcodeproj -scheme LLMUsage -configuration Debug CODE_SIGNING_ALLOWED=NO

Expected: AppLaunchTests passes and build succeeds.

- [ ] **Step 7: commit**

    git add NativeApp
    git commit -m "build: scaffold native macOS app"

---

### Task 2: Define the common domain and shared parity fixtures

**Files:**
- Create: NativeApp/LLMUsage/Domain/ProviderID.swift
- Create: NativeApp/LLMUsage/Domain/UsageModels.swift
- Create: NativeApp/LLMUsage/Domain/AdvisorModels.swift
- Create: NativeApp/LLMUsageTests/Fixtures/provider-snapshots.json
- Create: NativeApp/LLMUsageTests/Fixtures/advisor-cases.json
- Create: NativeApp/LLMUsageTests/Domain/UsageModelTests.swift

**Interfaces:**
- Produces:
  - ProviderID: String, Codable, CaseIterable, Sendable
  - ProviderStatus: String, Codable, Sendable
  - UsageWindow: Codable, Equatable, Identifiable, Sendable
  - UsageSnapshot: Codable, Equatable, Identifiable, Sendable
  - ActivitySample: Codable, Equatable, Sendable
  - ForecastState and UsageForecast
  - TaskSize, ProviderReadiness, RankedProvider, AdvisorSummary

- [ ] **Step 1: write failing decoding and identity tests**

Test exact provider IDs claude, codex, grok and gemini. Decode provider-snapshots.json and assert that Claude has 5h and week windows, Codex has 5h and week, Grok has week, and Gemini has an approximate day window.

- [ ] **Step 1a: run the focused test and observe the expected failure**

Run:

    xcodebuild test -project NativeApp/LLMUsage.xcodeproj -scheme LLMUsage -destination 'platform=macOS' -only-testing:LLMUsageTests/UsageModelTests CODE_SIGNING_ALLOWED=NO

Expected: compile failure because ProviderID, UsageWindow and UsageSnapshot do not exist.

- [ ] **Step 2: implement the domain types**

ProviderID.swift:

    import Foundation

    enum ProviderID: String, Codable, CaseIterable, Sendable {
        case claude, codex, grok, gemini

        var displayName: String {
            rawValue.prefix(1).uppercased() + rawValue.dropFirst()
        }
    }

UsageModels.swift must contain:

    enum ProviderStatus: String, Codable, Sendable {
        case ok, stale, notConnected, error
    }

    struct UsageWindow: Codable, Equatable, Identifiable, Sendable {
        let label: String
        let usedPercent: Double
        let resetsAt: Date?
        let approximate: Bool

        var id: String {
            "\(label)|\(resetsAt?.timeIntervalSince1970.rounded() ?? 0)"
        }
    }

    struct UsageSnapshot: Codable, Equatable, Identifiable, Sendable {
        let provider: ProviderID
        let windows: [UsageWindow]
        let status: ProviderStatus
        let detail: String
        let fetchedAt: Date

        var id: ProviderID { provider }
    }

    struct ActivitySample: Codable, Equatable, Sendable {
        let timestamp: Date
        let provider: ProviderID
        let label: String
        let usedPercent: Double
        let resetsAt: Date?
    }

AdvisorModels.swift must model every value currently emitted by forecast and llm_advisor without UI strings being the source of truth.

- [ ] **Step 3: verify fixture decoding**

Run:

    xcodebuild test -project NativeApp/LLMUsage.xcodeproj -scheme LLMUsage -destination 'platform=macOS' -only-testing:LLMUsageTests/UsageModelTests CODE_SIGNING_ALLOWED=NO

Expected: PASS.

- [ ] **Step 4: commit**

    git add NativeApp/LLMUsage/Domain NativeApp/LLMUsageTests/Domain NativeApp/LLMUsageTests/Fixtures
    git commit -m "feat: define native usage domain"

---

### Task 3: Port the forecasting and capacity advisor with golden parity

**Files:**
- Create: NativeApp/LLMUsage/Advisor/Statistics.swift
- Create: NativeApp/LLMUsage/Advisor/ForecastEngine.swift
- Create: NativeApp/LLMUsage/Advisor/AdvisorEngine.swift
- Create: NativeApp/LLMUsage/Advisor/SubscriptionEngine.swift
- Create: NativeApp/LLMUsageTests/Advisor/StatisticsTests.swift
- Create: NativeApp/LLMUsageTests/Advisor/ForecastEngineTests.swift
- Create: NativeApp/LLMUsageTests/Advisor/AdvisorEngineTests.swift
- Create: NativeApp/LLMUsageTests/Advisor/SubscriptionEngineTests.swift

**Interfaces:**
- Consumes: UsageWindow, UsageSnapshot, ActivitySample and advisor-cases.json.
- Produces:
  - Statistics.percentile(_:p:)
  - Statistics.median(_:)
  - ForecastEngine.burnRate(samples:now:label:)
  - ForecastEngine.forecast(window:samples:now:previousState:)
  - AdvisorEngine.typicalRate(samples:)
  - AdvisorEngine.taskSizes(sampleGroups:)
  - AdvisorEngine.capacity(window:rate:)
  - AdvisorEngine.readiness(windows:rates:now:taskSizes:)
  - AdvisorEngine.rank(_:)
  - SubscriptionEngine.updatePeriods(_:snapshot:)
  - SubscriptionEngine.verdict(peaks:)

- [ ] **Step 1: copy every Python boundary case into Swift tests**

The Swift tests must cover the same constants and boundaries as test_llm_usage.py and test_llm_advisor.py:

    activeRate = 0.5
    minimumIntervals = 8
    sessionGap = 30 * 60
    maximumInterval = 30 * 60
    minimumSessions = 5
    resetDrop = 5.0
    tightMargin = 30 * 60
    resetMatch = 300
    warningPercent = 90
    rearmPercent = 85

Include tests for reset jitter, reset rollover, minimum sample span, hysteresis, safe and unsafe forecasts, quick-fix/feature/long-run percentiles, multi-window minimum capacity, approximate-provider ranking and every verdict boundary.

- [ ] **Step 2: run the focused tests and observe failure**

Run:

    xcodebuild test -project NativeApp/LLMUsage.xcodeproj -scheme LLMUsage -destination 'platform=macOS' -only-testing:LLMUsageTests/Advisor CODE_SIGNING_ALLOWED=NO

Expected: compile failure because the engines do not exist.

- [ ] **Step 3: port the algorithms without changing constants or rounding**

Implement pure Sendable structs. Inject Date as an argument; never read Date.now inside calculation methods. Return nil or learning states for insufficient data rather than throwing. Preserve the Python percentile interpolation and period-jitter semantics exactly.

ForecastEngine public shape:

    struct ForecastEngine: Sendable {
        func burnRate(samples: [ActivitySample], now: Date, label: String) -> Double?
        func forecast(
            window: UsageWindow,
            samples: [ActivitySample],
            now: Date,
            previousState: ForecastState?
        ) -> UsageForecast
    }

- [ ] **Step 4: prove golden parity**

Add one table-driven test that reads advisor-cases.json, computes all outputs, and compares numeric values with accuracy 0.000001. Compare enum states and recommendation order exactly.

Run:

    python3 test_llm_usage.py
    python3 test_llm_advisor.py
    xcodebuild test -project NativeApp/LLMUsage.xcodeproj -scheme LLMUsage -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO

Expected: Python and Swift suites pass.

- [ ] **Step 5: commit**

    git add NativeApp/LLMUsage/Advisor NativeApp/LLMUsageTests/Advisor
    git commit -m "feat: port capacity advisor to Swift"

---

### Task 4: Add SQLite history, completed periods and legacy import

**Files:**
- Create: NativeApp/LLMUsage/Persistence/SQLiteDatabase.swift
- Create: NativeApp/LLMUsage/Persistence/HistoryStore.swift
- Create: NativeApp/LLMUsage/Persistence/LegacyImporter.swift
- Create: NativeApp/LLMUsage/Persistence/SettingsStore.swift
- Create: NativeApp/LLMUsageTests/Persistence/HistoryStoreTests.swift
- Create: NativeApp/LLMUsageTests/Persistence/LegacyImporterTests.swift

**Interfaces:**
- Produces:
  - HistoryStore.append(snapshot:)
  - HistoryStore.samples(provider:label:since:)
  - HistoryStore.pruneSamples(olderThan:)
  - HistoryStore.upsertCompletedPeriod(_:)
  - HistoryStore.completedPeriods(provider:label:limit:)
  - LegacyImporter.importIfNeeded(historyURL:stateURL:)
  - SettingsStore backed by UserDefaults

- [ ] **Step 1: write failing in-memory database tests**

Tests must create SQLiteDatabase(path: ":memory:"). Assert:

- appending the same provider, label, timestamp and reset twice remains one row;
- querying filters provider and label and orders oldest to newest;
- pruning removes only raw samples older than fourteen days;
- completed periods survive pruning and cap at sixty per provider/window;
- malformed legacy JSONL lines are skipped without aborting the import;
- import is idempotent through a migration marker;
- source state.json and history.jsonl remain unchanged.

- [ ] **Step 1a: run persistence tests and observe the expected failure**

Run:

    xcodebuild test -project NativeApp/LLMUsage.xcodeproj -scheme LLMUsage -destination 'platform=macOS' -only-testing:LLMUsageTests/HistoryStoreTests -only-testing:LLMUsageTests/LegacyImporterTests CODE_SIGNING_ALLOWED=NO

Expected: compile failure because SQLiteDatabase, HistoryStore and LegacyImporter do not exist.

- [ ] **Step 2: implement the schema**

Use sqlite3_prepare_v2 and bound parameters only:

    CREATE TABLE IF NOT EXISTS samples (
      ts REAL NOT NULL,
      provider TEXT NOT NULL,
      label TEXT NOT NULL,
      used_pct REAL NOT NULL,
      resets_at REAL NOT NULL DEFAULT 0,
      approximate INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY (ts, provider, label, resets_at)
    );

    CREATE TABLE IF NOT EXISTS completed_periods (
      provider TEXT NOT NULL,
      label TEXT NOT NULL,
      period_end REAL NOT NULL,
      peak REAL NOT NULL,
      PRIMARY KEY (provider, label, period_end)
    );

    CREATE TABLE IF NOT EXISTS metadata (
      key TEXT PRIMARY KEY,
      value TEXT NOT NULL
    );

Database path:

    ~/Library/Application Support/com.biswajitbastia.LLMUsage/history.sqlite3

- [ ] **Step 3: implement legacy import**

Read ~/.cache/llm-usage/history.jsonl line by line with autoreleasepool and JSONDecoder. Map provider strings case-insensitively. Read periods from state.json. Write one metadata row legacy-import-v1 only after the transaction commits.

- [ ] **Step 4: verify persistence and migration**

Run focused persistence tests and then the complete native suite.

Expected: all pass; tests prove the legacy fixture bytes did not change.

- [ ] **Step 5: commit**

    git add NativeApp/LLMUsage/Persistence NativeApp/LLMUsageTests/Persistence
    git commit -m "feat: persist usage history and import legacy data"

---

### Task 5: Port provider parsers against sanitized fixtures

**Files:**
- Create: NativeApp/LLMUsage/Providers/UsageProvider.swift
- Create: NativeApp/LLMUsage/Providers/ProviderError.swift
- Create: NativeApp/LLMUsage/Providers/ClaudeProvider.swift
- Create: NativeApp/LLMUsage/Providers/CodexProvider.swift
- Create: NativeApp/LLMUsage/Providers/GrokProvider.swift
- Create: NativeApp/LLMUsage/Providers/GeminiProvider.swift
- Create: NativeApp/LLMUsageTests/Fixtures/claude-usage.json
- Create: NativeApp/LLMUsageTests/Fixtures/codex-session.jsonl
- Create: NativeApp/LLMUsageTests/Fixtures/grok-log.jsonl
- Create: NativeApp/LLMUsageTests/Fixtures/gemini-logs.json
- Create: NativeApp/LLMUsageTests/Providers/ProviderParserTests.swift

**Interfaces:**
- Produces:

    protocol UsageProvider: Sendable {
        var id: ProviderID { get }
        func detect() async -> ConnectionState
        func fetchUsage(now: Date) async throws -> UsageSnapshot
    }

    enum ConnectionState: Equatable, Sendable {
        case connected
        case notInstalled
        case needsLogin(String)
        case unavailable(String)
    }

- [ ] **Step 1: write parser tests before live access**

Fixtures must be sanitized copies of the shapes used by existing Python tests, never copies of real credentials or personal session content. Assert exact labels, percentages, reset timestamps and approximate flags. Include malformed and schema-change fixtures and assert ProviderError.invalidPayload instead of a crash.

- [ ] **Step 1a: run parser tests and observe the expected failure**

Run:

    xcodebuild test -project NativeApp/LLMUsage.xcodeproj -scheme LLMUsage -destination 'platform=macOS' -only-testing:LLMUsageTests/ProviderParserTests CODE_SIGNING_ALLOWED=NO

Expected: compile failure because the provider adapters and parsers do not exist.

- [ ] **Step 2: implement parser-only initializers**

Each provider exposes internal pure parsers so tests need no home-directory or network access:

    static func parseUsage(data: Data, now: Date) throws -> [UsageWindow]
    static func parseSession(lines: [String]) throws -> [UsageWindow]
    static func parseBilling(lines: [String]) throws -> [UsageWindow]
    static func countRequests(logs: [[GeminiLogEntry]], localDay: String) -> Int

- [ ] **Step 3: preserve current provider semantics**

- Claude keys: five_hour -> 5h, seven_day -> week, seven_day_opus -> opus.
- Codex reads the newest valid rate_limits event and maps 300 minutes to 5h and 10080 to week.
- Grok reads the newest billing: fetched credits config event and uses week for weekly periods.
- Gemini counts local user events for the current local date, calculates against a user-configurable cap and marks the window approximate.

- [ ] **Step 4: verify parsers**

Run:

    xcodebuild test -project NativeApp/LLMUsage.xcodeproj -scheme LLMUsage -destination 'platform=macOS' -only-testing:LLMUsageTests/ProviderParserTests CODE_SIGNING_ALLOWED=NO

Expected: PASS without network or Keychain access.

- [ ] **Step 5: commit**

    git add NativeApp/LLMUsage/Providers NativeApp/LLMUsageTests/Providers NativeApp/LLMUsageTests/Fixtures
    git commit -m "feat: port provider parsers to Swift"

---

### Task 6: Implement live provider access and isolated stale fallback

**Files:**
- Modify: NativeApp/LLMUsage/Providers/ClaudeProvider.swift
- Modify: NativeApp/LLMUsage/Providers/CodexProvider.swift
- Modify: NativeApp/LLMUsage/Providers/GrokProvider.swift
- Modify: NativeApp/LLMUsage/Providers/GeminiProvider.swift
- Create: NativeApp/LLMUsage/Services/UsageCoordinator.swift
- Create: NativeApp/LLMUsage/App/AppEnvironment.swift
- Create: NativeApp/LLMUsageTests/Services/UsageCoordinatorTests.swift

**Interfaces:**
- Consumes: providers, HistoryStore, ForecastEngine, AdvisorEngine.
- Produces: @MainActor UsageCoordinator with snapshots, forecasts, advisor, isRefreshing, lastRefresh and refresh().

- [ ] **Step 1: write coordinator tests with fake providers**

Test:

- four providers refresh concurrently;
- one failure does not suppress three successes;
- failure with a cached snapshot returns stale with an age;
- failure without cache returns error;
- a refresh appends history exactly once;
- a second refresh cancels or joins the first rather than overlapping;
- provider timeout is eight seconds;
- no error string contains accessToken, refreshToken, Authorization or a fixture secret marker.

- [ ] **Step 1a: run coordinator tests and observe the expected failure**

Run:

    xcodebuild test -project NativeApp/LLMUsage.xcodeproj -scheme LLMUsage -destination 'platform=macOS' -only-testing:LLMUsageTests/UsageCoordinatorTests CODE_SIGNING_ALLOWED=NO

Expected: compile failure because UsageCoordinator does not exist.

- [ ] **Step 2: implement live sources**

Claude:

- Query generic password service Claude Code-credentials using SecItemCopyMatching.
- Fall back to ~/.claude/.credentials.json.
- Parse claudeAiOauth accessToken and expiresAt.
- Call https://api.anthropic.com/api/oauth/usage with URLSession and anthropic-beta oauth-2025-04-20.
- Do not refresh OAuth tokens because rotating Claude's refresh token could log out Claude Code.

Codex:

- Search ~/.codex/sessions/*/*/*/rollout-*.jsonl.
- Sort by modification date, inspect the newest five files and select the newest valid rate-limit snapshot.

Grok:

- Read at most the last 1,000,000 bytes of ~/.grok/logs/unified.jsonl.

Gemini:

- Read ~/.gemini/tmp/*/logs.json.
- Obtain the cap from SettingsStore; default 1000 with an approximate label.

- [ ] **Step 3: implement coordinator and timeout**

Use withTaskGroup so providers cannot block each other. Use a Task.sleep race for the eight-second timeout. Marshal state changes onto MainActor. Cache only successful snapshots; stale fallback carries the cached fetchedAt.

- [ ] **Step 4: verify without exposing secrets**

Run native unit tests. Then run a Debug build manually and compare each live provider percentage and reset timestamp with the existing Python --json output. Record only percentages, timestamps and status in docs/release-checklist.md; never paste credential data.

- [ ] **Step 5: commit**

    git add NativeApp/LLMUsage/Providers NativeApp/LLMUsage/Services/UsageCoordinator.swift NativeApp/LLMUsage/App/AppEnvironment.swift NativeApp/LLMUsageTests/Services
    git commit -m "feat: fetch live provider usage natively"

---

### Task 7: Build the native menu-bar experience

**Files:**
- Modify: NativeApp/LLMUsage/App/LLMUsageApp.swift
- Create: NativeApp/LLMUsage/Features/MenuBar/MenuBarView.swift
- Create: NativeApp/LLMUsage/Features/MenuBar/ProviderRow.swift
- Create: NativeApp/LLMUsage/Features/MenuBar/UsageMeter.swift
- Create: NativeApp/LLMUsageTests/Features/MenuBarPresentationTests.swift
- Create: NativeApp/LLMUsageUITests/MenuBarSmokeTests.swift

**Interfaces:**
- Consumes: UsageCoordinator published state.
- Produces: dynamic menu-bar label, popover, refresh, dashboard and settings actions.

- [ ] **Step 1: write presentation tests**

Extract MenuBarPresentation as a pure struct and test:

- worst active percentage is displayed;
- green below 60, orange from 60 through 85, red above 85;
- all-provider failure displays an em dash;
- stale and approximate suffixes are explicit;
- recommendation and readiness disappear while still learning;
- provider rows remain stable in Claude, Codex, Grok, Gemini order.

- [ ] **Step 1a: run presentation tests and observe the expected failure**

Run:

    xcodebuild test -project NativeApp/LLMUsage.xcodeproj -scheme LLMUsage -destination 'platform=macOS' -only-testing:LLMUsageTests/MenuBarPresentationTests CODE_SIGNING_ALLOWED=NO

Expected: compile failure because MenuBarPresentation does not exist.

- [ ] **Step 2: implement the MenuBarExtra label**

Use the approved template image with accessibility label LLM Usage. Show percentage text beside it. Use MenuBarExtra window style. Do not put provider trademarks in the top-level label.

- [ ] **Step 3: implement the popover**

Popover content:

- recommended provider and fallback;
- quick-fix, feature and long-run readiness;
- provider rows with status, each quota window, reset countdown and forecast;
- Refresh, Open Dashboard, Settings and Quit actions;
- loading, empty, stale, provider-error and all-error states.

All controls must have keyboard focus, VoiceOver labels and at least 28 point visual rows with 44 point interaction targets where practical.

- [ ] **Step 4: add deterministic UI launch arguments**

Support -uiFixture healthy, warning, allError and learning. UI tests launch the app with fixtures and assert the popover accessibility tree without reading real user data.

- [ ] **Step 5: verify and commit**

Run unit tests, UI smoke tests and a manual light/dark appearance check.

    git add NativeApp/LLMUsage/App NativeApp/LLMUsage/Features/MenuBar NativeApp/LLMUsageTests/Features NativeApp/LLMUsageUITests/MenuBarSmokeTests.swift
    git commit -m "feat: add native menu bar experience"

---

### Task 8: Build the dashboard, subscription report and settings

**Files:**
- Create: NativeApp/LLMUsage/Features/Dashboard/DashboardView.swift
- Create: NativeApp/LLMUsage/Features/Dashboard/ProviderDetailView.swift
- Create: NativeApp/LLMUsage/Features/Dashboard/HistoryChart.swift
- Create: NativeApp/LLMUsage/Features/Dashboard/SubscriptionReportView.swift
- Create: NativeApp/LLMUsage/Features/Settings/SettingsView.swift
- Create: NativeApp/LLMUsageTests/Features/DashboardPresentationTests.swift

**Interfaces:**
- Consumes: HistoryStore, AdvisorSummary and SettingsStore.
- Produces: main window, provider navigation, historical chart, subscription verdicts and editable local plan settings.

- [ ] **Step 1: write presentation-model tests**

Test:

- report selects the longest billing-relevant window using week, opus, approximate day, then 5h;
- under two periods is not-enough-data;
- cancel, downgrade, keep and upgrade boundaries match Python;
- no configured price shows utilization only;
- plan price shows monthly saving in the configured currency;
- charts aggregate samples without dropping reset boundaries.

- [ ] **Step 1a: run dashboard presentation tests and observe the expected failure**

Run:

    xcodebuild test -project NativeApp/LLMUsage.xcodeproj -scheme LLMUsage -destination 'platform=macOS' -only-testing:LLMUsageTests/DashboardPresentationTests CODE_SIGNING_ALLOWED=NO

Expected: compile failure because dashboard presentation models do not exist.

- [ ] **Step 2: implement the dashboard structure**

Use NavigationSplitView with provider rail plus Report. Provider detail includes:

- current windows;
- on-pace, watch or run-out forecast;
- capacity recommendation and readiness;
- seven- and fourteen-day history;
- instructions, plugins and skills inventory from current system-level paths;
- open-in-editor or Finder actions via NSWorkspace.

Keep all configuration inventory read-only in v1.

- [ ] **Step 3: move plan pricing into native settings**

Settings fields:

- provider plan name;
- monthly price;
- ISO 4217 currency code;
- Gemini daily cap;
- refresh interval, allowed values 60, 300, 600 and 900 seconds;
- alert threshold;
- launch at login;
- automatic update preference.

Import ~/.config/llm-usage/plans.json once, without deleting or rewriting it.

- [ ] **Step 4: verify visual and accessibility states**

Use fixture launch arguments to inspect normal, learning, no-history, stale and all-error dashboards in light and dark modes. Test window widths 760, 920 and 1200 points.

- [ ] **Step 5: commit**

    git add NativeApp/LLMUsage/Features/Dashboard NativeApp/LLMUsage/Features/Settings NativeApp/LLMUsageTests/Features
    git commit -m "feat: add native advisor dashboard"

---

### Task 9: Add actionable notifications, scheduling and launch at login

**Files:**
- Create: NativeApp/LLMUsage/Services/NotificationService.swift
- Create: NativeApp/LLMUsage/Services/LoginItemService.swift
- Modify: NativeApp/LLMUsage/Services/UsageCoordinator.swift
- Modify: NativeApp/LLMUsage/App/AppEnvironment.swift
- Create: NativeApp/LLMUsageTests/Services/NotificationServiceTests.swift
- Create: NativeApp/LLMUsageTests/Services/LoginItemServiceTests.swift

**Interfaces:**
- Produces: NotificationPlanning pure policy, SystemNotificationService, LoginItemService.

- [ ] **Step 1: write policy tests**

Test:

- unsafe forecast alerts once per provider/window/reset period;
- 90 percent alert rearms only after dropping below 85;
- gathering and approximate windows do not produce unsafe alerts;
- provider-switch notification fires once per local day only when the former best loses feature readiness;
- notification bodies contain provider, reason, reset time and fallback;
- authorization denial disables scheduling without repeated prompts.

- [ ] **Step 1a: run notification tests and observe the expected failure**

Run:

    xcodebuild test -project NativeApp/LLMUsage.xcodeproj -scheme LLMUsage -destination 'platform=macOS' -only-testing:LLMUsageTests/NotificationServiceTests -only-testing:LLMUsageTests/LoginItemServiceTests CODE_SIGNING_ALLOWED=NO

Expected: compile failure because NotificationPlanning and LoginItemService do not exist.

- [ ] **Step 2: implement notifications**

Request UNUserNotificationCenter authorization only after the user enables alerts. Use deterministic identifiers derived from provider, label and normalized reset timestamp. Store debounce state in SettingsStore, not in notification text.

- [ ] **Step 3: implement periodic refresh**

Use one coordinator-owned task that sleeps for the configured interval and calls refresh. Cancel it when settings change or the app terminates. Prevent overlapping refresh tasks.

- [ ] **Step 4: implement launch at login**

Wrap SMAppService.mainApp.register and unregister. Surface requires-approval and not-found states in Settings with a button that opens System Settings login items.

- [ ] **Step 5: verify and commit**

Run service tests. Manually enable one test notification and confirm it appears with the app icon. Toggle launch at login on and off and verify SMAppService status.

    git add NativeApp/LLMUsage/Services NativeApp/LLMUsage/App
    git commit -m "feat: add native alerts and login launch"

---

### Task 10: Add onboarding, privacy, diagnostics and recovery

**Files:**
- Create: NativeApp/LLMUsage/Features/Onboarding/OnboardingView.swift
- Create: NativeApp/LLMUsage/Services/DiagnosticsExporter.swift
- Create: NativeApp/LLMUsageTests/Services/DiagnosticsExporterTests.swift
- Create: NativeApp/LLMUsageUITests/OnboardingUITests.swift
- Create: docs/privacy.md
- Create: docs/support.md
- Create: docs/release-checklist.md

**Interfaces:**
- Produces: first-run onboarding and a redacted diagnostics JSON export.

- [ ] **Step 1: write diagnostics redaction tests**

Fixture errors and settings must contain accessToken, refreshToken, Authorization, email-like values and home-directory paths. Assert that exported diagnostics contain none of them, replace the home path with ~, and include only app version, macOS version, architecture, provider status, source availability and last-success age.

- [ ] **Step 1a: run diagnostics tests and observe the expected failure**

Run:

    xcodebuild test -project NativeApp/LLMUsage.xcodeproj -scheme LLMUsage -destination 'platform=macOS' -only-testing:LLMUsageTests/DiagnosticsExporterTests CODE_SIGNING_ALLOWED=NO

Expected: compile failure because DiagnosticsExporter does not exist.

- [ ] **Step 2: implement onboarding**

Four pages:

1. Private by design: local history and no telemetry.
2. Provider detection: show connected, needs login, not installed and approximate.
3. Alerts: explain before requesting permission; allow Not Now.
4. Ready: show the menu-bar icon and Open Dashboard action.

The app must remain usable if every permission is declined.

- [ ] **Step 3: implement recovery actions**

For each provider show exact safe actions:

- Claude: Open Claude Code when login is required.
- Codex: run or open Codex when no recent snapshot exists.
- Grok: run Grok once when billing log is absent.
- Gemini: install or run Gemini CLI and explain approximation.

Never invoke login commands automatically.

- [ ] **Step 4: write commercial trust documents**

privacy.md must state data sources, local storage paths, outbound hosts, credential handling, retention, diagnostics redaction and deletion steps. support.md must contain supported macOS versions, provider limitations, troubleshooting and refund contact flow. release-checklist.md must include provider accuracy evidence, clean-account test and Gatekeeper verification.

- [ ] **Step 5: verify and commit**

Run diagnostics tests and onboarding UI tests.

    git add NativeApp/LLMUsage/Features/Onboarding NativeApp/LLMUsage/Services/DiagnosticsExporter.swift NativeApp/LLMUsageUITests/OnboardingUITests.swift docs
    git commit -m "feat: add onboarding and privacy diagnostics"

---

### Task 11: Integrate secure application updates

**Files:**
- Create: NativeApp/LLMUsage/Services/UpdateController.swift
- Modify: NativeApp/LLMUsage/App/AppEnvironment.swift
- Modify: NativeApp/LLMUsage/Features/Settings/SettingsView.swift
- Modify: NativeApp/project.yml
- Create: NativeApp/LLMUsageTests/Services/UpdateControllerTests.swift

**Interfaces:**
- Produces: UpdateChecking protocol, SparkleUpdateController and Check for Updates action.

- [ ] **Step 1: write update-controller tests**

Use a fake UpdateChecking implementation. Assert Settings invokes check once, disables the button while checking, restores it on completion and never blocks app launch when the update service is unavailable.

- [ ] **Step 1a: run update tests and observe the expected failure**

Run:

    xcodebuild test -project NativeApp/LLMUsage.xcodeproj -scheme LLMUsage -destination 'platform=macOS' -only-testing:LLMUsageTests/UpdateControllerTests CODE_SIGNING_ALLOWED=NO

Expected: compile failure because UpdateChecking and SparkleUpdateController do not exist.

- [ ] **Step 2: implement Sparkle controller**

Wrap SPUStandardUpdaterController behind UpdateChecking. Initialize it after the first window is ready. Do not perform an automatic check on the first app launch. Respect the user's automatic-update preference.

- [ ] **Step 3: require release-time update configuration**

project.yml must map:

    INFOPLIST_KEY_SUFeedURL: $(UPDATE_BASE_URL)/appcast.xml
    INFOPLIST_KEY_SUPublicEDKey: $(SPARKLE_PUBLIC_KEY)

Debug configuration uses an inert local feed and disables automatic checks. Release scripts must reject empty UPDATE_BASE_URL and SPARKLE_PUBLIC_KEY before archiving.

- [ ] **Step 4: verify and commit**

Run unit tests and a local appcast test signed with a disposable development Sparkle key.

    git add NativeApp/LLMUsage/Services/UpdateController.swift NativeApp/LLMUsage/Features/Settings/SettingsView.swift NativeApp/LLMUsage/App/AppEnvironment.swift NativeApp/project.yml NativeApp/LLMUsageTests/Services/UpdateControllerTests.swift
    git commit -m "feat: add secure app updates"

---

### Task 12: Build, sign, notarize and package the universal DMG

**Files:**
- Create: NativeApp/scripts/build_release.sh
- Create: NativeApp/scripts/create_dmg.sh
- Create: NativeApp/scripts/notarize.sh
- Create: NativeApp/scripts/publish_update.sh
- Modify: docs/release-checklist.md

**Interfaces:**
- Produces:
  - build/LLM Usage.app
  - build/LLM-Usage-VERSION.dmg
  - build/LLM-Usage-VERSION.zip
  - signed appcast.xml

- [ ] **Step 1: make every release script fail closed**

Scripts must use set -euo pipefail and require explicit values:

    VERSION
    BUILD_NUMBER
    DEVELOPER_ID_APPLICATION
    NOTARY_PROFILE
    UPDATE_BASE_URL
    SPARKLE_PUBLIC_KEY
    SPARKLE_PRIVATE_KEY_FILE

Reject non-semantic VERSION, nonnumeric BUILD_NUMBER, missing files and an unclean git worktree.

- [ ] **Step 2: implement universal release archive**

build_release.sh:

1. run Python tests;
2. generate Xcode project and icons;
3. run native unit and UI smoke tests;
4. archive Release with ARCHS arm64 x86_64 and ONLY_ACTIVE_ARCH NO;
5. export Developer ID application;
6. verify with codesign --verify --deep --strict --verbose=2;
7. assert lipo -archs contains both arm64 and x86_64.

- [ ] **Step 3: implement deterministic DMG creation**

create_dmg.sh creates a staging directory containing LLM Usage.app and a symlink to /Applications, then invokes hdiutil create with a volume name LLM Usage and output LLM-Usage-VERSION.dmg. Sign the DMG using the same Developer ID Application identity and verify its signature.

- [ ] **Step 4: implement notarization**

notarize.sh:

    xcrun notarytool submit "build/LLM-Usage-$VERSION.dmg" \
      --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "build/LLM-Usage-$VERSION.dmg"
    xcrun stapler validate "build/LLM-Usage-$VERSION.dmg"
    spctl --assess --type open --context context:primary-signature \
      --verbose=4 "build/LLM-Usage-$VERSION.dmg"

The script exits nonzero on any rejected or invalid status.

- [ ] **Step 5: implement update publication**

Zip the notarized app, use Sparkle generate_appcast with SPARKLE_PRIVATE_KEY_FILE, verify the generated enclosure signature and copy only the zip and appcast to a publish directory. Never place the private key in the repository or build output.

- [ ] **Step 6: verify on a clean macOS account**

Acceptance:

- no Gatekeeper bypass instructions are required;
- drag-to-Applications works;
- first launch completes without Python or SwiftBar;
- launch at login is user-controlled;
- Claude, Codex and Grok match live source values;
- Gemini is visibly approximate;
- no credentials appear in Console or diagnostics;
- updater finds a signed test update;
- uninstall instructions remove app support data only when the user chooses.

- [ ] **Step 7: commit**

    git add NativeApp/scripts docs/release-checklist.md
    git commit -m "build: add notarized macOS release pipeline"

---

### Task 13: Remove migration blockers and prepare the paid v1 release

**Files:**
- Modify: README.md
- Modify: docs/privacy.md
- Modify: docs/support.md
- Modify: docs/release-checklist.md
- Create: docs/provider-support.md
- Create: docs/migration-from-swiftbar.md

**Interfaces:**
- Produces: customer-ready documentation and a go/no-go release record.

- [ ] **Step 1: run the complete regression matrix**

Run:

    python3 test_llm_usage.py
    python3 test_llm_panel.py
    python3 test_llm_advisor.py
    xcodebuild test -project NativeApp/LLMUsage.xcodeproj -scheme LLMUsage -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
    git diff --check

Expected: zero failures and no whitespace errors.

- [ ] **Step 2: document provider truth**

provider-support.md must name, for each provider:

- exact data source;
- whether it is live, cached or approximate;
- login recovery;
- supported plan types;
- known limitations;
- last live verification date.

Do not claim support for a provider or plan that was not verified.

- [ ] **Step 3: document migration and rollback**

migration-from-swiftbar.md must explain:

- how history imports automatically;
- how to disable the SwiftBar plugin without deleting it;
- how to restore the old plugin if needed;
- where the native database lives;
- how to export diagnostics;
- how to remove native data.

- [ ] **Step 4: complete the release gate**

Go only when:

- all tests pass;
- live Claude and Codex accuracy is confirmed;
- no unresolved P0 or P1 defect exists;
- app is signed, notarized and universal;
- privacy and support pages are published;
- purchase delivery and refund email have been tested;
- one fresh user completes installation without developer assistance.

If any gate fails, record it in release-checklist.md and do not publish the paid build.

- [ ] **Step 5: commit**

    git add README.md docs
    git commit -m "docs: prepare native macOS paid release"

---

## Final integration and branch handoff

- [ ] Rebase or merge the latest completed capacity-advisor branch into native-macos-app only if native work began from an earlier commit.
- [ ] Resolve by preserving both histories; never delete Python behavior to simplify a conflict.
- [ ] Run the complete Python and Swift test matrix after integration.
- [ ] Review git diff --stat and git status --short for unexpected files.
- [ ] Keep the Python/SwiftBar implementation for at least one native release as a rollback and parity oracle.
- [ ] Merge native-macos-app to main only after the paid-v1 release gate passes.

## Explicitly deferred from v1

- App Store distribution and App Sandbox.
- Windows or Linux applications.
- Team accounts, cloud sync and centralized administration.
- Prompt, transcript or source-code collection.
- Automatic editing or synchronization of CLAUDE.md, AGENTS.md, MCP, plugin or skill configuration.
- Community rankings or public usage profiles.
- Subscription billing.
- Complex DRM or always-online license checks.
- Removing the Python implementation before native stability is proven.
