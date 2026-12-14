# noctalia-bridge

A Tern plugin (window half only) that publishes each Tern window's sessions, tabs, panes and agents
for the Noctalia plugin `muty/tern`, and runs the commands that plugin sends back. Install it with
`tern plugin link <this directory>`; `tern plugin list` then shows
`noctalia-bridge 1.0.0 Noctalia bridge — 0 blocks, 0 lenses, window  ready`.

## Files

In `$XDG_RUNTIME_DIR/tern-noctalia/` (created mode 0700). Every load of the bridge in a Tern window
is a generation `<gen>` = `<pid_start>-<n>`: the window process's start time, then a number that
grows with every load in that process. A generation owns exactly two files, `<base>` being
`<pid>.<key>.<gen>` (`<pid>` the Tern window process, `<key>` its window key, `main` for the first
window):

| File | What |
| --- | --- |
| `<base>.json` | Snapshot v1 |
| `<base>.cmd` | Commands, one JSON object per line, appended by Noctalia. Created empty |

- A generation writes, reads and removes only its own files. When the bridge is turned off or
  reloaded it deletes its two files; until the next generation's first snapshot, Noctalia shows
  "bridge not loaded".
- At load the bridge deletes, by file name only, the files of windows whose process is gone or was
  replaced (the start time in the name differs from the live process's), and the older generations
  of its own window. So the agents' last messages never outlive their window. Files of another
  live window are never touched.
- A reader takes, per `<pid>.<key>`, the live snapshot of the highest generation (the largest
  `n`; never `at`, which is wall-clock time) and appends commands to the `.cmd` file with the
  same `<base>`.
- Only newline-terminated lines are commands; a line over 64 KiB is skipped. Commands that
  arrive together run together and the window publishes once after them (at least every 8
  commands; `results` keeps the last 32, so consecutive snapshots of a batch overlap). A
  command in flight while the bridge reloads is lost; Noctalia reports it as a timeout.

Every snapshot goes through one long-lived writer child, one JSON line per snapshot on its stdin.
The writer writes a temporary file, renames it over the snapshot and runs
`noctalia msg plugin muty/tern:link all changed` (cut off after 3 s), strictly in order. An old
generation's writer that is still draining writes only its own snapshot and removes its own files
when its queue ends. If the writer or the command reader dies, or could not be started, the bridge
starts a new one (at most 5 per minute) and publishes again. A publish whose content (everything
but `seq` and `at`, after any trimming to the size limit) equals the last one written writes
nothing.

The bridge publishes on window events (focus, panes, tabs, commands, cwd, title, agent states, ended
sessions) and after every command. It does not depend on timers: Tern does not run plugin timers while
the window sits on a hidden workspace. A 2 s timer adds panes created from outside (`tern new tab …`
fires no event) while the window is visible.

## Snapshot v1

```jsonc
{
  "v": 1, "seq": 41, "pid": 797635, "pid_start": 41254907, "window_key": "", "at": 1797210373,
  "focused": 2388001816646,
  "hosts":    [{ "id": 0, "name": "prometheus", "state": "connected", "local": true }],
  "sessions": [{ "id": 1808181231617, "name": "agent-setup", "host": 0, "current": true, "locked": false }],
  "tabs":     [{ "id": 2388001816602, "session": 1808181231617, "position": 2, "title": "…", "name": null }],
  "panes": [{
    "pane": 2388001816646, "tab": 2388001816602, "kind": "terminal", "title": "…",
    "cwd": "/home/…", "program": "omp", "parked": false, "floating": false,
    "busy": true, "at_prompt": true, "alert": true, "exited": null,
    "running": { "line": "cargo test", "since": 1797210000 },
    "last":    { "line": "false", "status": 1, "took_ms": 3004 },
    "agent": { "state": "waiting_input", "since": 1797210000, "model": "Fable 5.2", "command": null,
               "last_message": "Are you at the Mac for the iCloud step?" }
  }],
  "results": [{ "id": "c17", "ok": false, "error": "agent already has a pending prompt" }]
}
```

- `pid_start` is the window process's start time (field 22 of `/proc/<pid>/stat`), the same
  number as in the file name. A reader takes a snapshot for a live window only when the process
  with that pid has that start time.
- Arrays are in Tern's order: sessions, then tab position, then pane order.
- Only `terminal` and `agent` panes (and panes Tern lists as agents) carry the fields after `title`;
  other kinds carry `pane`, `tab`, `kind` and `title`.
- `since` is set when the bridge first sees a state and stays until the state changes; it is `null`
  for an agent state that was already there when the bridge loaded. `running.since` is backdated
  by how long Tern says the command has run.
- `model` has Tern's trailing icon glyph removed. `last_message` is collapsed to single spaces and cut
  at 280 characters. Command lines are cut at 200 characters. Every other string is cut too
  (characters): pane and tab `title` 300, `program` 100, `agent.command` 200, session, host and
  tab `name` and `model` 100. `cwd` is cut only past 4096 characters (PATH_MAX), so a real path
  always arrives whole: readers start agents in it. Shortening a long path for display is the
  reader's job.
- A snapshot file never exceeds 256 KiB. Over it, every `last_message` is dropped, then the
  `lines` of `tail` results, oldest first; such an entry keeps `id` and `ok` and carries
  `"lines_dropped": true` (ask again for the lines). If it still does not fit, only the panes
  that can be rows are kept (an agent, a running command, `alert`, `exited`) and the snapshot
  carries top-level `"truncated": true`; a reader treats it as live (the launcher simply lists
  fewer panes). If even that does not fit, nothing is written, the previous snapshot stays and
  the bridge logs one warning.
- `results` holds the outcomes of the last 32 commands.

## Commands v1

Append one JSON object per line to the `.cmd` file. Every command needs a string `id`; its outcome
appears in `results` as `{id, ok, error?}`, plus the fields listed below.

| Command | Fields | Does |
| --- | --- | --- |
| `sync` | | Publishes now |
| `focus` | `pane` | Shows the pane in the window, switching session and tab as needed |
| `switch` | `session` | Shows the session (id or exact name) |
| `start` | `cwd`, `prompt?`, `session?` | Opens Tern's agent command (`agent_command`, Tern's default `omp` when the setting is not set) in a new tab, in `session` when given. With a `prompt`, Tern submits it once the agent's input is ready. Result: `pane` |
| `interrupt` | `pane` | Sends Ctrl-C to the agent, keeping its block |
| `stop` | `pane` | Ends the agent and closes its block |
| `close` | `pane` | Closes a pane that is not an agent |
| `tail` | `pane`, `lines?` | Reads the pane's last visible lines (1–20, default 8) as text. Result: `lines`, each cut at 200 characters, trailing blank lines dropped. Read once per request and never part of the pane data. Terminal and agent panes only |

An unknown pane, a pane of the wrong kind or a Tern error gives `ok: false` with the message.
