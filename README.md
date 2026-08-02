# LLM Usage — menu bar widget

SwiftBar plugin showing usage-limit percentages and reset countdowns for
Claude Code, Codex, Grok, and Gemini CLI. Reads each CLI's existing local
credentials/logs — no keys to paste, nothing leaves your machine except the
providers' own usage endpoints.

## Install
1. `brew install --cask swiftbar` and pick a plugin folder on first launch.
2. `ln -sf "$(pwd)/llm_usage.5m.py" "<plugin folder>/llm_usage.5m.py"`

Refreshes every 5 min (rename `5m` in the filename to change).

## Rows
- **Claude** — 5h / week windows from the account's usage endpoint.
- **Codex** — 5h / week from the CLI's local rate-limit snapshots
  ("as of X ago" = time of your last Codex session).
- **Grok** — greyed "quota not exposed by xAI": xAI's endpoint doesn't
  return quota data, so this row can't be populated.
- **Gemini** — approximate: today's request count from local logs vs
  `GEMINI_DAILY_CAP` in the script.
- **Cursor** — not connected (no supported local source yet).

"re-login: …" rows mean that CLI's token expired — open/log into that CLI.

## Dev
- `./llm_usage.5m.py` — prints menu text; `--json` for raw data.
- `python3 test_llm_usage.py` — offline unit tests.
