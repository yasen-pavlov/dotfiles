#!/usr/bin/env python3
"""Validate a bridge snapshot file against snapshot schema v1 (contract "Snapshot schema v1").

usage: validate.py SNAPSHOT.json   -> prints problems, exit 1 when there are any
"""
import json
import os
import sys
import unicodedata

AGENT_STATES = {"working", "waiting_input", "idle", "exited"}
SHELL_KINDS = {"terminal", "agent"}
LINE_CHARS = 200
# The bridge's cuts (characters): titles, folders, programs, agent commands, names.
CAPS = {"title": 300, "cwd": 4096, "program": 100, "command": 200, "name": 100, "model": 100}
MESSAGE_CHARS = 280
LIMIT = 256 * 1024

problems = []


def bad(where, what):
    problems.append(f"{where}: {what}")


def is_int(v):
    return isinstance(v, int) and not isinstance(v, bool)


def check_type(where, value, kinds, nullable=False):
    if value is None:
        if not nullable:
            bad(where, "is null")
        return False
    ok = any(is_int(value) if k is int else isinstance(value, k) for k in kinds)
    if not ok:
        bad(where, f"has type {type(value).__name__}")
    return ok


def need(obj, key, where):
    if key not in obj:
        bad(where, f"lacks {key}")
        return None
    return obj[key]


def need_array(obj, key):
    value = obj.get(key)
    if not isinstance(value, list):
        bad(key, "missing or not an array" if value is None else f"is a {type(value).__name__}, not an array")
        return []
    return value


def cap(where, obj, key):
    value = obj.get(key) if isinstance(obj, dict) else None
    if isinstance(value, str) and len(value) > CAPS[key]:
        bad(f"{where}.{key}", f"{len(value)} chars, over {CAPS[key]}")


def main(path):
    size = os.path.getsize(path)
    if size > LIMIT:
        bad("file", f"{size} bytes, over 256 KiB")
    with open(path, encoding="utf-8") as f:
        snap = json.load(f)
    if "truncated" in snap and snap["truncated"] is not True:
        bad("truncated", "present but not true")
    if snap.get("v") != 1:
        bad("v", f"is {snap.get('v')!r}")
    for key, kinds, nullable in [
        ("seq", (int,), False),
        ("pid", (int,), False),
        ("pid_start", (int,), False),
        ("window_key", (str,), False),
        ("at", (int,), False),
        ("focused", (int,), True),
    ]:
        check_type(key, need(snap, key, "snapshot"), kinds, nullable)

    hosts = need_array(snap, "hosts")
    for i, h in enumerate(hosts):
        w = f"hosts[{i}]"
        check_type(w + ".id", need(h, "id", w), (int,))
        check_type(w + ".name", need(h, "name", w), (str,), True)
        cap(w, h, "name")
        check_type(w + ".state", need(h, "state", w), (str,), True)
        check_type(w + ".local", need(h, "local", w), (bool,))

    sessions = need_array(snap, "sessions")
    session_rank = {}
    for i, s in enumerate(sessions):
        w = f"sessions[{i}]"
        check_type(w + ".id", need(s, "id", w), (int,))
        check_type(w + ".name", need(s, "name", w), (str,), True)
        cap(w, s, "name")
        check_type(w + ".host", need(s, "host", w), (int,), True)
        check_type(w + ".current", need(s, "current", w), (bool,))
        check_type(w + ".locked", need(s, "locked", w), (bool,))
        session_rank[s.get("id")] = i
    host_ids = {h.get("id") for h in hosts}
    for s in sessions:
        if s.get("host") is not None and s.get("host") not in host_ids:
            bad("sessions", f"session {s.get('id')} names unknown host {s.get('host')}")

    tabs = need_array(snap, "tabs")
    tab_rank = {}
    previous = None
    for i, t in enumerate(tabs):
        w = f"tabs[{i}]"
        check_type(w + ".id", need(t, "id", w), (int,))
        check_type(w + ".session", need(t, "session", w), (int,), True)
        check_type(w + ".position", need(t, "position", w), (int,), True)
        check_type(w + ".title", need(t, "title", w), (str,), True)
        check_type(w + ".name", need(t, "name", w), (str,), True)
        cap(w, t, "title")
        cap(w, t, "name")
        key = (session_rank.get(t.get("session"), 10**9), t.get("position") or 0)
        if previous is not None and key < previous:
            bad(w, "out of Tern's order (session, then position)")
        previous = key
        tab_rank[t.get("id")] = i

    panes = need_array(snap, "panes")
    previous = None
    for i, p in enumerate(panes):
        w = f"panes[{i}]"
        check_type(w + ".pane", need(p, "pane", w), (int,))
        tab = need(p, "tab", w)
        check_type(w + ".tab", tab, (int,), True)
        if tab is not None and tab not in tab_rank:
            bad(w, f"names unknown tab {tab}")
        kind = need(p, "kind", w)
        check_type(w + ".kind", kind, (str,), True)
        check_type(w + ".title", need(p, "title", w), (str,), True)
        cap(w, p, "title")
        rank = tab_rank.get(tab, 10**9)
        if previous is not None and rank < previous:
            bad(w, "out of Tern's order (tab order)")
        previous = rank
        if kind not in SHELL_KINDS and p.get("agent") is None:
            extra = set(p) - {"pane", "tab", "kind", "title"}
            if extra:
                bad(w, f"kind {kind} carries {sorted(extra)}")
            continue
        check_type(w + ".cwd", need(p, "cwd", w), (str,), True)
        check_type(w + ".program", need(p, "program", w), (str,), True)
        cap(w, p, "cwd")
        cap(w, p, "program")
        for key in ("parked", "floating", "busy", "at_prompt", "alert"):
            check_type(f"{w}.{key}", need(p, key, w), (bool,))
        check_type(w + ".exited", need(p, "exited", w), (int,), True)
        running = need(p, "running", w)
        if running is not None and check_type(w + ".running", running, (dict,)):
            line = need(running, "line", w + ".running")
            if check_type(w + ".running.line", line, (str,)) and len(line) > LINE_CHARS:
                bad(w + ".running.line", f"{len(line)} chars")
            check_type(w + ".running.since", need(running, "since", w + ".running"), (int,))
        last = need(p, "last", w)
        if last is not None and check_type(w + ".last", last, (dict,)):
            line = need(last, "line", w + ".last")
            if check_type(w + ".last.line", line, (str,)) and len(line) > LINE_CHARS:
                bad(w + ".last.line", f"{len(line)} chars")
            check_type(w + ".last.status", need(last, "status", w + ".last"), (int,), True)
            check_type(w + ".last.took_ms", need(last, "took_ms", w + ".last"), (int, float), True)
        agent = need(p, "agent", w)
        if agent is not None and check_type(w + ".agent", agent, (dict,)):
            a = w + ".agent"
            state = need(agent, "state", a)
            if state not in AGENT_STATES:
                bad(a + ".state", f"is {state!r}")
            check_type(a + ".since", need(agent, "since", a), (int,), True)
            model = need(agent, "model", a)
            if check_type(a + ".model", model, (str,), True) and model:
                if unicodedata.category(model[-1]) == "Co" or model != model.strip():
                    bad(a + ".model", "ends in a private-use glyph or blank")
            check_type(a + ".command", need(agent, "command", a), (str,), True)
            cap(a, agent, "command")
            cap(a, agent, "model")
            msg = need(agent, "last_message", a)
            if check_type(a + ".last_message", msg, (str,), True):
                if len(msg) > MESSAGE_CHARS:
                    bad(a + ".last_message", f"{len(msg)} chars")
                if msg != " ".join(msg.split()):
                    bad(a + ".last_message", "whitespace not collapsed")

    results = need_array(snap, "results")
    if len(results) > 32:
        bad("results", f"{len(results)} entries, over 32")
    for i, r in enumerate(results):
        w = f"results[{i}]"
        check_type(w + ".id", need(r, "id", w), (str,))
        ok = need(r, "ok", w)
        check_type(w + ".ok", ok, (bool,))
        if ok is False:
            check_type(w + ".error", need(r, "error", w), (str,))
        if "lines_dropped" in r:
            check_type(w + ".lines_dropped", r["lines_dropped"], (bool,))
            if "lines" in r:
                bad(w, "lines_dropped together with lines")
        if "lines" in r:
            for j, line in enumerate(r["lines"]):
                if not isinstance(line, str) or len(line) > LINE_CHARS:
                    bad(f"{w}.lines[{j}]", "not a string of at most 200 chars")


if __name__ == "__main__":
    main(sys.argv[1])
    for p in problems:
        print(p)
    sys.exit(1 if problems else 0)
