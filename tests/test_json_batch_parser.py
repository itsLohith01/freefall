"""Tests for JSON action-array batch parsing and AX target-frame fast path."""

from freefall.commands import Command, LineParser, parse_all
from freefall.elements import parse_table


def _table():
    return parse_table(
        {
            "table": "t1",
            "frame_seq": 5,
            "frame": [1280, 720],
            "elements": [
                {"n": 1, "role": "AXTextField", "placeholder": "Search", "x": 100, "y": 40, "w": 200, "h": 30},
                {"n": 2, "role": "AXButton", "title": "Go", "x": 320, "y": 40, "w": 60, "h": 30},
            ],
        }
    )


def test_json_action_array_parses_all_primitives_and_resolves_ax_first():
    t = _table()
    reply = """```json
[
  {"action": "click", "target": "Search", "x": 999, "y": 999},
  {"action": "type", "text": "freefall"},
  {"action": "key", "key": "return"},
  {"action": "scroll", "x": 400, "y": 300, "dx": 0, "dy": 240},
  {"action": "move", "x": 120, "y": 80}
]
```"""
    cmds = parse_all(reply, width=1280, height=720, elements=t)
    assert [c.verb for c in cmds] == ["el_press", "type", "press", "scroll", "move"]
    assert all(isinstance(c, Command) for c in cmds)
    # AX tree frame resolved Search -> #1 instead of vision coordinates (999, 999).
    assert cmds[0].args["el"] == 1
    assert cmds[1].args["text"] == "freefall"
    assert cmds[2].args["keys"] == ["return"]
    assert cmds[3].args["dy"] == 240
    assert cmds[4].args["x"] == 120 and cmds[4].args["y"] == 80


def test_json_click_falls_back_to_vision_coords_when_no_ax_match():
    t = _table()
    cmds = parse_all('[{"action": "click", "target": "Missing", "x": 222, "y": 333}]', width=1280, height=720, elements=t)
    assert len(cmds) == 1 and cmds[0].verb == "click"
    assert cmds[0].args["x"] == 222 and cmds[0].args["y"] == 333


def test_line_commands_remain_valid_alongside_json_batch():
    p = LineParser(width=1280, height=720, elements=_table())
    out = p.feed('click #2\ntype "ok"\npress return\n') + p.flush()
    assert [c.verb for c in out] == ["el_press", "type", "press"]


def test_element_table_resolve_name_prefers_exact_match():
    t = _table()
    hit = t.resolve_name("go")
    assert hit is not None and hit[0] == 2
    assert t.frame_center(2) == (350, 55)
    assert t.resolve_name("nonexistent") is None
