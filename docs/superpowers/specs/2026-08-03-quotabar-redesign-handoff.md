# QuotaBar "Enterprise Redesign" — implementation handoff

**Source of truth:** the interactive prototype `QuotaBar Redesign.dc.html` in the
Claude Design project *QuotaBar enterprise redesign*
(<https://claude.ai/design/p/5c9cb9ab-ed09-40e5-a214-2a628ccdc1ab?file=QuotaBar+Redesign.dc.html>).

A copy of that file — with the four provider logos it references — is checked in
beside this document at
`docs/superpowers/specs/redesign-prototype/QuotaBar Redesign.dc.html`.
Read it. It is the authority on anything this document leaves ambiguous: every
inline `style="…"` carries the exact pixel and colour values, and the
`renderVals()` script at the bottom carries the sample data, the zone function
and the state machine for every clickable surface. It will not *render* offline
(its `<x-dc>` runtime, `support.js`, is not included), and it does not need to —
read it as source.

Every measurement, colour and string in this document was read out of that file.
Where this document and the prototype disagree, **the prototype wins** — except
for the five deliberate deviations listed in §11, which exist because the
prototype is an HTML mock and the product is a native macOS app.

**Mandate:** reproduce the prototype *identically*, and implement every feature it
depicts that the app does not yet have. Nothing in the prototype is decoration to
be skipped. Nothing already shipped may be dropped to make the redesign fit.

---

## 0. The repo, and how to build it

```
/Users/biswajitbastia/Desktop/ML_AI/LLMUsages-native      # git worktree, branch: context-ledger
  NativeApp/
    project.yml            XcodeGen spec — SOURCE OF TRUTH for the Xcode project
    QuotaBar/              53 Swift sources, ~7k lines
    QuotaBarTests/         336 XCTest methods + JSON/JSONL fixtures
    QuotaBarUITests/       3 XCUITest files, driven by -uiFixture
    Config/                Info.plist, Debug/Release.xcconfig, entitlements
```

```bash
cd NativeApp
xcodegen generate                       # after adding/removing any source file
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' -only-testing:QuotaBarTests CODE_SIGNING_ALLOWED=NO
```

`project.yml` declares `sources: [QuotaBar]` — a directory glob. New files under
`NativeApp/QuotaBar/` need no manifest edit, only a re-run of `xcodegen generate`.

### Hard constraints

| Constraint | Consequence |
|---|---|
| `SWIFT_VERSION: 6.0`, `SWIFT_STRICT_CONCURRENCY: complete` | No implicit cross-actor capture. Every new model type is `Sendable`; every new view model is `@MainActor`. |
| `MACOSX_DEPLOYMENT_TARGET: 13.0` | **No macOS 14+ API.** No `@Observable`, no `.onChange(of:) { old, new in }`, no `NavigationSplitView` inspector, no `ContentUnavailableView`, no `.scrollBounceBehavior`. Keep the existing single-parameter `.onChange(of:) { newValue in }` form. |
| One SPM dependency (Sparkle 2.9.2) + `libsqlite3.tbd` | **Add no packages.** Charts (`import Charts`) is a system framework and is already in use. |
| `LSUIElement: true` | Menu-bar-only app. There is no Dock icon and no main menu to hang commands from. |
| No SwiftLint / swift-format config exists | Match the surrounding style by hand: doc comments that explain *why*, presentation logic kept out of views. |

### The architectural rule this codebase actually enforces

Wording, colour choice and ordering live in **pure, `Equatable` presentation
structs** (`MenuBarPresentation`, `SubscriptionReportPresentation`,
`ContextPresentation`) so they can be unit-tested with no running app. Views
render those structs verbatim and decide nothing.

**Every new screen in this redesign must follow that rule.** If you find yourself
writing `if percent > 60` inside a `body`, stop and move it into a presentation
type.

---

## 1. Design tokens

### 1.1 Colour

Replace the contents of `NativeApp/QuotaBar/Features/Palette.swift`. The existing
`RGB` struct (with its `blended(into:amount:)` round-half-to-even parity maths)
stays; the token values change.

```swift
enum Palette {
    // Surfaces
    static let background      = RGB(0x101216)  // dashboard canvas          (was 0x14161C)
    static let windowChrome    = RGB(0x14161C)  // settings + onboarding window
    static let popover         = RGB(0x181B23)  // popover body, rendered at 0.92 alpha
    static let cardFill        = 0.035          // white overlay alpha
    static let cardStroke      = 0.07           // white overlay alpha
    static let cardHoverFill   = 0.055
    static let cardHoverStroke = 0.12
    static let groupFill       = 0.04           // settings group card
    static let railFill        = 0.025
    static let hairline        = 0.06           // white overlay alpha
    static let rowSeparator    = 0.05
    static let track           = 0.07           // bar track

    // Text
    static let foreground = RGB(0xECEEF2)  // primary
    static let secondary  = RGB(0xB6BAC2)  // footer actions, body copy
    static let tertiary   = RGB(0x969BA6)  // sub-labels, units
    static let faint      = RGB(0x6A7078)  // captions, axis labels, timestamps
    static let bulletText = RGB(0xDFE2E8)  // onboarding body

    // Semantics
    static let accent = RGB(0x3CC5AB)      // teal                    (was 0x35C4A8)
    static let ok     = RGB(0x37B992)      // on pace                 (was 0x4CD964)
    static let watch  = RGB(0xE2A13D)      // caution / recoverable   (was 0xFFB340)
    static let over   = RGB(0xE35D55)      // critical                (was 0xE8483F)
    static let unknown = RGB(0x4A4E58)     // unchanged
    static let systemBlue = RGB(0x3478F6)  // onboarding primary button

    // App mark gradient: 160°, RGB(0x2EA78F) → RGB(0x1F7F6C)
}
```

Accent tint recipes, used verbatim throughout:

| Use | Recipe |
|---|---|
| Advisor / recommended banner | fill `accent @ 0.09` (popover) or `0.08` (dashboard), stroke `accent @ 0.22` (popover) / `0.20` (dashboard) |
| Accent chip | fill `accent @ 0.12`, or `0.14` for the capacity chip; text `accent` |
| Critical chip | fill `over @ 0.12`; text `over` |
| Watch card | fill `watch @ 0.08`, stroke `watch @ 0.25`; label + value `watch` |
| Status chip (onboarding) | Connected: fill `ok @ 0.13`; Needs login: fill `watch @ 0.13` |
| Provider detail pill | fill = pill colour @ `0.14` (the prototype writes `+'24'`, i.e. hex alpha 0x24 = 36/255) |
| Toggle on / off | `ok` / `white @ 0.14` |
| Segmented selected | `white @ 0.16` (settings) or `white @ 0.12` (tabs) |

Brand colours are **unchanged** and must stay byte-identical — they are asserted
against a fixture (§10):
`claude #D97757 · codex #10A37F · grok #63636D · gemini #4C8DF6`.

### 1.2 The zone function — replaces the 16-segment ramp

The rainbow gauge is gone. One bar, one colour, chosen by zone:

```swift
/// The capacity bar's colour. `threshold` is the user's alert threshold, so the
/// red zone always begins exactly where the app has promised to warn them.
static func zone(percent: Double, threshold: Double) -> RGB {
    if percent >= threshold { return over }
    if percent >= 60        { return watch }
    return ok
}
```

Note the dependency: **the bar colour now follows the user's alert-threshold
setting**, not a compile-time constant. Thread the threshold from `SettingsStore`
into the presentation layer; do not read `SettingsStore` from a view.

Delete `Palette.ramp`, `Palette.gaugeSegments(percent:)`, `Palette.segmentCount`
and `Palette.dangerThreshold`. They have exactly one caller each (`UsageMeter`)
plus tests — see §10 for the test fallout, which you **must** handle, not
suppress. `Palette.dots` is unused outside `Palette.swift`; delete it too.
Keep `Palette.statusDot(percent:)` — the Overview "Next resets" list uses it —
but rebuild it on `zone(percent:threshold:)` so a dot and a bar can never
disagree.

### 1.3 Type

System font throughout (SF Pro Text). **Every number is tabular** —
`.monospacedDigit()` on every percentage, price, countdown, token count and
clock time, without exception. The prototype sets
`font-variant-numeric: tabular-nums` on all of them.

Weights map: `400 → .regular`, `500 → .medium`, `600 → .semibold`, `700 → .bold`.

Sizes are given in points at each use site below. Use `.system(size:weight:)`
rather than semantic styles (`.callout`, `.caption`) — the prototype's scale does
not line up with the semantic ramp, and mixing the two is what makes the current
build look inconsistent.

Monospaced section labels (`ui-monospace, Menlo`) appear **only in the prototype's
own annotation chrome** ("1 · MENU-BAR POPOVER — …"). They are not part of the
product. Do not ship them.

### 1.4 The capacity bar

This one component replaces `UsageMeter` and appears on five screens. Build it
once as `CapacityBar` in `Features/CapacityBar.swift`.

```
┌──────────────────────────────────────────────┐  container: height H
│  ▓▓▓▓▓▓▓▓▓▓▓▓░░░░░░░░░░░░░░░│               │  track:  inset I vertically, radius 3
│  └── fill ──┘└── ghost ────┘└─ tick         │  ghost:  width = projected%, colour @ 0.26
└──────────────────────────────────────────────┘  fill:   width = used%,     colour @ 1.0
                                                  tick:   1px, white @ 0.30, FULL height H
```

| Site | H | I |
|---|---|---|
| Popover window row | 12 | 3 |
| Overview provider card | 12 | 3 |
| Provider detail window card | 14 | 4 |

- Track: `white @ 0.07`, radius 3.
- Ghost is drawn **under** the fill, from the same left edge, so it reads as the
  fill's future extension rather than a separate bar.
- Ghost is omitted when there is no forecast: `projected == nil`, or the window is
  `approximate` (see §5.4 — Gemini never gets a ghost).
- Tick sits at `threshold%` and spans the container's full height, overshooting
  the track top and bottom. It is drawn last, above fill and ghost.
- Colour for fill *and* ghost is `Palette.zone(percent: used, threshold:)` — the
  ghost never has its own zone colour, only reduced opacity.
- `.accessibilityHidden(true)`: the row states the number in words already. Keep
  the existing merged-row accessibility label pattern from `MenuBarView`.

The context-page cost bars are a *different, simpler* component: 130 × 5, radius
3, track `white @ 0.07`, fill `accent @ 0.6`, no ghost and no tick.

The subscription utilisation bar is a *third*: flexible width × 6, radius 3,
track `white @ 0.07`, average fill `RGB(0x969BA6) @ 0.5`, and a peak marker —
2 × 10, radius 1, `#ECEEF2`, offset 2 above the track, positioned at `peak%`.

---

## 2. Screen 1 — menu-bar popover

`Features/MenuBar/MenuBarView.swift`. Width **364** (was 340), padding 14,
vertical gap 12. Surface `popover @ 0.92` over a material blur, stroke
`white @ 0.09`, radius 14, shadow `0 22 60 black @ 0.6`.

macOS draws the popover's own chrome for `MenuBarExtra(.window)`. Do not try to
paint the shadow and outer radius yourself; set the background material and let
the system frame it.

### 2.1 Advisor card (new — currently two bare lines of text)

Fill `accent @ 0.09`, stroke `accent @ 0.22`, radius 10, padding 11 vertical /
12 horizontal, internal gap 8.

```
Use Codex now   [≈9h left at your pace]
Fallback Grok ≈6h · from your typical session lengths
[quick fix ✓] [feature ✓] [long run ✕]
```

- Headline `14 / .bold / foreground`, baseline-aligned with the chip.
- Capacity chip `11 / .semibold / accent` on `accent @ 0.14`, radius 5, padding
  2 × 7, tabular. Text: `"≈\(hours) left at your pace"`.
- Fallback line `11 / .regular / tertiary`:
  `"Fallback \(name) ≈\(hours) · from your typical session lengths"`.
- Readiness chips `10 / .semibold`, radius 5, padding 3 × 8, gap 6. Ready → accent
  on `accent @ 0.12`. Not ready → `over` on `over @ 0.12`. Unknown → `tertiary` on
  `white @ 0.07`.
  Labels are `TaskSize.rawValue` + `" ✓"` / `" ✕"` / `" ?"`. **Note the mark
  change: `✕` (U+2715), not the `✗` the current `readinessSummary` emits.**

When `isLearning` (no `advisor.taskSizes`), the card collapses to a single
`11 / tertiary` line "Learning your pace…" with the same fill and stroke.

`MenuBarPresentation.readinessSummary` — the single joined string — is superseded
by the chip array. Keep the property (`ProviderDetailView` and its tests use it)
but add `readinessChips: [(TaskSize, Readiness)]` in `TaskSize.allCases` order.

### 2.2 Provider block

```
[▣] Claude                                   95%
    5h    ▓▓▓▓▓▓▓▓░│      95%      in 45m
          Empty in ~40m — 39m before reset
    week  ▓▓▓▓░░░░░│      64%       in 4d
          On pace · 12% spare at reset
    ───────────────────────────────────────────  ← hairline, except after the last provider
```

- Header: `ProviderMark(size: 18→20, radius 6)` · name `13 / .semibold /
  foreground` · spacer · worst percent `13 / .bold`, tabular, **zone-coloured**.
- Window rows are indented 28 from the block's leading edge.
- Row grid, gap 8: label `34pt fixed / 11 / tertiary` · bar (flexible) ·
  percent `38pt trailing / 11 / .semibold / foreground` tabular ·
  reset `52pt trailing / 10 / tertiary` tabular, text `"in 45m"`.
- Forecast note on its own line beneath, `10.5 / noteColour` (§5.3).
- Separator `white @ 0.06`, 1px, `padding(.top, 4)`, after every provider but the
  last.

The current 44pt label column, 48pt percent column and `"resets in …"` caption
line all change. Reuse `UsageCoordinator.shortDuration` for the countdown; the
prefix becomes `"in "` in the popover and `"resets in "` on the dashboard.

### 2.3 Footer

One row, gap 14: `"Updated 1m ago"` `10 / faint`, flexible · `Refresh` ·
`Dashboard` · `Settings` all `11 / .medium / secondary` · `Quit`
`11 / .medium / faint`. Keep `.buttonStyle(.plain)`, keep `SettingsOpener` for
Settings, keep the existing accessibility labels.

### 2.4 Empty / error state — **new**

Replaces the current bare `"No providers detected"`.

```
No usage data yet
QuotaBar reads what your CLIs already keep — nothing to paste.
─────────────────────────────────────────────────
[▣] Claude                              [Needs login]
    Open Claude Code and sign in — QuotaBar reads its token
[▣] Codex                              [Not installed]
    codex CLI not found on PATH
─────────────────────────────────────────────────
Checked 10s ago            Refresh            Quit
```

- Title `13 / .semibold / foreground`; subtitle `11 / tertiary`, pulled up 6.
- Row: mark at **opacity 0.55** · name `13 / .semibold` over hint
  `10.5 / faint` · chip `10 / .semibold`, radius 5, padding 3 × 8.
- Chips by `ConnectionState`: `.needsLogin` → "Needs login", `watch` on
  `watch @ 0.13`. `.notInstalled` → "Not installed", `tertiary` on
  `white @ 0.07`. `.unavailable` → "Unavailable", `watch` on `watch @ 0.13`.
- The hint comes from the existing `RecoveryAction.instruction(for:state:)` in
  `Providers/UsageProvider.swift`. **Do not write new copy** — that function is
  the app's single source of recovery wording and is already used by
  `ProviderDetailView`. If a state produces `nil`, fall back to
  `snapshot.detail`.
- This state needs `ConnectionState` per provider in the popover.
  `AppEnvironment.detectProviders()` already returns
  `[ProviderID: ConnectionState]`; it is currently only awaited by onboarding.
  Cache it on `AppEnvironment` as `@Published var connectionStates` and refresh
  it alongside each usage refresh.

### 2.5 Menu-bar item — **new: four visual states**

`MenuBarLabel` in `App/QuotaBarApp.swift`. Replace the template-rendered
`Image("MenuBarIcon")` with three drawn bars, so the zone colour is under our
control:

- Three rounded rects, width 3, radius 1, heights 5 / 8 / 11, gap 1.5, bottom-aligned.
- Percent text `12 / .semibold`, tabular, gap 5 from the bars.

| State | Bars + text | Background |
|---|---|---|
| Calm (worst < 60) | `foreground @ 0.9` / `#ECEEF2` | none |
| Caution (worst ≥ 60) | `watch` | none |
| Critical (worst ≥ threshold **or** any forecast `.unsafe`) | `over` | `over @ 0.16`, radius 5, padding 3 × 7 |
| No data | `foreground @ 0.4` / `tertiary`, text `"—"` | none |

The `"95% !"` suffix that currently signals an unsafe forecast is retired — the
critical background carries that meaning now. Update
`MenuBarPresentation.accessibilityLabel` to keep saying "running out before
reset", since colour alone must not carry it.

Two things to get right:
1. Colour in a menu-bar item defeats macOS's automatic template inversion. Use
   `.renderingMode(.original)` semantics (i.e. plain coloured shapes, no
   template image) and verify legibility in **both** light and dark menu bars,
   and with "Reduce transparency" on.
2. `MenuBarDisplayMode` (§6, new setting) gates what is drawn: `.iconAndPercent`
   (both), `.icon` (bars only — zone colour still applies), `.percent` (text
   only). The critical background applies in all three.

Keep `Assets.xcassets/MenuBarIcon.imageset` — it is the fallback if drawn shapes
misbehave under some accessibility setting, and `ReadmeSnapshotTests` may want
it. The stale `llm-usage-menubar-template.png` in that folder is not referenced
by `Contents.json`; leave it or delete it, but do not wire it up.

### 2.6 Notifications

Wording in the prototype, to be matched exactly in `NotificationPlanning`:

| Kind | Title | Body |
|---|---|---|
| Threshold / running out | `Claude · 5-hour window at 85%` | `On pace to run out 39 minutes before reset. Codex has ≈9h available — switch now to stay unblocked.` |
| Reset (**new**) | `Claude reset — window is fresh` | `The 5-hour window reset with 0% used. Safe to move long-running work back to Claude.` |

Changes to `Services/NotificationService.swift`:
- Title separator becomes `" · "` and the window gets a spoken name — `"5h"` →
  `"5-hour window"`, `"week"` → `"weekly window"`, `"opus"` → `"Opus window"`,
  `"~day"` → `"daily window"`. Put that mapping on `UsageWindow` (or a small
  `WindowLabel` helper) so the dashboard's `"5-HOUR WINDOW"` card title and the
  Overview's `"Claude · 5-hour window"` reset row read from the same source.
- Running-out body: lead time in **minutes when under an hour** ("39 minutes",
  not "39m") — this is prose, not a chip. Then the fallback clause naming its
  capacity: `"\(fallback) has ≈\(hours) available — switch now to stay
  unblocked."` Reuse the existing `fallback(besides:advisor:)`, which already
  refuses to recommend an approximate provider.
- New `Kind.reset`. Fires once per provider per billing period, when a window
  that was previously tracked drops below 5% used with its reset time advanced.
  `ForecastEngine.resetDrop` / `.resetAdvance` already define "a reset happened";
  reuse them rather than inventing a second rule. Add `notifiedReset` to
  `AlertRecord` (`Persistence/SettingsStore.swift`) — it is `Codable` with
  defaulted properties, so old stored state decodes unchanged.
- Every alert must additionally respect the new per-provider alert toggle (§6).
  The existing guarantees hold and are covered by tests: never on an approximate
  window, never while `.gathering`, at most one per provider per reset window.

---

## 3. Screen 2 — dashboard

`Features/Dashboard/DashboardView.swift`. Window **1080 × 700** (`.defaultSize`
in `QuotaBarApp.swift`, currently 920 × 600), `minWidth: 960, minHeight: 600`.
Canvas `background`. Keep `.preferredColorScheme(.dark)`.

### 3.1 Rail — width **224** (was 210)

Fill `white @ 0.025`, trailing border `white @ 0.07`.

```
[▣] QuotaBar                    [v2.1]     ← app tile 26, radius 7, gradient; name 14/.bold;
                                             version badge 9/.semibold/faint, 1px white@0.10
[⊞] Overview                                 border, radius 4, padding 1 × 5

PROVIDERS                                  ← 10/.bold, tracking 0.09em, faint, pad 14/18/6
[▣] Claude                          95%
[▣] Codex                           28%
[▣] Grok                            34%
[▣] Gemini                         ~41%

INSIGHTS
[$ ] Subscriptions
[{}] Context

                    (spacer)
─────────────────────────────────────────  ← top border white @ 0.06
Settings                    Updated 1m ago
```

- Rows: padding 7 vertical / 10 horizontal, radius 7, outer padding
  `0 / 8 / 2`. Selected fill `white @ 0.07` for providers and Insights,
  `accent @ 0.14` for Overview. Label `13`, `.semibold` when selected else
  `.regular`.
  **The current 3pt leading accent bar and brand-tinted selection are replaced by
  the flat filled pill.**
- Provider row: `ProviderMark(size: 20, radius 6)`, name, spacer, worst percent
  `12`, tabular, zone-coloured. **The trailing status dot is removed** — the
  percent is already zone-coloured, and two colour signals in one row is one too
  many.
- Glyph tiles for Overview / Subscriptions / Context: 20 × 20, radius 6,
  `white @ 0.08`. Overview is a 2 × 2 grid of `#B6BAC2` squares (radius 1, gap 2,
  inset 5). Subscriptions is `$`, Context is `{}`, both `11 / .bold / #B6BAC2`.
- Footer row: padding 12 / 18. `"Settings"` `11 / tertiary` — make it a real
  `SettingsOpener` button. `"Updated 1m ago"` `10 / faint`, from
  `coordinator.lastRefresh`.

**Navigation restructure.** The rail loses its four standalone context entries
(Skills / Plugins / MCP servers / Instructions); they become tabs *inside* the
Context page (§3.5). `DashboardView.Selection` becomes:

```swift
private enum Selection: Hashable { case overview, provider(ProviderID), report, context }
```

`.overview` is the launch selection (currently `.provider(.claude)`).
`DashboardView.title(for kind:)` moves to the Context page's tab strip.

### 3.2 Overview — **new screen**

`Features/Dashboard/OverviewView.swift` + `OverviewPresentation.swift`.
Content padding 24, vertical gap 16.

**Header.** `"Overview"` `21 / .bold` · spacer · current date+time
`11 / faint`, format `"Monday 3 August · 9:41"` (`EEEE d MMMM · H:mm`, user
locale). Drive it from the same `now` tick the rest of the dashboard uses.

**Recommended banner.** Fill `accent @ 0.08`, stroke `accent @ 0.20`, radius 12,
padding 16, gap 14.

- Left column, gap 4:
  - `"RECOMMENDED NOW"` `11 / .semibold`, tracking 0.06em, accent.
  - Row: mark 26 (radius 7) · name `20 / .bold` · chip
    `"≈9h of your typical work"` `12 / .semibold / accent` on `accent @ 0.14`,
    radius 5, padding 2 × 8, tabular.
  - Sub `12 / tertiary`:
    `"Fallback \(name) ≈\(hours) · \(worstProvider)'s \(label) window is forecast
    to run dry \(lead) before reset"`. The second clause appears only when some
    window is `.unsafe`; otherwise state the tightest window's spare instead.
- Right column: the three readiness chips stacked, gap 5, `10 / .semibold`,
  radius 5, padding 3 × 9, centre-aligned.
- When `isLearning`: banner shows `"Learning your pace…"` and no chips.

**Provider cards.** 2-column grid, gap 14. Card `white @ 0.035`, stroke
`white @ 0.07`, radius 12, padding 14 / 16, internal gap 9. Hover raises fill to
`0.055` and stroke to `0.12` — implement with `.onHover`. The whole card is a
button that selects that provider.

```
[▣] Claude                        95%     ← mark 22, name 14/.semibold, worst 18/.bold zone
▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓░│                     ← capacity bar, H12
Empty in ~40m — 39m before reset  resets in 45m
```

Bottom row: note `11 / noteColour` (§5.3) · spacer · `"resets in 45m"`
`11 / faint`, tabular. Both derive from the provider's **worst** window.

Unavailable providers still get a card: name, the `RecoveryAction` hint in place
of the note, no bar, and `"—"` for the percent.

**Bottom row.** Grid `1.2fr / 1fr`, gap 14, same card treatment.

*Next resets* — title `12 / .bold`, then one row per upcoming reset across all
providers and windows, **ascending by time**:
`"45m"` `40pt / 12 / .semibold` tabular · dot 6 × 6 `Palette.statusDot` ·
label `12 / secondary` `"Claude · 5-hour window"` · `"10:26"`
`11 / faint` tabular, right-aligned. Use the spoken window names from §2.6.
Clock format `H:mm` for today, weekday abbreviation (`"Thu"`) beyond ~24h.

*Spend at a glance* — title `12 / .bold`; `"$150"` `26 / .bold` tabular +
`"/mo across 3 plans"` `12 / tertiary`, baseline-aligned;
`"≈ $30/mo recoverable — Grok is barely used"` `12 / watch`;
`"Review subscriptions →"` `11 / .semibold / accent`, a button selecting
`.report`.

Both numbers come from the new totals in §7.1. **If no plan price is configured,
show the existing honest fallback** — "Add your plan prices in Settings to see
what each one costs you." — never a `$0`.

### 3.3 Provider detail

`Features/Dashboard/ProviderDetailView.swift`. Padding 24, gap 16.

**Header.** mark 32 (radius 9) · name `24 / .bold` · status pill
`12 / .semibold`, padding 4 × 10, radius 6, text colour = pill colour, fill =
pill colour @ 0.14 · spacer · provenance `11 / faint`.

Pill text is the existing `pillText` logic; keep it. Provenance is new:
`"Measured · updated 1m ago"` — first word from §5.5.

**Window cards.** `HStack(spacing: 14)`, each `.frame(maxWidth: .infinity)`.
Card radius 12, padding 16, gap 10.

```
5-HOUR WINDOW                      resets in 45m   ← 11/.bold tracking .07em faint | 11/tertiary
95%                                                ← number 38/.bold lh1 tabular, unit 15/.semibold tertiary
▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓│                               ← capacity bar, H14
Empty in ~40m — 39m before reset                   ← 13/.semibold, noteColour
burn 6.5%/h    safe ≤4.1%/h                        ← labels 11/faint, values 11/tertiary
```

- Title is the spoken window name, uppercased (§2.6). The current
  `label.uppercased() + " WINDOW"` yields "5H WINDOW"; the prototype says
  "5-HOUR WINDOW".
- Approximate windows: number prefixed `"~"`, unit `"% est."` (currently
  `"% approx"`).
- The pace row appears only when `forecast.rate != nil`; it is pulled up 4.

**History card.** Radius 12, padding 16, gap 10.

Header: `"History"` `12 / .bold` · spacer · `"peak 95%"` `11 / faint` ·
segmented control. Control container `white @ 0.05`, radius 7, padding 2, gap 3;
segments `11`, padding 3 × 10, radius 5; selected fill `white @ 0.12`, text
`foreground`, `.semibold`; unselected `tertiary`, `.regular`.

Two segments — **both new**, the current chart has no tabs:

*24 hours* (default) — samples from the last 24h. Height 150. Filled area
`accent @ 0.26` under a `1.8pt` accent line, one shape per contiguous run of
activity (`HistorySeries.segments` already splits at every reset). A `r=3` accent
dot terminates the most recent run. Horizontal gridlines at 0/25/50/75/100
(`white @ 0.05`, outermost two at `0.06` / `0.08`); dashed vertical guides
(3-on 4-off, `white @ 0.07`) at the four labelled hours. Y labels 0/25/50/75/100
`10 / faint` tabular in a 24pt right gutter. X labels `3 AM · 9 AM · 3 PM · 9 PM`
`10 / faint`. Legend: 8 × 2 accent swatch + `"today · 5-hour window while in
use"` `10 / faint`.

*Periods* — the completed-billing-period comparison. Previous period as a plain
`1.5pt` line `RGB(0x969BA6) @ 0.55`; current period as a `1.8pt` accent line over
a vertical gradient fill `accent 0.35 → 0.02`, terminated by an `r=3` dot.
Legend: two swatches, `"previous period"` and `"current period"`.

`HistoryChart.swift` already uses Swift Charts. Extend it with `AreaMark` +
`LineMark` + `PointMark` and a `chartXAxis` / `chartYAxis` matching the above,
rather than hand-rolling SVG. Keep the existing `HistoryAccessibilityValue`
modifier and its "peak N percent" value.

*Empty state* (replaces the current one-line `"Not enough history yet"`):
centred in a 150pt box, `"Not enough history yet"` `12 / tertiary` over
`"QuotaBar charts usage once it has a full day of samples."` `11 / faint`.

**The advisor card is removed from this screen** — the advice now lives in the
Overview banner and the popover. Delete `advisorCard`; `ProviderDetailView`'s
`recommendation` / `readiness` / `paceNote` parameters go with it.

### 3.4 Subscriptions

`Features/Dashboard/SubscriptionReportView.swift` — a full rewrite. This screen
currently uses system colours (`.quaternary`, `.green`, `.orange`) and is the one
view that never adopted `Palette`. It adopts it now.

Title `"Subscriptions"` `21 / .bold`.

**Three stat cards**, 3-column grid, gap 14, padding 14 / 16:

| Card | Label `11` | Value `24 / .bold` tabular | Treatment |
|---|---|---|---|
| Total spend | faint | `$150.00` + `/mo` `12 / .medium / tertiary` | standard card |
| Average utilisation | faint | `32%` | standard card |
| Recoverable | `watch` | `≈$30.00` + `/mo` `12 / .medium / watch @ 0.7` | `watch @ 0.08` fill, `watch @ 0.25` stroke |

**Table.** One card, radius 12, `clipped()`. Column grid
`1.3 / 1.1 / 0.7 / 1.6 / 0.7 / 1.6`, gap 12 — use a `Grid` with
`.gridColumnAlignment(.leading)`, or fixed fractional widths via
`GeometryReader`; do not fake it with `Spacer()`s.

Header row: padding 10 / 16, bottom border `white @ 0.07`, labels
`10 / .bold`, tracking 0.07em, faint:
`PROVIDER · PLAN · PRICE · UTILISATION · AVG / PEAK · PERIODS · VERDICT`.

Body rows: padding 12 / 16, bottom border `white @ 0.05`, vertically centred.
- Provider: mark 20 + name `13 / .semibold`.
- Plan and Price: `12 / secondary`, price tabular.
- Utilisation: the peak-marker bar (§1.4) + `"71 / 92%"` `11 / tertiary`
  tabular, 64pt wide.
- Periods: `12 / tertiary` tabular.
- Verdict: chip `10 / .bold`, tracking 0.04em, radius 5, padding 3 × 8, over a
  note `10.5 / faint`:

| Verdict | Chip | Colour | Note |
|---|---|---|---|
| `.keep` | `KEEP` | `ok` on `ok @ 0.13` | `Well matched` |
| `.downgrade` | `DOWNGRADE` | `watch` on `watch @ 0.13` | `A smaller plan would do` |
| `.cancel` | `CANCEL` | `over` on `over @ 0.13` | `Saves $30.00/mo` |
| `.upgrade` | `UPGRADE` | `over` on `over @ 0.13` | `Hitting the ceiling` |
| `.unknown` | `NEEDS DATA` | `tertiary` on `white @ 0.07` | `1 completed period` |

Footnote `11 / faint`: `"Prices come only from what you enter in Settings —
nothing is fetched or guessed. Verdicts use completed billing periods only."`
This replaces the current `priceHint` + "Open Settings" link, which should stay
reachable — put it in the Settings → Providers pane instead (§4.3).

### 3.5 Context

Header `"Context"` `21 / .bold` · spacer · `"Estimated from file sizes ·
measured when the CLI reports it"` `11 / faint`.

**Three stat cards**, same treatment as §3.4:
`Before you type` → `~70.7k tok`, `Only if invoked` → `~24.1k tok`,
`Unused MCP servers` → `2` + `in 30 days` (watch-tinted card).

`ContextPresentation` already produces these numbers
(`ledger.alwaysTokens`, `ledger.onInvokeTokens`, `unusedServers.count`,
`compact(_:)`). Do not recompute them in the view.

**The unused-servers card must not appear when session evidence is off.**
`ContextPresentation` already enforces "absence of a usage record is not evidence
of disuse" by returning an empty `unusedServers`. Render the third card only when
`presentation.advisorLine != nil`, and let the grid fall back to two columns.
Similarly, when a measured figure is available, the first card's label becomes
`"Last session"` with no tilde — the existing `headline` / `subhead` split
already encodes this distinction and must survive the redesign.

**Tab strip.** Container `white @ 0.05`, radius 8, padding 3, gap 4,
`alignment: .leading`. Tabs `12`, padding 5 × 13, radius 6; selected fill
`white @ 0.12`, `foreground`, `.semibold`; unselected `tertiary`.
Tabs: `Largest · Skills · Plugins · MCP servers · Instructions`.

`Largest` = the existing `ContextOverviewView.topRows` (cost-measurable items,
descending by `alwaysTokens`, top 5). The other four are
`ContextListView`'s per-kind lists. The per-CLI capsule chips currently in
`ContextListView` are **not in the prototype** — fold them away; the CLI is
already visible as the mark on each row.

**Rows.** One card, radius 12, clipped; each row padding 11 / 16 with a
`white @ 0.05` bottom border (none on the last).

```
[▣] CLAUDE.md                    ▓▓▓▓▓▓▓▓▓▓░░░   ~8.3k tok      2d ago
    ~/.claude/CLAUDE.md
```

mark 20 · name `13 / .semibold` over detail `11 / faint` · cost bar 130 × 5
scaled so the **largest item in the current tab** is full width · cost
`80pt trailing / 11 / secondary` tabular · last-used `60pt trailing / 10.5`,
`watch` when ≥ 30 days else `faint`, `"—"` when unknown.

This replaces the current card-per-row `ContextRowView` layout, but **keep all of
its behaviour**: double-click to open, the context menu (Open / Reveal in Finder
/ Copy Path), the `FileOpener.handler` resolved in `.task` and never in `body`,
and the `.help` / `.accessibilityAction` labels. That `.task` detail exists
because this view re-renders on every 30-second tick and a computed handler
fires a synchronous Launch Services call per row per tick — do not undo it.

Footnote `11 / faint`: `"Nothing is called unused without evidence — enable
session-log scanning in Settings → Context."`

**Instructions tab — do not lose the reader.** The prototype draws this tab as a
plain row list, but the app already ships `InstructionsView`, a split-pane
Markdown reader (`Features/Context/InstructionsView.swift` +
`MarkdownDocument.swift` + `MarkdownView.swift`, with its own frontmatter card
and off-main-actor parsing). Resolve it this way: the Instructions tab shows the
prototype's row list; selecting a row reveals the existing reader beside it in a
`230pt list / divider / reader` split, exactly as `InstructionsView` does today.
Nothing about the Markdown pipeline changes.

---

## 4. Screen 3 — Settings (rebuild)

`Features/Settings/SettingsView.swift` becomes a custom paned window, replacing
`Form(.grouped)`. Frame **680 × 520**, background `windowChrome`, sidebar 186.
The prototype's traffic lights are mock chrome — the real window has real ones.

Sidebar: fill `white @ 0.025`, trailing border `white @ 0.07`. Rows padding
6 / 9, radius 7, outer padding `0 / 8 / 2`, selected fill `white @ 0.08`.
Glyph tile 20 × 20, radius 6, coloured fill, glyph `10 / .bold / white`.
Label `13`, `.semibold` when selected.

| Pane | Glyph | Tile |
|---|---|---|
| General | `⚙` | `#5F6672` |
| Alerts | `!` | `#E35D55` |
| Providers | `◇` | `#3478F6` |
| Context | `{}` | `#8A63D2` |
| Updates | `↻` | `#37B992` |

Content: padding 20 / 22, `ScrollView`, section title `16 / .bold`, gap 14.
Group card: `white @ 0.04` fill, `white @ 0.07` stroke, radius 10, clipped;
rows padding 11 / 14 separated by 1px `white @ 0.06`.

**Controls** (build these once, in `Features/Settings/SettingsControls.swift`):
- *Toggle*: 38 × 22, radius 11, padding 2, knob 18 white circle; on `ok`,
  off `white @ 0.14`; `.animation(.easeInOut(duration: 0.15))` on the knob
  offset. Must remain a real `Toggle` for VoiceOver — build it as a
  `ToggleStyle`, not a tap-gesture `HStack`.
- *Value pill*: `12 / foreground` on `white @ 0.09`, radius 6, padding 3 × 10,
  trailing `⌄`. Back it with a real `Menu`/`Picker`.
- *Segmented*: container `white @ 0.07`, radius 7, padding 2, gap 3; segments
  `11`, padding 3 × 10, radius 5; selected `white @ 0.16` + `foreground` +
  `.semibold`, unselected `tertiary`.
- *Slider*: track 4pt `white @ 0.09`, fill accent, knob 16 white with
  `shadow(radius: 3, y: 1)`. A styled `Slider` is fine; keep keyboard control.

### 4.1 General

- `Refresh every` → value pill, options from the existing
  `SettingsStore.allowedRefreshIntervals` (`[60, 300, 600, 900]`), labelled
  `"1 minute" / "5 minutes" / …` by the existing `refreshLabel(for:)`.
- `Open at login` → toggle → `settings.launchAtLogin` (`LoginItemService`).
- `Menu bar shows` → segmented `Icon + % | Icon | %` → new
  `settings.menuBarDisplayMode` (§6).
- Footnote `11 / faint`: `"The menu-bar item always shows the worst window
  across providers."`

### 4.2 Alerts

- `Warn me before I run out` → toggle → `settings.alertsEnabled`.
- `Alert threshold` row: label `13` · value `12 / .semibold / accent` tabular
  (`"85%"`) · slider **50…95, step 5** (currently `50...100`). Disabled when
  alerts are off. Writes `settings.alertThreshold`.
  Changing this **also recolours every capacity bar in the app** (§1.2) —
  make sure the change propagates, not just to the notification policy.
- `Forecast alerts` + sub `"Warn when the burn rate will empty a window before it
  resets"` `11 / faint` → toggle → new `settings.forecastAlertsEnabled` (§6).
  Gates `NotificationPlanning.Kind.runningOut` only; the threshold alert is
  independent.
- `Per provider` `12 / .semibold / tertiary` label, then a group with one row per
  provider: mark 18 (radius 5) · name `13` · toggle → new
  `settings.alertsEnabled(for:)` (§6).

### 4.3 Providers — **new pane**

Title + sub `11 / faint`: `"Plans and prices power the subscription report.
Nothing is fetched or guessed."`

One card per provider, `white @ 0.04` / stroke `0.07`, radius 10, padding
11 / 14, gap 10: mark 22 · name `13 / .semibold` over connection state
`10.5 / stateColour` · plan field · price field.

Fields: `12 / secondary` on `white @ 0.06` with a `white @ 0.08` stroke, radius
6, padding 4 × 10; plan `minWidth 72`, price `minWidth 64`, right-aligned,
tabular. **These must be editable** — this pane is the only place plan name and
monthly price are entered, and `SubscriptionEngine` cannot produce a verdict
without them. Bind to `settings.plans[provider]` (`[ProviderID:
SubscriptionPlan]`, already `Codable`). Price parses as `Decimal` in the user's
currency; reject non-numeric input rather than silently storing 0.

Connection-state strings (§5.5): `"Connected · measured"` (ok) /
`"Connected · from logs"` (ok) / `"Connected · estimated"` (watch) /
`"Needs login"` (watch) / `"Not installed"` (tertiary).

**Gap to close:** the Gemini daily-request cap lives in the current Settings
under a "Gemini" section and has no home in the prototype. Do not drop it — it is
the denominator for every Gemini number. Add it as a fourth field on the Gemini
card, labelled `Daily cap`, with the existing explanatory caption beneath the
provider list.

### 4.4 Context

One card: `"Detect unused MCP servers"` `13` over the full privacy paragraph
`11 / faint`, line spacing 1.5, then the toggle (top-aligned, `flex: none`):

> Reads your Claude Code session logs to see which tools you actually call. Only
> tool names, timestamps and token totals are kept — message text never leaves
> that step, and nothing is included in a support export.

Keep the existing `onEvidenceToggleChanged` wiring in `SettingsRoot` so flipping
it rescans immediately rather than waiting for a relaunch. (That was a
deliberate fix — commit `5361883`.)

### 4.5 Updates

- `Check for updates automatically` → toggle → `settings.automaticUpdates`.
- Version row: `"Version 2.1.0 (214)"` `13` over status `11 / #37B992`
  (`"Up to date"`), with a `Check Now` pill button `12 / foreground` on
  `white @ 0.09`, radius 6, padding 4 × 12.
  Read the real values from `Bundle.main` (`CFBundleShortVersionString`,
  `CFBundleVersion`) — never the prototype's literals. Status text reflects
  `UpdateChecking` state; while checking, say so.

---

## 5. Shared wording and derivations

### 5.1 Capacity phrasing

`MenuBarPresentation.Recommendation.summary` currently renders
`"Use Codex now (≈9h) · fallback Grok (≈6h)"` as one string. The redesign splits
it into fields. Keep `Self.hours(_:)` exactly as it is — it already produces
`"9h"`, `"4h 30m"`, `"8d+"` — and expose:

- `headline` → `"Use Codex now"`
- `capacityChip` → `"≈9h left at your pace"` (popover) / `"≈9h of your typical
  work"` (Overview)
- `fallbackLine` → `"Fallback Grok ≈6h · from your typical session lengths"`

The `tag` suffix (`" (approx)"` / `" (est.)"`) must survive somewhere visible —
append it to the chip. A figure the app inferred may never be presented as one it
measured.

### 5.2 Countdown prefixes

`UsageCoordinator.shortDuration` unchanged. Prefix `"in "` in the popover,
`"resets in "` on the dashboard, and bare in the Overview "Next resets" column.

### 5.3 Forecast note text and colour

One function, used by the popover rows, the Overview cards and the detail cards:

| `ForecastState` | Text | Colour |
|---|---|---|
| `.unsafe` | `Empty in ~40m — 39m before reset` | `over` |
| `.tight` | `Empty in ~40m` | `watch` |
| `.safe`, burning | `On pace · 12% spare at reset` | `tertiary` |
| `.safe`, `rate < idleRate` | `No meaningful burn` | `tertiary` |
| `.gathering` | `Gathering data…` | `faint` |
| approximate window | `Estimated — no forecast on inferred numbers` | `faint` |

The lead-time clause uses `forecast.leadTime`, which `ForecastEngine` already
computes for `.unsafe`. Spare uses `forecast.sparePercent`. Put this in
`MenuBarPresentation.Window` as `noteText` / `noteTint` so all three screens read
one implementation.

### 5.4 Projected percent (the ghost)

Add to `UsageForecast` in `Domain/AdvisorModels.swift`:

```swift
/// Where this window lands at reset if the current pace holds — the capacity
/// bar's translucent ghost. Nil when there is no measured pace to project from,
/// so an inferred number never grows a forecast it cannot support.
var projectedPercent: Double? {
    guard let rate, let resetIn, resetIn > 0, state != .gathering else { return nil }
    return min(100, usedPercent + rate * resetIn / 3600)
}
```

Computed, not stored — `UsageForecast` is `Codable` against the Python
implementation's JSON and must gain no new keys.

The presentation layer suppresses it for `approximate` windows before it ever
reaches the bar.

### 5.5 Provenance per provider

Used by the detail header, the Settings → Providers pane and the onboarding
chips. Derive from the provider, not from a string:

| Provider | Word | Reason |
|---|---|---|
| Claude | `measured` | API reports the quota |
| Codex | `measured` | rate-limit snapshots in the rollout log |
| Grok | `from logs` | billing line in `unified.jsonl` |
| Gemini | `estimated` | no published quota; counted turns over the user's cap |

Put it on `ProviderID` as `usageProvenance`, beside `displayName`.

---

## 6. New settings

Add to `Persistence/SettingsStore.swift`, following the existing pattern (a `Key`
enum entry, a computed property that validates on write):

```swift
enum MenuBarDisplayMode: String, Codable, CaseIterable, Sendable {
    case iconAndPercent, icon, percent
}

var menuBarDisplayMode: MenuBarDisplayMode          // default .iconAndPercent
var forecastAlertsEnabled: Bool                     // default true
private var disabledAlertProviders: Set<ProviderID> // stored; empty by default
func alertsEnabled(for provider: ProviderID) -> Bool
func setAlertsEnabled(_ enabled: Bool, for provider: ProviderID)
```

Store the *disabled* set rather than the enabled set, so a provider added in a
future release is on by default without a migration.

`alertThreshold` already exists; change only the UI range to `50...95` step 5.
The stored getter clamps to `1...100` — leave that alone, it defends against
older stored values.

**The prototype's "forecast ghost" switch is a designer's knob, not a product
setting.** It lives in the prototype's Tweaks panel next to the threshold, but
there is no Settings row for it anywhere in the mock. Ship the ghost always-on
and add no preference. (The threshold *is* a real setting and already exists.)

---

## 7. New presentation types

All pure, `Equatable`, `Sendable`, no SwiftUI import — the same shape as the
three that exist.

### 7.1 `SubscriptionReportPresentation` additions

```swift
let totalMonthlyText: String?     // "$150.00", nil when no price is configured
let planCountText: String?        // "/mo across 3 plans"
let averageUtilisationText: String?  // "32%" — mean of rows' averages, measurable only
let recoverableText: String?      // "≈$30.00", nil when nothing is recoverable
let recoverableNote: String?      // "Grok is barely used"
```

Recoverable is the **sum of `saving` across `.cancel` rows only**. The codebase
already refuses to guess what a smaller plan would cost — a `.downgrade` row
contributes nothing. Keep that. If several providers are cancellable, the note
names them in ranked order.

Average utilisation excludes rows with no measured average (Gemini with no
completed period), and says `"—"` rather than dragging the mean toward zero.

### 7.2 `OverviewPresentation` — new

```swift
struct OverviewPresentation: Equatable, Sendable {
    struct Card: Equatable, Identifiable { /* provider, worst window, note, reset, bar values */ }
    struct Reset: Equatable, Identifiable { let inText, label, atText: String; let tint: RGB }

    let dateText: String              // "Monday 3 August · 9:41"
    let banner: Banner?               // recommendation + readiness chips, nil while learning
    let cards: [Card]                 // ProviderID.allCases order
    let resets: [Reset]               // ascending by time, all providers × windows
    let spend: Spend?                 // totals from §7.1
}
```

Built from the same inputs `MenuBarPresentation` takes (`snapshots`, `forecasts`,
`advisor`) plus `threshold` and the subscription rows.

### 7.3 Threshold plumbing

`MenuBarPresentation.init` and `OverviewPresentation.init` gain
`threshold: Double = UsageThresholds.warningPercent`. `MenuBarRoot`,
`DashboardRoot` and `MenuBarLabel` in `QuotaBarApp.swift` pass
`environment.settings.alertThreshold`. Views never read `SettingsStore`.

---

## 8. Onboarding

`Features/Onboarding/OnboardingView.swift`. Frame **560 × 420**, background
`windowChrome`, `.windowResizability(.contentSize)` already set.

**Four pages become three.** The current `"You're all set"` page is removed; page
2 ends the flow with an `Open Dashboard` action.

**Left panel** — 180pt, gradient `170°` from `accent @ 0.14` to `accent @ 0.03`,
trailing border `white @ 0.06`, centred content, gap 12:
app tile 52 × 52, radius 13, gradient `160°` `#2EA78F → #1F7F6C`, shadow
`0 10 26 rgba(31,127,108,0.4)`, three white bars (5 wide, radius 1.5, heights
9 / 15 / 21, gap 3, bottom inset 13) · `"QuotaBar"` `15 / .bold` ·
`"See your AI quota before you hit it."` `11 / tertiary`, centred, line spacing
1.5, horizontal padding 18.

**Right panel** — padding 28 / 26 / 20. Page dots top-right: 20 × 4, radius 2,
gap 6, active `accent` else `white @ 0.14`, **clickable**. Body gap 12, top
padding 16.

*Page 0 — "Private by design"* `19 / .bold`. Three bullets: 6 × 6 accent dot
(top inset 5) + text `13 / bulletText`, line spacing 1.45:
1. `Your usage history stays on this Mac. No telemetry, no analytics, no account.`
2. `Your prompts and code are never read — only quota numbers and timestamps.`
3. `One outbound host: api.anthropic.com, for your own Claude usage. The rest is local.`

Footnote `11 / faint`: `Every claim is verifiable — see docs/trust.md for the
commands.` (`docs/trust.md` exists in this repo.)

*Page 1 — "Found on this Mac"*. One row per provider: card `white @ 0.04`,
stroke `white @ 0.06`, radius 8, padding 8 / 11, gap 9 — mark 20 · name
`13 / .semibold` · chip `10 / .semibold`, radius 5, padding 3 × 8. Footnote:
`Gemini publishes no quota, so its figures are always an estimate.`
Keep the existing `.task { states = await environment.detectProviders() }` and
the `"Checking…"` state while it resolves.

*Page 2 — "Warn me before it matters"* `19 / .bold` + body `13 / bulletText`,
line spacing 1.5: `At most one notification per provider per reset, and never on
an estimated number.` Then a sample notification card (`white @ 0.04`, stroke
`0.07`, radius 10, padding 10 / 12, gap 10): app tile 28 (radius 7, gradient,
three bars 3 × 5/8/11) + `Claude · 5-hour window at 85%` `12 / .semibold` over
`On pace to run out 39m before reset.` `11 / tertiary`. Then
`Enable alerts` (white on `systemBlue`, `12 / .semibold`, radius 6, padding
6 × 16) and `Not now` (`bulletText` on `white @ 0.09`).

**Nav row**: `Back` `12 / bulletText`, hidden on page 0 · spacer · `Continue`
(blue pill) on pages 0–1, `Open Dashboard` (blue pill) on page 2.

Keep `onEnableAlerts` / `onSkipAlerts` / `onOpenDashboard` / `onFinish`, the
`accessibilityLabel(pageTitle)` on the body, and
`environment.completeOnboarding()` on finish.

---

## 9. File plan

**Rewrite**
```
QuotaBar/Features/Palette.swift                        tokens, zone(), ProviderMark radius
QuotaBar/Features/MenuBar/MenuBarView.swift            popover incl. advisor card + error state
QuotaBar/Features/MenuBar/MenuBarPresentation.swift    chips, note text/tint, threshold
QuotaBar/Features/Dashboard/DashboardView.swift        rail 224, Selection, .overview default
QuotaBar/Features/Dashboard/ProviderDetailView.swift   header, cards, history tabs; drop advisorCard
QuotaBar/Features/Dashboard/SubscriptionReportView.swift  stat cards + table
QuotaBar/Features/Dashboard/DashboardPresentation.swift   totals (§7.1)
QuotaBar/Features/Dashboard/HistoryChart.swift         area+line, 24h vs Periods, axes
QuotaBar/Features/Settings/SettingsView.swift          paned window
QuotaBar/Features/Onboarding/OnboardingView.swift      3 pages + left panel
QuotaBar/Features/Context/ContextOverviewView.swift    stat cards + tab strip + row list
QuotaBar/Features/Context/ContextListView.swift        folded into the tab strip
QuotaBar/App/QuotaBarApp.swift                         MenuBarLabel states, window sizes
QuotaBar/Persistence/SettingsStore.swift               new keys (§6)
QuotaBar/Services/NotificationService.swift            wording, .reset kind, per-provider gate
```

**Add**
```
QuotaBar/Features/CapacityBar.swift                    §1.4
QuotaBar/Features/Dashboard/OverviewView.swift         §3.2
QuotaBar/Features/Dashboard/OverviewPresentation.swift §7.2
QuotaBar/Features/Settings/SettingsControls.swift      toggle, pill, segmented, slider styles
```

**Delete**
```
QuotaBar/Features/MenuBar/UsageMeter.swift             superseded by CapacityBar
```

**Leave alone** — nothing in the redesign touches these, and they carry the
app's privacy and parity guarantees:
`Providers/*`, `Advisor/*`, `Persistence/{SQLiteDatabase,HistoryStore,LegacyImporter}.swift`,
`Context/*` (the whole scanning layer), `Features/Context/{MarkdownDocument,MarkdownView,InstructionsView}.swift`,
`Services/{UsageCoordinator,UpdateController,LoginItemService,DiagnosticsExporter}.swift`,
`Domain/*` except the one computed property in §5.4.

---

## 10. Tests — the fixture coupling you must handle

`QuotaBarTests/Features/PaletteTests.swift` asserts against
`QuotaBarTests/Fixtures/palette-cases.json`, generated from the Python widget by
`generate_fixtures.py`. Four of its assertions die with the 16-segment ramp:

| Test | Action |
|---|---|
| `testGaugeSegmentsMatchTheControlPanel` | **Delete** — the segmented gauge no longer exists. |
| `testTheGaugeAlwaysHasSixteenSegments` | **Delete.** |
| `testAnEmptyGaugeIsAllTrackAndAFullOneIsAllRamp` | **Delete.** |
| `testThePartlyFilledSegmentIsBlended` | **Delete.** |
| `testStatusDotsMatchTheControlPanel` | **Rewrite** against the new `ok`/`watch`/`over` values. |
| `testBrandColoursMatchTheControlPanel` | **Keep unchanged** — brand hexes are identical in the prototype. |

Remove the now-dead `segments`, `dots` and `dot_unknown` keys from
`palette-cases.json` and the `PaletteCases` decoder; keep `brand_colors`. Do not
delete the whole fixture, and do not leave `Palette.ramp` around as dead code
just to keep tests green — that is exactly the debt the redesign removes.

`RGB.blended(into:amount:)` and `Statistics.roundHalfToEven` stay: the round-half-
to-even parity with the Python panel is still asserted elsewhere, and the ghost's
opacity compositing uses `blended`.

**New tests to write** (XCTest, `@testable import QuotaBar`, matching the
existing file layout):
- `Palette.zone(percent:threshold:)` at the boundaries: 59.9 / 60 / threshold−0.1
  / threshold / above; and that moving the threshold moves the red zone.
- `UsageForecast.projectedPercent`: nil while `.gathering`, nil without a rate,
  clamped at 100, and correct for a known rate + reset window.
- `MenuBarPresentation` note text and tint for all six cases in §5.3, including
  the approximate-window override.
- `MenuBarPresentation` menu-bar state selection: calm / caution / critical /
  no-data, including "critical because a forecast is unsafe at 62%".
- `OverviewPresentation`: reset ordering across providers, the learning banner,
  and the no-price spend fallback.
- `SubscriptionReportPresentation` totals: recoverable counts `.cancel` only;
  average excludes unmeasured rows; nil price → nil totals, never `$0`.
- `NotificationPlanning`: a disabled provider produces no alert; `.runningOut` is
  suppressed when `forecastAlertsEnabled` is false while `.threshold` still
  fires; the reset alert fires once and not again within the same period.
- `SettingsStore`: `menuBarDisplayMode` round-trips; a provider absent from the
  disabled set is alert-enabled; `AlertRecord` with `notifiedReset` decodes from
  JSON written before that field existed.

**Do not weaken these existing tests to make the redesign fit:**
`Features/ContextSafetyTests.swift` (read-only + no-leak guarantees),
`Context/SessionEvidenceTests.swift` (reflective privacy regression),
`Providers/ProviderParserTests.swift`, `Features/MarkdownDocumentTests.swift`.

`Features/ReadmeSnapshotTests.swift` renders `MenuBarView` through
`ImageRenderer`; it constructs the view with
`MenuBarView(presentation:now:lastRefresh:)`. Keep that initialiser shape or
update the test in the same commit. It is skipped unless `QUOTABAR_SNAPSHOT_DIR`
is set, so a broken call site will not surface in a normal run — check it
compiles.

`QuotaBarUITests/` drive the app with `-uiFixture <name>` (`App/UIFixture.swift`).
`MenuBarSmokeTests` and `OnboardingUITests` query views by accessibility label.
The onboarding page count drops from 4 to 3 — update
`OnboardingUITests` accordingly. These do not run in CI
(`-only-testing:QuotaBarTests`), so run them locally at least once:

```bash
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' -only-testing:QuotaBarUITests
```

---

## 11. Deliberate deviations from the prototype

These five are intentional. Everything else must match.

1. **Traffic-light dots** in the dashboard, settings and onboarding mocks are
   HTML chrome. The real windows have real ones.
2. **Monospaced annotation headings** ("1 · MENU-BAR POPOVER — …") are the
   prototype's own commentary and are not product UI.
3. **Literal fixture data** — `$150.00`, `v2.1`, `Version 2.1.0 (214)`,
   `Monday 3 August · 9:41`, `~70.7k tok` — is sample content. Read every one of
   these from the app's real state.
4. **The forecast-ghost toggle** is a designer's knob (§6); ship the ghost
   always-on with no preference.
5. **The Instructions tab** keeps the existing Markdown reader (§3.5); the
   prototype's row-only list would silently delete a shipped feature.

---

## 12. Order of work

Each step ends green (`xcodebuild test … -only-testing:QuotaBarTests`) and is one
commit. Do not batch them.

1. **Tokens.** Rewrite `Palette.swift`; add `CapacityBar`; delete `UsageMeter`;
   fix `PaletteTests` + fixture (§10). Nothing visual changes yet beyond the bar.
2. **Presentation.** `projectedPercent`, note text/tint, readiness chips,
   threshold plumbing, `usageProvenance`, subscription totals,
   `OverviewPresentation`. Tests first — these are pure functions.
3. **Settings store + notifications.** New keys, `.reset` alert kind, per-provider
   and forecast gates. Tests first.
4. **Popover.** Advisor card, provider blocks, footer, empty/error state,
   menu-bar item states.
5. **Dashboard shell.** Rail, `Selection`, window size, Overview screen.
6. **Provider detail + history tabs.**
7. **Subscriptions + Context.**
8. **Settings window.**
9. **Onboarding.**
10. **Verification pass** (§13), then update `docs/` and the README screenshot.

---

## 13. Verification — do all of it, and report what actually ran

```bash
cd NativeApp
xcodegen generate
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' -only-testing:QuotaBarTests CODE_SIGNING_ALLOWED=NO
xcodebuild build -project QuotaBar.xcodeproj -scheme QuotaBar \
  -configuration Release -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' -only-testing:QuotaBarUITests
```

Then launch it and look, using the fixture launch argument so no real
credentials are read:

```bash
open build/Debug/QuotaBar.app --args -uiFixture healthy
```

Check by eye, against the prototype:
- Popover at 364 wide; advisor card, ghost, tick and note lines all present.
- Menu-bar item in all four states — including in a **light** menu bar and with
  **Reduce transparency** on.
- Overview, provider detail (both history tabs), Subscriptions, Context (all five
  tabs, Instructions reader intact), Settings (all five panes), onboarding
  (all three pages).
- Empty/error popover: run with a fixture where providers are missing.
- Keyboard: tab through the settings panes and the dashboard rail; every control
  reachable, focus visible.
- VoiceOver: the popover's merged per-row labels still read
  "Claude, 5h, 95%, resets in 45m"; toggles announce as toggles.
- Move the alert threshold to 60 and confirm every bar's red zone moves with it.

Report exactly which of these ran and what they said. If something could not be
verified, say so rather than implying it passed.

---

## 14. Non-negotiables

These are the app's stated promises. The redesign changes how they look, never
whether they hold.

1. **An inferred number is never shown as a measured one.** Gemini keeps its `~`,
   its `% est.` unit, and gets no forecast ghost and no alert.
2. **Nothing is called unused without evidence.** With session scanning off,
   `unusedServers` is empty and the third Context card does not render.
3. **No price is fetched or guessed.** Totals come only from what the user typed;
   `.cancel` is the only verdict that names a saving.
4. **At most one notification per provider per reset**, and never on an estimate.
5. **Read-only on the user's files.** `Context/*` opens nothing for writing; the
   redesign adds no file access.
6. **One outbound host**, `api.anthropic.com`, for the user's own Claude usage.
   The redesign adds no network call — no remote fonts, no icon CDN, no
   analytics.
7. **"—" is not "0%".** A provider that cannot be read says nothing rather than
   implying no usage.
