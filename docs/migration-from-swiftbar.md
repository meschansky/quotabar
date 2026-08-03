# Moving from the SwiftBar widget

The native app and the SwiftBar plugin can run side by side. Nothing is deleted,
and going back is a one-line change.

## Your history comes with you

On first launch the app reads, **once**:

| From | What it takes |
|---|---|
| `~/.cache/llm-usage/history.jsonl` | Every usage sample |
| `~/.cache/llm-usage/state.json` | Completed billing periods, and the in-flight one |
| `~/.config/llm-usage/plans.json` | Your plan names, prices and currencies |

All three are opened read-only. They are never written, moved or deleted — there
are tests asserting the source bytes are unchanged after an import. A malformed
line is skipped rather than aborting the import, and the import is marked done
so it never runs twice.

Your subscription verdicts therefore keep whatever history the widget had
already accumulated, instead of restarting from zero.

## Turning the widget off (without deleting it)

Both running at once is harmless — they read the same files and never write to
each other's data. If you want only one:

```bash
mv "<SwiftBar plugin folder>/llm_usage.5m.py" \
   "<SwiftBar plugin folder>/llm_usage.5m.py.disabled"
```

SwiftBar ignores anything that is not executable with its naming pattern. Then
refresh SwiftBar, or quit it.

## Going back

```bash
mv "<SwiftBar plugin folder>/llm_usage.5m.py.disabled" \
   "<SwiftBar plugin folder>/llm_usage.5m.py"
```

The widget's own files were never touched, so it resumes exactly where it was.
Quit the native app and you are fully back on the Python implementation.

The Python implementation lives in `python-widget/` and is kept for at least one
native release, both as the rollback path and as the reference the native
engines are tested against. Its files were only moved, never changed in
behaviour — the `capacity-advisor` branch still has the original flat layout if
you want it exactly as it was.

## Where the native app keeps its data

```
~/Library/Application Support/com.biswajitbastia.LLMUsage/history.sqlite3
```

plus macOS preferences under `com.biswajitbastia.LLMUsage`. Raw samples are
pruned after 14 days; completed billing-period peaks are kept indefinitely,
capped at 60 per provider and window.

## Exporting diagnostics

Settings → Export Diagnostics writes a readable JSON file containing versions,
per-provider status and settings. Tokens, `Authorization` headers, email
addresses, home-directory paths and your usage percentages are all removed. Read
it before you send it — that is what it is pretty-printed for.

## Removing the native app's data

Quit the app, then:

```bash
rm -rf ~/Library/Application\ Support/com.biswajitbastia.LLMUsage
defaults delete com.biswajitbastia.LLMUsage
```

This removes only what the native app created. Your `~/.cache/llm-usage` files —
the widget's — are left alone, because they were never ours to delete.
