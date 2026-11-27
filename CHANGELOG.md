# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- OpenDesign Coding Plan quota and reset times for the five-hour and weekly
  windows through a locally signed-in Vela CLI.

## [1.2.1] — 2026-08-06

### Fixed

- The popover's no-data state offers Dashboard and Settings again. It had its
  own footer carrying only Refresh and Quit, on the reasoning that a dashboard
  with no data is not worth opening — which is backwards, because someone with
  no data is exactly the person who needs the setup instructions. A user
  installed QuotaBar with no CLI logged in and found Quit was their only
  working action. There is now one footer shared by both states.
- The "nothing to paste" line in that same state wraps instead of truncating
  to "nothing to pas…".

## [1.2.0] — 2026-08-06

### Added

- Adaptive Spike Guard: warns when Claude or Codex is burning quota much faster
  than your own normal pace. The baseline is your recorded history — eight rate
  observations across two separate local days for that provider, window and phase
  before anything can fire — and a jump must hold at 2.5× your median (or 1.25×
  your 90th percentile), consume at least 3% of the window, and sustain for five
  minutes across two evaluations. It closes only after two readings back near
  normal, notifies once per event, and honours Expected, Remind me in 10 minutes,
  and Silence until reset. Grok, Gemini and every approximate window are out of
  scope. Off by default with its own opt-in, independent of Context Ledger
  evidence, Continuity Mode and Activity Breakdown in both directions.
  A live card on the provider page and in the popover names the local projects
  with sessions running, as `likely` or `possible` contributors and never with a
  percentage QuotaBar cannot measure. Those project names exist in memory only:
  the stored event is aggregate — rates, a multiple, the phase, your answer —
  with no column that could hold a project, path, session, prompt or category,
  kept for the same 14 days as raw usage samples. Notifications carry the
  percentage, the span, the multiple and a session count, never a project name.
  QuotaBar still never stops, pauses, kills or launches a CLI. Settings gains the
  consent and a Clear Spike Guard history action; diagnostics gains consent,
  refresh health and per-state counts only.
- Local evidence is now scanned once per refresh and shared by Activity Breakdown
  and Spike Guard. The sources are incremental readers, so a second scan would
  have found the records already consumed — this is a behaviour fix for anyone
  running Activity Breakdown alongside the new feature.

### Fixed

- Reset-time matching compared `Date` values exactly. A reset time that has been
  through SQLite comes back a fraction of a microsecond off about half the time,
  which left most real Claude windows silently unmeasured by the new rate
  engine — visible only as a missing number, never as an error.

- Continuity: copied handoffs are tracked. When a session for the target
  provider turns up in the same project, the page says the handoff was picked
  up; when more than one could be it asks which, and never guesses. Detection
  uses local session files only — nothing is added to the copied prompt.
- Continuity: once the original provider has capacity again, QuotaBar offers a
  return handoff. It reverses the direction, reads the target session's current
  excerpts, and adds a "Workspace since handoff" section from live Git evidence:
  the commit at handoff, the commit now, changed-file counts, and the commits in
  between. It never claims who made a change or that the work is finished.
- Continuity: pickup and return notifications, deduped separately from the
  capacity suggestion and from each other, and carrying no project name.
- Continuity: tracked handoffs survive a relaunch. Each one stores provider IDs,
  opaque session fingerprints, a hashed project fingerprint, timestamps, and Git
  baseline facts — never a repository path, prompt, response, handoff Markdown,
  file name, or diff content. At most 10 are kept, unfinished ones expire after
  seven days, turning Continuity Mode off deletes them all, and diagnostics
  exports exclude them.

### Added

- Activity Breakdown: an estimated breakdown of what consumed your quota, below
  History on each provider page. Rows — Build & edit, Debug & test, Plan &
  design, Review & explain, Research & explore, Unclassified — add up exactly to
  the provider's own reported total for the selected quota window, and every
  window it reports can be selected. Off by default with its own opt-in,
  separate from Context Ledger evidence and Continuity Mode.
  Claude and Codex classification runs locally and deterministically: no AI API,
  no remote model, no new outbound host. Conversation text is never stored or
  sent — only aggregate category percentages, kept for the same 14 days as raw
  usage samples. Anything QuotaBar cannot attribute stays visibly Unclassified,
  including usage from before the feature was enabled; Grok and Gemini stay
  entirely Unclassified rather than guessed from billing data. Settings gains an
  Activity pane with the consent and a Delete activity history action; turning
  the feature off deletes the aggregates and stops scanning. Diagnostics gains
  only whether the feature is on and whether its last scan succeeded.
- The dashboard Overview opens with a setup card naming every provider that
  cannot report yet, the command that fixes each, and a link to that CLI's own
  sign-in documentation. It is absent entirely once every enabled provider
  reports usage, so a signed-in user is never shown login instructions.

### Fixed

- A provider's History chart plots one quota window. Claude reports two, sampled
  at the same instants, and drawing both interleaved them into a single line —
  it rendered as a comb of vertical strokes and made the reset rule fire on
  every pair. On real history that was 564 direction changes across 580 samples;
  plotting the shortest window alone gives 6 across 290. Providers with two
  windows now name the plotted one beside the "History" heading. Codex, which
  reports one window, is unchanged.
- The dashboard rail, onboarding and the notification preview show the real app
  icon. They drew a teal tile with three bars — a second logo that looked
  nothing like the icon in the Dock. `AppMark` now renders the AppIcon asset, so
  changing the icon changes every surface with it.
- First launch does something. Startup work — the first refresh and the welcome
  window — hung off the popover's content, which SwiftUI does not build until
  the menu-bar item is clicked, so a fresh install sat idle until the user
  happened to click it. It now runs from the status-item label at launch, and
  the welcome window opens before the first refresh instead of after it (that
  refresh waits on provider timeouts, roughly 25 seconds of blank screen).
- The Manage providers sheet is a fixed 560×560 that scrolls its list. It had
  only a minimum size, so it grew to fit every provider row and ran off a small
  screen — taking the Done button, its only visible way out, with it. (Escape
  always worked, but nothing said so.) A UI test now opens the sheet and clicks
  Done.
- Homebrew cask: `brew install --cask quotabar` opens QuotaBar, so onboarding
  appears. QuotaBar has no Dock icon, so an install that ended at the shell left
  nothing to click. The cask also states there is no `quotabar` command and how
  to sign each CLI in.

### Changed

- Setup guidance names the command to run. A provider that needs a login now
  reads "In Terminal, run: claude — then type /login" everywhere it appears —
  the popover, the Overview card, the provider page and Manage providers —
  instead of the vague "open Claude Code and log in". The popover hint wraps
  rather than truncating, and the provider page links to that CLI's own sign-in
  documentation. QuotaBar still never signs in for you.

## [1.1.0] — 2026-08-04

### Added

- Continuity: choose the handoff target from the preview instead of always
  taking the suggested provider. Switching rebuilds the pack and the launch
  command from the current draft, without rescanning transcripts or Git.
- Continuity: the preview says when it is preparing a handoff, marks the
  session being prepared, and each editor shows what belongs in it.

### Fixed

- Continuity: read the objective from Claude Code transcripts that store a
  typed prompt as a plain string. Every objective was previously empty.
  Injected skill, hook, subagent and system-reminder turns are no longer
  mistaken for the user's own words.
- Continuity: the page now redraws as soon as the handoff state changes.
  Preparing looked slow and Close preview looked dead, because the coordinator
  was not observed and its updates waited for an unrelated redraw.
- Continuity: a manual prepare no longer claims the target has "about 0.0
  hours available"; the capacity line appears only when a live suggestion
  covers that session and target.

## [1.0.0] — 2026-08-03

### Added

- First public release of QuotaBar.
