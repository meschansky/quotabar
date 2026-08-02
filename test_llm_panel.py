#!/usr/bin/env python3
"""Assert-based tests for llm_panel pure logic. Run: python3 test_llm_panel.py"""
import importlib.util
import json
import tempfile
import time
from pathlib import Path

spec = importlib.util.spec_from_file_location("llm_panel", Path(__file__).parent / "llm_panel.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)


def _write(p, text):
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(text)


def test_skill_description_inline():
    with tempfile.TemporaryDirectory() as td:
        f = Path(td) / "SKILL.md"
        _write(f, "---\nname: x\ndescription: Does a thing well.\n---\nbody\n")
        assert m.skill_description(f) == "Does a thing well."


def test_skill_description_folded_and_truncated():
    with tempfile.TemporaryDirectory() as td:
        f = Path(td) / "SKILL.md"
        _write(f, "---\nname: x\ndescription: >\n  " + "long " * 40 + "\n  tail\nlicense: MIT\n---\n")
        d = m.skill_description(f)
        assert d.startswith("long long") and d.endswith("…") and len(d) == 101


def test_skill_description_missing_or_malformed():
    with tempfile.TemporaryDirectory() as td:
        f = Path(td) / "SKILL.md"
        _write(f, "no frontmatter here\n")
        assert m.skill_description(f) == ""
        assert m.skill_description(Path(td) / "absent.md") == ""


def test_list_skills():
    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        _write(root / "beta" / "SKILL.md", "---\ndescription: B skill.\n---\n")
        _write(root / "alpha" / "SKILL.md", "---\ndescription: A skill.\n---\n")
        (root / "not-a-skill").mkdir()
        (root / "loose-file.md").write_text("x")
        out = m.list_skills(root)
        assert [(n, d) for n, d, _ in out] == [("alpha", "A skill."), ("beta", "B skill.")]
        assert m.list_skills(root / "nope") == []


def test_list_plugins_depths():
    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        (root / "market1" / "plugA").mkdir(parents=True)
        (root / "market1" / "plugB").mkdir()
        (root / "market2" / "plugC").mkdir(parents=True)
        (root / "stray.json").write_text("{}")
        d2 = m.list_plugins(root, 2)
        assert [n for n, _ in d2] == ["market1/plugA", "market1/plugB", "market2/plugC"]
        d1 = m.list_plugins(root / "market1", 1)
        assert [n for n, _ in d1] == ["plugA", "plugB"]
        assert m.list_plugins(root / "nope", 1) == []


def test_first_existing():
    with tempfile.TemporaryDirectory() as td:
        real = Path(td) / "real.md"
        real.write_text("x")
        assert m.first_existing([Path(td) / "no.md", real]) == real
        assert m.first_existing([Path(td) / "no.md"]) is None


def test_app_icon_path():
    for icon in (m.app_icon_path(), m.RAIL_ICON):
        assert icon.read_bytes().startswith(b"\x89PNG\r\n\x1a\n")


def test_blend():
    assert m.blend("#000000", "#ffffff", 0) == "#ffffff"
    assert m.blend("#000000", "#ffffff", 1) == "#000000"
    assert m.blend("#000000", "#ffffff", 0.5) == "#808080"


def test_gauge_segments():
    empty = m.gauge_segments(0)
    assert empty == [m.TRACK] * m.SEGMENTS
    assert m.gauge_segments(100) == m.RAMP
    segs = m.gauge_segments(72)          # 72% of 16 = 11.52 segments
    assert segs[:11] == m.RAMP[:11]
    assert segs[11] not in (m.RAMP[11], m.TRACK)   # partial segment is dimmed
    assert segs[12:] == [m.TRACK] * 4
    assert m.gauge_segments(-5) == [m.TRACK] * m.SEGMENTS
    assert m.gauge_segments(150) == m.RAMP


def test_dot_color():
    assert m.dot_color(None) not in (m.OK, m.WATCH, m.OVER)
    assert m.dot_color(59.9) == m.OK
    assert m.dot_color(60) == m.WATCH
    assert m.dot_color(84.9) == m.WATCH
    assert m.dot_color(85) == m.OVER          # 85% is the danger line


def test_status_pill():
    w = [{"label": "5h", "used_pct": 38.0}, {"label": "week", "used_pct": 72.0}]
    text, fg, _ = m.status_pill(w)
    assert text == "week at 72% — watch" and fg == m.WATCH
    assert m.status_pill([{"label": "5h", "used_pct": 91.0}])[0] == "5h at 91% — critical"
    assert m.status_pill([{"label": "5h", "used_pct": 12.0}])[0] == "5h at 12% — healthy"
    assert m.status_pill([])[0] == "no usage data yet"


def test_windows_and_others():
    now = time.time()
    cache = {"fetch_claude": {"ts": now - 240, "data": {
        "windows": [{"label": "week", "used_pct": 54.0, "resets_at": now + 86400}]}}}
    assert m.worst_pct(m.windows_for(cache, "fetch_claude")) == 54.0
    assert m.windows_for(cache, "fetch_grok") == []
    others = m.other_providers(cache, "fetch_claude")
    assert [p["name"] for _, p, _ in others] == ["Codex", "Grok", "Gemini"]
    assert all(pct is None for _, _, pct in others)
    assert m.other_providers(cache, "fetch_codex")[0][2] == 54.0
    assert 235 < m.cache_age(cache) < 245
    assert m.cache_age({}) is None


def test_ui_smoke():
    """Build the real window for every provider — catches layout/attribute errors."""
    try:
        import tkinter  # noqa: F401
    except ImportError:
        print("   (skipped: this python has no tkinter)")
        return
    m.main(smoke=True)


if __name__ == "__main__":
    for name, fn in sorted(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print("ok", name)
    print("all tests passed")
