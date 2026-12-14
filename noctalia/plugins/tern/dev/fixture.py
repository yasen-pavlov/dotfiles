#!/usr/bin/env python3
"""Snapshot v1 fixtures with the boards' fictional names (dev only).

Fake agents cannot give a model, a last message or a second host, so the states that show those
are fed to the service as a snapshot file owned by a live holder process of the harness.

usage: fixture.py NAME PID PID_START > $SNAPDIR/<PID>.main.<PID_START>-1.json
NAME: typical | crowded | quiet | empty | working | waiting | unseen | hostoff | reallike | edge-open | edge-quiet | long
"""
import json
import sys
import time

NOW = int(time.time())
G = {
    "laptop": "\U000F0322", "apple": "\uf179", "book": "\uf02d", "puzzle": "\uf12e", "tube": "\U000F0668",
    "calendar": "\uf073", "db": "\uf1c0", "bug": "\uf188", "scale": "\uf24e", "chart": "\uf080",
    "globe": "\uf0ac", "leaf": "\uf06c", "key": "\uf084", "cloud": "\uf0c2", "cube": "\uf1b2",
}


class Snap:
    def __init__(self, pid, start):
        self.pid, self.start = pid, start
        self.hosts = [{"id": 0, "name": "forge", "state": "connected", "local": True}]
        self.sessions, self.tabs, self.panes = [], [], []
        self.next = 1000
        self.focused = None

    def nid(self):
        self.next += 1
        return self.next

    def host(self, name, state="connected"):
        hid = (len(self.hosts)) << 32
        self.hosts.append({"id": hid, "name": name, "state": state, "local": False})
        return hid

    def session(self, name, host=0, current=False):
        sid = self.nid() + host
        self.sessions.append({"id": sid, "name": name, "host": host, "current": current, "locked": False})
        return sid

    def tab(self, session, title):
        tid = self.nid() + (session & ~0xFFFFFFFF)
        pos = sum(1 for t in self.tabs if t["session"] == session) + 1
        self.tabs.append({"id": tid, "session": session, "position": pos, "title": title, "name": None})
        return tid

    def agent(self, session, glyph, tag, title, state, age_s=None, model="Opus 5.5", message=None, alert=False,
              exited=None, parked=False):
        # A parked pane has no tab in the snapshot (and so no session).
        tid = None if parked else self.tab(session, tag.lower())
        pane = self.nid() + (session & ~0xFFFFFFFF)
        self.panes.append({
            "pane": pane, "tab": tid, "kind": "agent", "title": f"{G[glyph]} {tag}: {title}",
            "cwd": f"/home/muty/code/{tag.lower()}", "program": "omp", "parked": parked, "floating": False,
            "busy": state == "working", "at_prompt": state != "working", "alert": alert, "exited": exited,
            "running": None, "last": None,
            "agent": {"state": state, "since": None if age_s is None else NOW - age_s, "model": model,
                      "command": "omp", "last_message": message},
        })
        return pane

    def shell(self, session, line, running_s=None, last_status=None, alert=False, cwd=None):
        tid = self.tab(session, line.split()[0])
        pane = self.nid() + (session & ~0xFFFFFFFF)
        self.panes.append({
            "pane": pane, "tab": tid, "kind": "terminal", "title": line, "cwd": cwd or "/home/muty/code",
            "program": "zsh", "parked": False, "floating": False, "busy": running_s is not None,
            "at_prompt": running_s is None, "alert": alert, "exited": None,
            "running": {"line": line, "since": NOW - running_s} if running_s is not None else None,
            "last": {"line": line, "status": last_status, "took_ms": 41000} if last_status is not None else None,
            "agent": None,
        })
        return pane

    def json(self):
        return json.dumps({
            "v": 1, "seq": 1, "pid": self.pid, "pid_start": self.start, "window_key": "", "at": NOW,
            "focused": self.focused, "hosts": self.hosts, "sessions": self.sessions, "tabs": self.tabs,
            "panes": self.panes, "results": [],
        }, ensure_ascii=False)


Q_FORGE = ("Should I drop the arm64 musl target, or keep building it on the slow runner? The last three runs "
           "took 41 minutes each, and nobody has downloaded the musl build since 0.7.")
Q_ICLOUD = "Are you at the Mac for the iCloud step?"
Q_RULES = "Plan ready: 14 rules merged into 6. Approve?"


def typical(s, kite_state="connected"):
    kite = s.host("kite", kite_state)
    harbor = s.session("harbor", current=True)
    s.agent(harbor, "laptop", "FORGE", "Rebuild the release pipeline", "waiting_input", 14 * 60, "Opus 5.5", Q_FORGE)
    s.agent(harbor, "book", "HARBOR", "Draft the 0.9 changelog", "working", 31 * 60, "Fable 5.2")
    atlas = s.session("atlas")
    s.agent(atlas, "puzzle", "ATLAS", "Migrate tile cache to zstd", "working", 2 * 3600, "Fable 5.2")
    s.agent(atlas, "tube", "TILES", "Profile the tile renderer", "idle", 22 * 60, "Opus 5.5", "Done: 3 hot paths.", alert=True)
    notes = s.session("notes")
    s.agent(notes, "calendar", "WEEKLY", "Run the weekly review", "idle", 6 * 60, "Opus 5.5", "Review written.", alert=True)
    ledger = s.session("ledger")
    s.agent(ledger, "db", "LEDGER", "Reconcile November imports", "working", 12 * 60, "GPT-6.1 Sol")
    s.agent(ledger, "chart", "CHARTS", "Monthly spend charts", "idle", 3 * 3600, "Opus 5.5")
    beacon = s.session("beacon")
    s.agent(beacon, "bug", "BEACON", "Fix the flaky websocket test", "working", 4 * 60, "Gemini Neon")
    s.agent(beacon, "globe", "DOCS", "Proofread the API docs", "idle", 2 * 3600, "Opus 5.5")
    s.shell(beacon, "cargo test --workspace", running_s=3 * 60, cwd="/home/muty/code/beacon")
    scratch = s.session("scratch")
    s.agent(scratch, "leaf", "NOTES", "Tidy scratch notes", "idle", 5 * 3600, "Opus 5.5")
    s.shell(scratch, "rsync -a photos/ kite:archive/", last_status=23, alert=True, cwd="/home/muty/scratch")
    field = s.session("field", host=kite)
    s.agent(field, "apple", "ICLOUD", "Move the photo library", "waiting_input", 20, "Fable 5.2", Q_ICLOUD)
    s.agent(scratch, "leaf", "SPIKE", "Try the arena allocator", "idle", 8 * 3600, "Opus 5.5", parked=True)


def crowded(s):
    kite = s.host("kite")
    harbor = s.session("harbor", current=True)
    s.agent(harbor, "laptop", "FORGE", "Rebuild the release pipeline", "waiting_input", 31 * 60, "Opus 5.5", Q_FORGE)
    s.agent(harbor, "book", "HARBOR", "Draft the 0.9 changelog", "working", 31 * 60, "Fable 5.2")
    s.agent(harbor, "book", "RELNOTE", "Release notes", "working", 9 * 60, "Fable 5.2")
    for i, t in enumerate(["CI", "BUMP", "TAG"]):
        s.agent(harbor, "cube", t, "Housekeeping " + t.lower(), "idle", 3600 + i, "Opus 5.5")
    atlas = s.session("atlas")
    s.agent(atlas, "puzzle", "ATLAS", "Migrate tile cache to zstd", "working", 2 * 3600, "Fable 5.2")
    s.agent(atlas, "tube", "TILES", "Profile the tile renderer", "idle", 22 * 60, "Opus 5.5", "Done.", alert=True)
    notes = s.session("notes")
    s.agent(notes, "scale", "RULES", "Tidy categorisation rules", "waiting_input", 9 * 60, "Opus 5.5", Q_RULES)
    s.agent(notes, "calendar", "WEEKLY", "Run the weekly review", "idle", 3600, "Opus 5.5")
    s.agent(notes, "calendar", "DAILY", "Daily note", "idle", 7200, "Opus 5.5")
    ledger = s.session("ledger")
    for t in ["LEDGER", "IMPORT", "FX"]:
        s.agent(ledger, "db", t, "Reconcile " + t.lower(), "working", 12 * 60, "GPT-6.1 Sol")
    beacon = s.session("beacon")
    s.shell(beacon, "cargo test --workspace", last_status=101, alert=True, cwd="/home/muty/code/beacon")
    s.agent(beacon, "bug", "BEACON", "Fix the flaky websocket test", "idle", 3600, "Gemini Neon")
    n = 0
    for name in ["quarry", "lantern", "orbit", "pylon"]:
        sid = s.session(name)
        for _ in range(2 if name != "quarry" else 3):
            n += 1
            s.agent(sid, "leaf", f"Q{n}", f"Quiet task {n}", "idle", 7200, "Opus 5.5")
    field = s.session("field", host=kite)
    s.agent(field, "apple", "ICLOUD", "Move the photo library", "waiting_input", 2 * 60, "Fable 5.2", Q_ICLOUD)
    s.agent(field, "key", "KEYS", "Rotate the SSH keys", "idle", 7200, "Opus 5.5")
    scratch = s.session("scratch")
    s.agent(scratch, "leaf", "NOTES", "Tidy scratch notes", "idle", 5 * 3600, "Opus 5.5")
    s.agent(scratch, "cloud", "SYNC", "Check sync", "idle", 5 * 3600, "Opus 5.5")


def quiet(s):
    kite = s.host("kite")
    plan = [("harbor", 2), ("atlas", 2), ("notes", 1), ("ledger", 2), ("beacon", 2), ("scratch", 1)]
    n = 0
    for name, count in plan:
        sid = s.session(name, current=name == "harbor")
        for _ in range(count):
            n += 1
            s.agent(sid, "calendar" if name == "notes" else "leaf", "WEEKLY" if name == "notes" else f"T{n}",
                    "Run the weekly review" if name == "notes" else f"Task {n}", "idle", 3600, "Opus 5.5")
    field = s.session("field", host=kite)
    s.agent(field, "apple", "ICLOUD", "Move the photo library", "idle", 3600, "Fable 5.2")


def empty(s):
    sid = s.session("harbor", current=True)
    s.tab(sid, "zsh")


def working(s):
    harbor = s.session("harbor", current=True)
    s.agent(harbor, "book", "HARBOR", "Draft the 0.9 changelog", "working", 31 * 60, "Fable 5.2")
    atlas = s.session("atlas")
    s.agent(atlas, "puzzle", "ATLAS", "Migrate tile cache to zstd", "working", 2 * 3600, "Fable 5.2")
    ledger = s.session("ledger")
    s.agent(ledger, "db", "LEDGER", "Reconcile November imports", "working", 12 * 60, "GPT-6.1 Sol")
    beacon = s.session("beacon")
    s.agent(beacon, "bug", "BEACON", "Fix the flaky websocket test", "working", 4 * 60, "Gemini Neon")
    s.agent(beacon, "globe", "DOCS", "Proofread the API docs", "idle", 2 * 3600, "Opus 5.5")


def waiting(s):
    kite = s.host("kite")
    harbor = s.session("harbor", current=True)
    s.agent(harbor, "laptop", "FORGE", "Rebuild the release pipeline", "waiting_input", 14 * 60, "Opus 5.5", Q_FORGE)
    field = s.session("field", host=kite)
    s.agent(field, "apple", "ICLOUD", "Move the photo library", "waiting_input", 20, "Fable 5.2", Q_ICLOUD)


def unseen(s):
    atlas = s.session("atlas", current=True)
    s.agent(atlas, "tube", "TILES", "Profile the tile renderer", "idle", 22 * 60, "Opus 5.5", "Done.", alert=True)
    notes = s.session("notes")
    s.agent(notes, "calendar", "WEEKLY", "Run the weekly review", "idle", 6 * 60, "Opus 5.5", "Done.", alert=True)


def hostoff(s):
    kite = s.host("kite", "disconnected")
    harbor = s.session("harbor", current=True)
    s.agent(harbor, "book", "HARBOR", "Draft the 0.9 changelog", "working", 31 * 60, "Fable 5.2")
    atlas = s.session("atlas")
    s.agent(atlas, "puzzle", "ATLAS", "Migrate tile cache to zstd", "working", 2 * 3600, "Fable 5.2")
    ledger = s.session("ledger")
    s.agent(ledger, "db", "LEDGER", "Reconcile November imports", "working", 12 * 60, "GPT-6.1 Sol")
    beacon = s.session("beacon")
    s.agent(beacon, "bug", "BEACON", "Fix the flaky websocket test", "working", 4 * 60, "Gemini Neon")
    s.session("field", host=kite)


def reallike(s):
    """Like the user's own panel: 16 rows in 12 groups (one Parked), 2 working, 1 unseen shell,
    the rest idle and seen, nobody waiting."""
    plan = [("dotfiles", ["idle", "idle"]), ("nexus", ["working", "idle"]), ("choregos", ["idle", "idle"]),
            ("aether", ["working"]), ("odium", ["shell", "idle"]), ("finance", ["idle"]), ("notes", ["idle"]),
            ("simrig", ["idle"]), ("tern", ["idle"]), ("manifold", ["idle"]), ("u9k", ["idle"])]
    n = 0
    last = None
    for name, kinds in plan:
        last = s.session(name, current=name == "dotfiles")
        for kind in kinds:
            n += 1
            if kind == "shell":
                s.shell(last, "docker compose pull", last_status=0, alert=True, cwd="/home/muty/odium")
            else:
                s.agent(last, "leaf", f"A{n}", f"Task {n}", kind, 3600 + n, "Opus 5.5")
    s.agent(last, "leaf", "SPIKE", "Try the arena allocator", "idle", 8 * 3600, "Opus 5.5", parked=True)


# The largest `drift` session that still fits the panel without folding (level "open"):
# edge-open has EDGE_OPEN idle agents in it, edge-quiet one more. dev/panel-fixture.lua builds the
# same lists from lib/panelmodel.luau and fails when this number no longer is the boundary. The
# question wraps to two lines.
EDGE_OPEN = 12
Q_EDGE = "Should I drop the arm64 musl target, or keep building it on the slow runner for now?"


def edge(s, n):
    harbor = s.session("harbor", current=True)
    s.agent(harbor, "laptop", "FORGE", "Rebuild the release pipeline", "waiting_input", 14 * 60, "Opus 5.5", Q_EDGE)
    s.agent(harbor, "book", "HARBOR", "Draft the 0.9 changelog", "working", 31 * 60, "Fable 5.2")
    atlas = s.session("atlas")
    s.agent(atlas, "puzzle", "ATLAS", "Migrate tile cache to zstd", "working", 2 * 3600, "Fable 5.2")
    drift = s.session("drift")
    for i in range(n):
        s.agent(drift, "leaf", f"D{i + 1}", f"Idle task {i + 1}", "idle", 3600 + i, "Opus 5.5")


def long(s):
    """Titles and commands longer than their rows, a tag at its width limit and a one-letter title."""
    harbor = s.session("harbor", current=True)
    s.agent(harbor, "laptop", "FORGE", "Decide whether the arm64 musl target stays in the release matrix or goes",
            "waiting_input", 14 * 60, "Opus 5.5", "Drop it, or keep building it on the slow runner?")
    s.agent(harbor, "book", "HARBOR", "Replace u9k with Noctalia Tern plugin and retire the old bar widget", "working",
            31 * 60, "Fable 5.2")
    s.agent(harbor, "globe", "NOTEBOOK", "Compare Mac notebook setup with the workstation", "idle", 2 * 3600, "Opus 5.5",
            alert=True)
    atlas = s.session("atlas")
    s.agent(atlas, "puzzle", "MIGRATIONS-TILECACHE", "Migrate every tile cache shard to zstd and verify the checksums",
            "working", 2 * 3600, "GPT-6.1 Sol")
    s.agent(atlas, "tube", "X", "Y", "working", 5 * 60, "Fable 5.2")
    beacon = s.session("beacon")
    s.shell(beacon, "cargo test --workspace --all-features -- --test-threads=1 reconnect_under_load",
            running_s=3 * 60, cwd="/home/muty/code/beacon")
    s.shell(beacon, "rsync -a --delete photos/ kite:archive/photos-2026-december-backup/", last_status=23, alert=True,
            cwd="/home/muty/scratch")


SCENARIOS = {"typical": typical, "crowded": crowded, "quiet": quiet, "empty": empty, "working": working,
             "waiting": waiting, "unseen": unseen, "hostoff": hostoff, "reallike": reallike,
             "edge-open": lambda s: edge(s, EDGE_OPEN), "edge-quiet": lambda s: edge(s, EDGE_OPEN + 1), "long": long}

if __name__ == "__main__":
    name, pid, start = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
    snap = Snap(pid, start)
    SCENARIOS[name](snap)
    print(snap.json())
