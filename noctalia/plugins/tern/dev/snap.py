#!/usr/bin/env python3
"""The snapshot the Noctalia reader uses for one window key: among
<pid>.<key>.<start>-<n>.json files whose pid is alive with that start time, the largest n
(lib/snapshot.luau, M.newer).

usage: snap.py SNAPDIR [KEY]   -> prints the path, nothing when there is none
"""
import os
import re
import sys

NAME = re.compile(r"^(\d+)\.([^.]+)\.(\d+)-(\d+)\.json$")


def start_time(pid):
    try:
        stat = open(f"/proc/{pid}/stat").read()
    except OSError:
        return None
    return stat[stat.rindex(")") + 2:].split()[19]


def main():
    snapdir = sys.argv[1]
    key = sys.argv[2] if len(sys.argv) > 2 else "main"
    best = None
    for name in os.listdir(snapdir):
        m = NAME.match(name)
        if not m or m.group(2) != key or start_time(m.group(1)) != m.group(3):
            continue
        rank = int(m.group(4))
        if best is None or rank > best[0]:
            best = (rank, name)
    if best:
        print(os.path.join(snapdir, best[1]))


main()
