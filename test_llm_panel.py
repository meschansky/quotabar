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
    icon = m.app_icon_path()
    assert icon.name == "llm-usage-icon.png"
    assert icon.read_bytes().startswith(b"\x89PNG\r\n\x1a\n")


def test_usage_lines():
    now = time.time()
    cache = {"fetch_claude": {"ts": now - 120, "data": {
        "name": "Claude", "status": "ok", "detail": "",
        "windows": [{"label": "week", "used_pct": 54.0, "resets_at": now + 2 * 86400 + 4 * 3600 + 30}]}}}
    lines = m.usage_lines(cache, "fetch_claude")
    assert any("week" in l and "54%" in l and "2d 4h" in l for l in lines)
    assert m.usage_lines({}, "fetch_grok") == ["no usage data yet — the menu bar widget populates it"]


if __name__ == "__main__":
    for name, fn in sorted(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print("ok", name)
    print("all tests passed")
