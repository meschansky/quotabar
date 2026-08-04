# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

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
