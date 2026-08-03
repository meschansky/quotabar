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


def _samples(pairs, provider="Claude", label="5h", resets_at=None):
    """pairs = [(ts, used_pct)] or [(ts, used_pct, resets_at)]"""
    out = []
    for p in pairs:
        ts, pct = p[0], p[1]
        ra = p[2] if len(p) > 2 else resets_at
        out.append({"ts": ts, "provider": provider, "label": label,
                    "used_pct": pct, "resets_at": ra})
    return out


def test_samples_since_reset_pct_drop():
    now = 1785000000.0
    s = _samples([(now - 3600, 80.0), (now - 1800, 90.0),
                  (now - 900, 4.0), (now, 9.0)])
    seg = m.samples_since_reset(s, now)
    assert [r["used_pct"] for r in seg] == [4.0, 9.0]


def test_samples_since_reset_rollover_without_drop():
    now = 1785000000.0
    old_reset, new_reset = now - 60, now + 18000
    s = _samples([(now - 3600, 20.0, old_reset), (now - 1800, 21.0, old_reset),
                  (now - 900, 22.0, new_reset), (now, 23.0, new_reset)])
    seg = m.samples_since_reset(s, now)
    assert [r["used_pct"] for r in seg] == [22.0, 23.0]


def test_samples_since_reset_ignores_small_wobble():
    now = 1785000000.0
    s = _samples([(now - 3600, 20.0), (now - 1800, 18.0), (now, 21.0)])
    assert len(m.samples_since_reset(s, now)) == 3


def test_burn_rate():
    now = 1785000000.0
    s = _samples([(now - 7200, 10.0), (now - 3600, 20.0), (now, 30.0)])
    assert abs(m.burn_rate(s, now, "5h") - 10.0) < 0.01
    assert m.burn_rate(_samples([(now, 5.0)]), now, "5h") is None
    assert m.burn_rate([], now, "5h") is None
    flat = _samples([(now - 3600, 42.0), (now, 42.0)])
    assert m.burn_rate(flat, now, "5h") == 0.0
    wobble = _samples([(now - 3600, 42.0), (now, 40.0)])
    assert m.burn_rate(wobble, now, "5h") == 0.0
    dup = _samples([(now, 10.0), (now, 20.0)])
    assert m.burn_rate(dup, now, "5h") is None


def test_burn_rate_lookback_excludes_old_samples():
    now = 1785000000.0
    # 5h lookback is 90 min: the 4h-old sample must be ignored
    s = _samples([(now - 4 * 3600, 0.0), (now - 3600, 50.0), (now, 55.0)])
    r5 = m.burn_rate(s, now, "5h")
    assert abs(r5 - 5.0) < 0.01, r5
    # week lookback is 24h: all three samples are in range
    sw = _samples([(now - 4 * 3600, 0.0), (now - 3600, 50.0), (now, 55.0)], label="week")
    rw = m.burn_rate(sw, now, "week")
    assert abs(rw - 13.75) < 0.01, rw


def test_classify_state_hysteresis():
    big, small = 2 * 3600, 10 * 60
    assert m.classify_state(None) == "GATHERING"
    assert m.classify_state(big) == "SAFE"
    assert m.classify_state(-big) == "UNSAFE"
    assert m.classify_state(small) == "TIGHT"
    # same margin, different previous state -> sticky (no flapping)
    assert m.classify_state(small, "UNSAFE") == "UNSAFE"
    assert m.classify_state(-small, "SAFE") == "SAFE"
    assert m.classify_state(big, "UNSAFE") == "TIGHT"
    assert m.classify_state(-big, "SAFE") == "TIGHT"


def test_forecast_safe_and_unsafe():
    now = 1785000000.0
    reset = now + 4 * 3600
    w = {"label": "5h", "used_pct": 50.0, "resets_at": reset}
    slow = _samples([(now - 3600, 45.0), (now, 50.0)], resets_at=reset)
    f = m.forecast(w, slow, now)
    assert f["state"] == "SAFE"
    assert abs(f["rate"] - 5.0) < 0.01
    assert f["spare_pct"] is not None and round(f["spare_pct"]) == 30
    assert abs(f["safe_rate"] - 12.5) < 0.01
    fast = _samples([(now - 3600, 20.0), (now, 50.0)], resets_at=reset)
    f2 = m.forecast(w, fast, now)
    assert f2["state"] == "UNSAFE"
    assert f2["empty_in"] is not None and f2["lead_time"] > 0


def test_forecast_gathering_and_no_reset():
    now = 1785000000.0
    w = {"label": "5h", "used_pct": 10.0, "resets_at": now + 3600}
    f = m.forecast(w, _samples([(now, 10.0)]), now)
    assert f["state"] == "GATHERING" and f["rate"] is None
    wn = {"label": "quota", "used_pct": 10.0, "resets_at": None}
    busy = _samples([(now - 3600, 1.0), (now, 10.0)], label="quota")
    fn = m.forecast(wn, busy, now)
    assert fn["state"] != "UNSAFE" and fn["empty_in"] is not None
    idle = _samples([(now - 3600, 10.0), (now, 10.0)], label="quota")
    fi = m.forecast(wn, idle, now)
    assert fi["state"] == "SAFE" and fi["empty_in"] is None


def test_samples_since_reset_ignores_resets_at_jitter():
    now = 1785000000.0
    # real Claude data: same period, sub-second jitter in resets_at
    s = _samples([(now - 1800, 93.0, 1785691799.214648),
                  (now - 900, 93.0, 1785691799.821485),
                  (now, 94.0, 1785691799.501234)])
    assert len(m.samples_since_reset(s, now)) == 3
    r = m.burn_rate(s, now, "5h")
    assert r is not None and r > 0


def test_update_coach_state_fires_once_and_rearms():
    cache = {}
    reset = 1785691799.214648
    f = {"label": "5h", "used_pct": 91.0, "state": "UNSAFE", "resets_at": reset}
    assert m.update_coach_state(cache, "Claude", f) == (True, True)
    key = "Claude:5h:1785691799"
    assert key in cache["coach"]
    # same condition on the next tick must NOT fire again
    assert m.update_coach_state(cache, "Claude", f) == (False, False)
    # jitter in resets_at must reuse the same key (int truncation)
    # stay within the same second: reset is already .214648, so +0.9 would
    # cross to the next int and falsely mint a new key (brief arithmetic slip)
    f_jitter = dict(f, resets_at=reset + 0.5)
    assert m.update_coach_state(cache, "Claude", f_jitter) == (False, False)
    assert list(cache["coach"]) == [key]
    # recovering below the lines re-arms both flags
    m.update_coach_state(cache, "Claude", dict(f, state="SAFE", used_pct=40.0))
    assert cache["coach"][key]["notified_unsafe"] is False
    assert cache["coach"][key]["notified_90"] is False
    assert m.update_coach_state(cache, "Claude", f) == (True, True)


def test_update_coach_state_90_hysteresis_and_new_period():
    cache = {}
    reset = 1785691799.0
    f90 = {"label": "5h", "used_pct": 90.0, "state": "TIGHT", "resets_at": reset}
    assert m.update_coach_state(cache, "Claude", f90) == (False, True)
    # wobble down to 87 stays armed-off (re-arm only below 85)
    m.update_coach_state(cache, "Claude", dict(f90, used_pct=87.0))
    assert m.update_coach_state(cache, "Claude", f90) == (False, False)
    # below 85 re-arms
    m.update_coach_state(cache, "Claude", dict(f90, used_pct=80.0))
    assert m.update_coach_state(cache, "Claude", f90) == (False, True)
    # a new period is a new key, so it fires again
    assert m.update_coach_state(
        cache, "Claude", dict(f90, resets_at=reset + 18000)) == (False, True)
    assert len(cache["coach"]) == 2


def test_update_coach_state_gathering_never_fires():
    cache = {}
    f = {"label": "5h", "used_pct": 10.0, "state": "GATHERING", "resets_at": None}
    assert m.update_coach_state(cache, "Grok", f) == (False, False)


def test_pick_switch_hint():
    hot = {"label": "5h", "used_pct": 93.0, "state": "UNSAFE"}
    warm = {"label": "week", "used_pct": 59.0, "state": "SAFE"}
    cool = {"label": "week", "used_pct": 3.0, "state": "SAFE"}
    mid = {"label": "week", "used_pct": 33.0, "state": "SAFE"}
    hint = m.pick_switch_hint({"Claude": [hot, warm], "Codex": [cool], "Grok": [mid]})
    assert hint == "Claude 5h nearly out — Codex week at 3%"
    # nothing hot -> no hint
    assert m.pick_switch_hint({"Claude": [warm], "Codex": [cool]}) is None
    # hot but no idle alternative -> no hint
    assert m.pick_switch_hint({"Claude": [hot], "Codex": [warm]}) is None
    assert m.pick_switch_hint({}) is None


def test_coach_key_survives_second_boundary_jitter():
    f_a = {"label": "5h", "used_pct": 93.0, "state": "TIGHT", "resets_at": 1785691799.9}
    key_a = m.coach_key("Claude", f_a)
    coach = {key_a: {}}
    # same period, jitter crossed a second AND a minute boundary
    f_b = dict(f_a, resets_at=1785691800.1)
    assert m.coach_key("Claude", f_b, coach) == key_a
    f_c = dict(f_a, resets_at=1785691799.9 - 2.0)
    assert m.coach_key("Claude", f_c, coach) == key_a
    # a genuinely new period (5h later) is a different key
    f_next = dict(f_a, resets_at=1785691799.9 + 5 * 3600)
    assert m.coach_key("Claude", f_next, coach) != key_a
    # a different window of the same provider never matches
    assert m.coach_key("Claude", dict(f_a, label="week"), coach) != key_a
    # no reset time still yields a stable key
    assert m.coach_key("X", {"label": "q", "resets_at": None, "used_pct": 1.0}) \
        == m.coach_key("X", {"label": "q", "resets_at": None, "used_pct": 2.0})


def test_debounce_holds_across_boundary_jitter():
    cache = {}
    f = {"label": "5h", "used_pct": 91.0, "state": "UNSAFE", "resets_at": 1785691799.9}
    assert m.update_coach_state(cache, "Claude", f) == (True, True)
    assert m.update_coach_state(cache, "Claude", dict(f, resets_at=1785691800.1)) \
        == (False, False)
    assert len(cache["coach"]) == 1


def test_pick_switch_hint_skips_approximate_windows():
    hot = {"label": "5h", "used_pct": 93.0, "state": "UNSAFE"}
    approx = {"label": "~day", "used_pct": 0.0, "state": "SAFE"}
    real = {"label": "week", "used_pct": 3.0, "state": "SAFE"}
    hint = m.pick_switch_hint({"Claude": [hot], "Gemini": [approx], "Codex": [real]})
    assert hint == "Claude 5h nearly out — Codex week at 3%"
    # only approximate alternatives available -> no hint at all
    assert m.pick_switch_hint({"Claude": [hot], "Gemini": [approx]}) is None


def test_prune_coach():
    now = 1785900000.0
    cache = {"coach": {
        "Claude:5h:1785691800": {"state": "SAFE"},      # over a day past
        "Claude:week:1785899000": {"state": "SAFE"},    # recent
        "X:q:0": {"state": "SAFE"},                     # no reset time, kept
    }}
    m.prune_coach(cache, now)
    assert set(cache["coach"]) == {"Claude:week:1785899000", "X:q:0"}


def test_coach_line():
    safe = {"state": "SAFE", "rate": 5.0, "spare_pct": 30.0, "empty_in": 10 * 3600,
            "lead_time": None, "safe_rate": 12.5}
    s = m.coach_line(safe)
    assert "lasts to reset" in s and "30% spare" in s
    assert "5.0%/h now" in s and "safe ≤12.5%/h" in s
    unsafe = {"state": "UNSAFE", "rate": 30.0, "spare_pct": None,
              "empty_in": 90 * 60, "lead_time": 40 * 60, "safe_rate": 8.0}
    u = m.coach_line(unsafe)
    assert "empty in ~1h 30m" in u and "40m before reset" in u
    assert m.coach_line({"state": "GATHERING", "rate": None, "spare_pct": None,
                         "empty_in": None, "lead_time": None,
                         "safe_rate": None}) == "gathering data…"
    idle = {"state": "SAFE", "rate": 0.0, "spare_pct": 60.0, "empty_in": None,
            "lead_time": None, "safe_rate": 9.0}
    assert "no meaningful burn" in m.coach_line(idle)


def test_render_with_forecasts():
    now = time.time()
    provs = [
        {"name": "Claude", "status": "ok", "detail": "", "windows": [
            {"label": "5h", "used_pct": 93.0, "resets_at": now + 3600}]},
        {"name": "Codex", "status": "ok", "detail": "", "windows": [
            {"label": "week", "used_pct": 3.0, "resets_at": now + 86400}]},
    ]
    forecasts = {
        "Claude": [{"label": "5h", "used_pct": 93.0, "state": "UNSAFE", "rate": 20.0,
                    "empty_in": 21 * 60, "lead_time": 39 * 60, "spare_pct": None,
                    "safe_rate": 7.0}],
        "Codex": [{"label": "week", "used_pct": 3.0, "state": "SAFE", "rate": 0.5,
                   "empty_in": None, "lead_time": None, "spare_pct": 85.0,
                   "safe_rate": 4.0}],
    }
    hint = "Claude 5h nearly out — Codex week at 3%"
    out = m.render(provs, now, forecasts, hint)
    title = out.splitlines()[0]
    assert title.startswith("93% !"), title
    assert "color=red" in title
    assert "empty in ~21m" in out and "39m before reset" in out
    assert "lasts to reset" in out
    assert hint in out
    # without forecasts the output must be exactly the pre-coach rendering
    plain = m.render(provs, now)
    assert "!" not in plain.splitlines()[0]
    assert "empty in" not in plain and hint not in plain


def test_pick_switch_hint_skips_providers_with_any_hot_window():
    hot = {"label": "5h", "used_pct": 96.0, "state": "UNSAFE"}
    codex_hot = {"label": "5h", "used_pct": 90.0, "state": "TIGHT"}
    codex_cool = {"label": "week", "used_pct": 3.0, "state": "SAFE"}
    grok_cool = {"label": "week", "used_pct": 33.0, "state": "SAFE"}
    # Codex has a hot window -> not a safe place to send anyone
    assert m.pick_switch_hint({"Claude": [hot],
                               "Codex": [codex_hot, codex_cool]}) is None
    # ...but Grok, entirely cool, is fine
    hint = m.pick_switch_hint({"Claude": [hot],
                               "Codex": [codex_hot, codex_cool],
                               "Grok": [grok_cool]})
    assert hint == "Claude 5h nearly out — Grok week at 33%"


def test_forecast_never_reports_negative_lead_time():
    now = 1785000000.0
    reset = now + 3 * 3600
    w = {"label": "5h", "used_pct": 50.0, "resets_at": reset}
    # empties AFTER the reset, but hysteresis keeps the sticky UNSAFE state
    slow = _samples([(now - 3600, 34.0), (now, 50.0)], resets_at=reset)
    f = m.forecast(w, slow, now, "UNSAFE")
    assert f["state"] == "UNSAFE"
    assert f["lead_time"] is None
    assert "before reset" not in m.coach_line(f)
    assert "empty in ~" in m.coach_line(f)


def test_burn_rate_needs_a_minimum_span():
    now = 1785000000.0
    # 3% over 2.6 minutes: real numbers, meaningless slope
    tiny = _samples([(now - 156.0, 0.0), (now, 3.0)])
    assert m.burn_rate(tiny, now, "5h") is None
    # 15 minutes is enough
    ok = _samples([(now - 900.0, 0.0), (now, 3.0)])
    r = m.burn_rate(ok, now, "5h")
    assert r is not None and abs(r - 12.0) < 0.01


def test_forecast_gathers_until_span_is_meaningful():
    now = 1785000000.0
    reset = now + 4.9 * 3600
    w = {"label": "5h", "used_pct": 3.0, "resets_at": reset}
    fresh = _samples([(now - 156.0, 0.0), (now, 3.0)], resets_at=reset)
    f = m.forecast(w, fresh, now)
    assert f["state"] == "GATHERING", f
    assert f["rate"] is None
    assert m.coach_line(f) == "gathering data…"
    # and a freshly-reset window must never fire a notification
    cache = {}
    assert m.update_coach_state(cache, "Claude", f) == (False, False)


def test_provider_icon():
    icon = m.provider_icon("Claude")
    assert icon is not None
    assert base64.b64decode(icon).startswith(b"\x89PNG\r\n\x1a\n")
    assert m.provider_icon("Codex") and m.provider_icon("Grok") and m.provider_icon("Gemini")
    assert m.provider_icon("Cursor") is None      # no logo shipped, must not raise


def test_render_includes_provider_icons():
    now = time.time()
    provs = [
        {"name": "Claude", "status": "ok", "detail": "", "windows": [
            {"label": "5h", "used_pct": 10.0, "resets_at": now + 3600}]},
        {"name": "Cursor", "status": "not_connected", "detail": "no CLI found",
         "windows": []},
    ]
    out = m.render(provs, now)
    claude_row = next(l for l in out.splitlines() if l.startswith("Claude"))
    assert " image=" in claude_row
    cursor_row = next(l for l in out.splitlines() if l.startswith("Cursor"))
    assert " image=" not in cursor_row      # unknown provider degrades cleanly


def test_render_shows_advisor_lines():
    now = time.time()
    provs = [{"name": "Claude", "status": "ok", "detail": "", "windows": [
        {"label": "week", "used_pct": 55.0, "resets_at": now + 3600}]}]
    advisor = {"recommend": "Use Codex now (≈9h) · fallback Grok (≈6h)",
               "readiness_line": "Ready for: quick fix ✓ · feature ✗"}
    out = m.render(provs, now, None, None, advisor)
    assert "Use Codex now" in out
    assert "Ready for: quick fix ✓" in out
    plain = m.render(provs, now)
    assert "Use Codex now" not in plain and "Ready for" not in plain


if __name__ == "__main__":
    for name, fn in sorted(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print("ok", name)
    print("all tests passed")
