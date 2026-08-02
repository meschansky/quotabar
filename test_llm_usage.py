#!/usr/bin/env python3
"""Assert-based tests for llm_usage pure logic. Run: python3 test_llm_usage.py"""
import base64, importlib.util, json, tempfile, time
from pathlib import Path

spec = importlib.util.spec_from_file_location("llm_usage", Path(__file__).parent / "llm_usage.5m.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)


def test_fmt_countdown():
    assert m.fmt_countdown(12 * 60) == "12m"
    assert m.fmt_countdown(3 * 3600 + 12 * 60) == "3h 12m"
    assert m.fmt_countdown(2 * 86400 + 4 * 3600) == "2d 4h"
    assert m.fmt_countdown(-5) == "now"


def test_color_for():
    assert m.color_for(59.9) == "green"
    assert m.color_for(60) == "orange"
    assert m.color_for(85) == "orange"
    assert m.color_for(85.1) == "red"


def test_bar():
    assert m.bar(0) == "░" * 8
    assert m.bar(100) == "▓" * 8
    assert m.bar(50) == "▓" * 4 + "░" * 4


def test_worst_pct():
    provs = [
        {"name": "A", "status": "ok", "windows": [{"label": "5h", "used_pct": 40, "resets_at": None}]},
        {"name": "B", "status": "stale", "windows": [{"label": "wk", "used_pct": 78, "resets_at": None}]},
        {"name": "C", "status": "error", "windows": [{"label": "wk", "used_pct": 99, "resets_at": None}]},
    ]
    assert m.worst_pct(provs) == 78
    assert m.worst_pct([provs[2]]) is None


def test_render_smoke():
    now = time.time()
    provs = [
        {"name": "Codex", "status": "ok", "detail": "",
         "windows": [{"label": "week", "used_pct": 11.0, "resets_at": now + 3600}]},
        {"name": "Cursor", "status": "not_connected", "detail": "no CLI found", "windows": []},
    ]
    out = m.render(provs, now)
    title = out.splitlines()[0]
    assert title.startswith("11%")
    assert "templateImage=" in title
    encoded_icon = title.split("templateImage=", 1)[1].split()[0]
    assert base64.b64decode(encoded_icon).startswith(b"\x89PNG\r\n\x1a\n")
    assert "---" in out
    assert "Codex" in out and "Cursor" in out
    assert "no CLI found" in out
    assert "Open panel | bash=" in out
    assert "param1=" in out and "llm_panel.py" in out and "terminal=false" in out
    assert "Refresh now" in out


def test_run_provider_stale_fallback():
    now = time.time()
    good = {"name": "X", "status": "ok", "detail": "",
            "windows": [{"label": "5h", "used_pct": 5, "resets_at": None}]}

    def fetch_x(cache):
        raise RuntimeError("boom")

    cache = {"fetch_x": {"data": good, "ts": now - 600}}
    r = m.run_provider(fetch_x, cache, now)
    assert r["status"] == "stale" and r["windows"][0]["used_pct"] == 5
    assert "10m" in r["detail"]
    r2 = m.run_provider(fetch_x, {}, now)
    assert r2["status"] == "error" and "boom" in r2["detail"]


def test_parse_codex_rate_limits():
    line = json.dumps({
        "timestamp": "2026-08-02T07:52:22.523Z", "type": "event_msg",
        "payload": {"type": "token_count", "rate_limits": {
            "primary": {"used_percent": 11.0, "window_minutes": 10080, "resets_at": 1786260686},
            "secondary": {"used_percent": 44.5, "window_minutes": 300, "resets_at": 1786060686},
        }, "info": {}}})
    windows, ts = m.parse_codex_rate_limits(["not json", "{}", line])
    assert ts == "2026-08-02T07:52:22.523Z"
    assert {"label": "week", "used_pct": 11.0, "resets_at": 1786260686} in windows
    assert {"label": "5h", "used_pct": 44.5, "resets_at": 1786060686} in windows
    assert m.parse_codex_rate_limits(["{}"]) is None


def test_parse_grok_billing():
    line = json.dumps({
        "ts": "2026-08-02T14:36:13.424Z", "lvl": "info",
        "msg": "billing: fetched credits config",
        "ctx": {"config": {"creditUsagePercent": 33.0,
                           "currentPeriod": {"type": "USAGE_PERIOD_TYPE_WEEKLY",
                                             "start": "2026-07-27T15:10:56.996154+00:00",
                                             "end": "2026-08-03T15:10:56.996154+00:00"}}}})
    windows, ts = m.parse_grok_billing(["noise", line, "more noise"])
    assert ts == "2026-08-02T14:36:13.424Z"
    assert windows == [{"label": "week", "used_pct": 33.0,
                        "resets_at": m.iso_to_epoch("2026-08-03T15:10:56.996154+00:00")}]
    assert m.parse_grok_billing(["billing: fetched credits config but not json"]) is None
    assert m.parse_grok_billing([]) is None


def test_map_claude_usage():
    d = {"five_hour": {"utilization": 62, "resets_at": "2026-08-02T12:00:00Z"},
         "seven_day": {"utilization": 41.5, "resets_at": "2026-08-05T00:00:00+00:00"},
         "ignored": {"foo": 1}}
    ws = m.map_claude_usage(d)
    assert {"label": "5h", "used_pct": 62.0,
            "resets_at": m.iso_to_epoch("2026-08-02T12:00:00Z")} in ws
    assert any(w["label"] == "week" and w["used_pct"] == 41.5 for w in ws)
    try:
        m.map_claude_usage({"unknown": {}})
        assert False, "should raise"
    except RuntimeError:
        pass


def test_count_gemini_today():
    logs = [
        [{"type": "user", "timestamp": "2026-08-02T09:00:00.000Z"},
         {"type": "user", "timestamp": "2026-08-01T09:00:00.000Z"},
         {"type": "model", "timestamp": "2026-08-02T09:00:01.000Z"}],
        [{"type": "user", "timestamp": "2026-08-02T10:00:00.000Z"}],
    ]
    assert m.count_gemini_today(logs, "2026-08-02") == 2
    assert m.count_gemini_today([], "2026-08-02") == 0


def test_append_and_load_history():
    with tempfile.TemporaryDirectory() as td:
        orig = m.HISTORY_FILE
        m.HISTORY_FILE = Path(td) / "history.jsonl"
        try:
            now = 1785000000.0
            provs = [
                {"name": "Claude", "status": "ok", "detail": "", "windows": [
                    {"label": "5h", "used_pct": 40.0, "resets_at": now + 3600},
                    {"label": "week", "used_pct": 12.0, "resets_at": now + 86400}]},
                {"name": "Cursor", "status": "not_connected", "detail": "x", "windows": []},
            ]
            m.append_history(provs, now)
            m.append_history(provs, now + 300)
            rows = m.load_history()
            assert len(rows) == 4, rows
            assert rows[0] == {"ts": now, "provider": "Claude", "label": "5h",
                               "used_pct": 40.0, "resets_at": now + 3600}
            assert all(r["provider"] == "Claude" for r in rows)
            got = m.samples_for(rows, "Claude", "5h")
            assert [r["ts"] for r in got] == [now, now + 300]
            assert m.samples_for(rows, "Grok", "week") == []
        finally:
            m.HISTORY_FILE = orig


def test_load_history_skips_bad_lines():
    with tempfile.TemporaryDirectory() as td:
        orig = m.HISTORY_FILE
        m.HISTORY_FILE = Path(td) / "history.jsonl"
        try:
            m.HISTORY_FILE.write_text(
                '{"ts": 1.0, "provider": "A", "label": "5h", "used_pct": 1.0, "resets_at": null}\n'
                'not json\n'
                '{"nope": 1}\n')
            rows = m.load_history()
            assert len(rows) == 1 and rows[0]["provider"] == "A"
            assert m.load_history() == rows
        finally:
            m.HISTORY_FILE = orig


def test_maybe_prune_history():
    with tempfile.TemporaryDirectory() as td:
        orig = m.HISTORY_FILE
        m.HISTORY_FILE = Path(td) / "history.jsonl"
        try:
            now = 1785000000.0
            old = now - 20 * 86400
            recent = now - 3600
            lines = []
            for ts in (old, recent):
                lines.append(json.dumps({"ts": ts, "provider": "A", "label": "5h",
                                         "used_pct": 5.0, "resets_at": None}))
            m.HISTORY_FILE.write_text("\n".join(lines) + "\n")
            cache = {}
            m.maybe_prune_history(cache, now)
            rows = m.load_history()
            assert [r["ts"] for r in rows] == [recent]
            assert cache["history_last_prune"] == now
            # second call within a day is a no-op: rewrite file, prune must not touch it
            m.HISTORY_FILE.write_text(json.dumps(
                {"ts": old, "provider": "A", "label": "5h", "used_pct": 5.0,
                 "resets_at": None}) + "\n")
            m.maybe_prune_history(cache, now + 60)
            assert len(m.load_history()) == 1
            assert cache["history_last_prune"] == now
        finally:
            m.HISTORY_FILE = orig


if __name__ == "__main__":
    for name, fn in sorted(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print("ok", name)
    print("all tests passed")
