# Tern (`muty/tern`)

Tern in the Noctalia bar: which Tern agents need you, which are working, which finished unseen,
across every Tern session and connected host, and commands to jump to them, start, interrupt and
stop agents, without finding the Tern window first.

It needs the Tern plugin **noctalia-bridge** (`tern/plugins/noctalia-bridge` in these dotfiles).
Without it the plugin still sees Tern through `tern inspect --json`, with titles, folders and
"working" only.

## Install and cut over

From the dotfiles checkout, with Tern and Noctalia running:

1. **Load the bridge into Tern** (once; Tern keeps the link):
   `~/.local/opt/tern/tern plugin link ~/Workbench/Projects/personal/dotfiles/tern/plugins/noctalia-bridge`.
   `tern plugin list` then shows `noctalia-bridge … window  ready`. Every open Tern window loads
   it at once; the panel shows this same command, built from the `command` setting and this
   plugin's location, while the bridge is missing.
2. **Enable the plugin** in `noctalia/config.toml`: add `"muty/tern"` to `enabled` under
   `[plugins]`. The dotfiles' `[[plugins.source]]` of kind `path` (the `noctalia/plugins`
   directory) already provides it.
3. **Put the capsule in the bar**: add `"muty/tern:bar"` to the `end` list of `[bar.main]`, e.g.
   after `"muty/borg-backup:bar"`.
4. **Bind the sheet** in Hyprland, e.g. Super+U to the command
   `noctalia msg panel-toggle muty/tern:sheet`. This toggles the triage sheet; it is not the
   bridge's link command from step 1.

While the bridge is missing, the panel shows the link command for the bridge directory next to
this plugin (`../../../tern/plugins/noctalia-bridge`, the dotfiles layout); when that directory
does not exist it says to link the noctalia-bridge plugin directory instead.
5. Check: the capsule shows the mark (or a chip when an agent waits); the panel opens on a left
   click and lists your sessions.

To undo: remove `muty/tern:bar` from the bar, disable the plugin, and
`~/.local/opt/tern/tern plugin unlink noctalia-bridge`.

## Surfaces

| Entry | What | How to open |
| --- | --- | --- |
| `bar` (widget) | The capsule. Names the agent that has waited longest in a chip (diamond, its glyph, tag, age) that gets louder with the wait: outline under 5 min, tinted 5–14 min, solid from 15 min. Other waiters are `+N`; working agents an arc and a count; unseen items a dot and a count (a red × when one of them failed); a disconnected remote host a slashed ring and its name | Add `muty/tern:bar` to a bar section |
| `panel` (panel) | "Needs you" cards on top, longest first, with the question; then the sessions in Tern's order. It folds only when the list doesn't fit: first idle agents you've seen go into their session's "N quiet" (the list may then scroll a little, up to a quarter of its height), and only if it is longer still do sessions shrink to counts and quiet ones share a line. A session you fold or unfold yourself stays that way | Left click on the capsule |
| `sheet` (panel) | The triage sheet: one waiter at a time with the whole question, then the unseen items | `noctalia msg panel-toggle muty/tern:sheet` (bind it to Super+U) |
| `menu` (panel) | The capsule's right-click menu | Right click on the capsule |
| `t` (launcher) | `/t`: whoever waits, unseen items and sessions; a name jumps; a prompt starts an agent (`/t atlas: bump the zstd level`, `/t @kite …`) | Type `/t` in the launcher |

### Mouse on the capsule

| Where | Left | Middle | Right | Scroll |
| --- | --- | --- | --- | --- |
| The chip | Jump to that pane | Open the panel | Jump · Interrupt · Open panel | Name the next or previous waiter (no action) |
| The rest | Toggle the panel | Show the Tern window | New agent… · Refresh · Open Tern · Settings | — |
| Not running | Start Tern | Start Tern | Start Tern · Start with a new agent… | — |
| No window open | Toggle the panel | Start Tern | Start Tern · Start with a new agent… | — |
| Bridge missing, or update needed | Toggle the panel (it shows the fix) | Toggle the panel | Open panel · Settings | — |

The tooltip lists Waiting, Working, Unseen and Hosts. It never shows a message.

### Keys in the panel

| Keys | Does |
| --- | --- |
| ↑ ↓ or k j | Move (the panel opens on the longest waiter) |
| Tab / Shift+Tab | Next / previous item that needs you: waiting, then unseen |
| Enter | Jump to the selected pane; the panel closes |
| Space | Fold the selected session's idle agents if they show, show them if they are folded |
| l | Last lines of the pane, fetched once, shown under the row (`l` again folds them, Shift+L reads them again) |
| x | Interrupt the agent's turn (asks in the row; `x` again confirms, Enter cancels) |
| Shift+X | Stop the agent / close the shell (asks in the row; Shift+X again confirms) |
| n | New agent in the selected row's session (Enter starts and jumps, Ctrl+Enter starts and stays without raising Tern, Shift+Tab goes back to the list) |
| / | Filter by tag, title, session or host |
| Shift+R | Ask Tern for a fresh snapshot |
| Esc | Close the panel (an open question in a row ends with it) |

Letters also work on the Bulgarian phonetic layout. Once the filter was used, the letter
shortcuts (and digits, `/` and Space) stay off until the panel closes: those keys type into the
filter, and the footer says so. In the new-agent form they type into the prompt. Arrows, Tab,
Enter and Ctrl+Enter keep working. A question in a row cancels itself after 5 s,
or as soon as its row leaves the list or changes state. The confirming press counts only after the
key was released (holding `x` never confirms), and a row whose command is still pending takes no
new question. Right click on the chip → Interrupt opens the panel with that question armed.

### Keys in the sheet

Tab / Shift+Tab (or ↓ ↑, j k) walk the waiters, then the unseen items. Enter jumps and closes; x
interrupts (asks in the sheet, x again confirms, Enter cancels); Esc closes. With nobody waiting and
nothing unseen the sheet shows one calm line; Enter then opens the panel. Without a live Tern it
says why: Enter starts Tern (not running, or no window) or opens the panel (bridge missing, or
plugin and bridge need updating).

## Settings

| Key | Default | Meaning |
| --- | --- | --- |
| `command` | `~/.local/opt/tern/tern` | The Tern executable: runs `inspect --json` while the bridge is not publishing, and starts Tern |
| `hide_when_not_running` | `false` | Remove the capsule while Tern is not running |

## How it works

The service entry `link` is the only part that reads files or runs programs. It publishes state
`link` (shape at the top of `lib/model.luau`); views read it through `lib/` and nothing else.

| Status | Meaning | Rows |
| --- | --- | --- |
| `live` | At least one Tern window publishes a snapshot v1 | Full rows, commands work |
| `update` | A window publishes another snapshot version | None: show "Update the plugin" only |
| `no_bridge` | `tern inspect` sees a window, but no snapshot is live | Title, folder, working |
| `no_window` | The daemon answers, no window is open | Title, folder, working |
| `not_running` | No daemon | None |

- **live**: the bridge pokes the service (`noctalia msg plugin muty/tern:link all changed`) after
  every snapshot. Every 2 s the service also checks, in-process, that each window's process exists
  with the start time the snapshot names (`pid_start`; a reused pid is not a live window) and whether
  a file changed without a poke. No program runs on a timer.
- **not live**: `tern inspect --json` every 3 s.
- Every Tern window process writes its own snapshot, and each window has its own sessions, so the
  service merges all live windows. Each load of the bridge in a window is a generation with its own
  snapshot and command file; the service uses each window's newest one. Each row knows its window;
  commands go to that window's current command file, and `sync` goes to every window. A command
  sent while the bridge reloads is lost and shows as "Tern did not answer".
- A snapshot marked `"truncated": true` (the bridge kept only the panes that can be rows to stay
  within 256 KiB) is live like any other; the launcher then lists fewer panes.
- The bar renders only when what it shows changes, plus once a minute while someone waits (age
  label and loudness step). The working arc is still in the bar and turns only in the open panel and
  the shown sheet.

### Rows and counts

- A row is: every agent; a shell whose command has run for more than 5 s; a shell or exited program
  that Tern flags (`alert`). Every other pane is reachable through the launcher.
- **Needs you**: agents in `waiting_input`. **Working**: agents in `working`. **Unseen**: idle or
  exited agents Tern flags, plus flagged shells and exits. **Longest waiting**: the waiting agent with
  the smallest `since`; an unknown `since` (the state was there before the bridge loaded) counts as
  longest and shows no age.
- A parked pane has no tab and so no session: the panel lists it under **Parked** after the
  sessions, and the launcher and the sheet say "parked" where they show a session. Jumping to it
  deals it back into a tab.
- The plugin never notifies and never opens by itself. Tern posts its own notifications.

## `lib/`

| Module | Exports |
| --- | --- |
| `model.luau` | The state shape; `rows`, `degradedRows`, `counts`, `longestWaiting`, lookups, `launcherItems`, `sessions`, `age`, `tildePath` |
| `barmodel.luau` | `derive(link, now, cursor)` (what the capsule shows), `signature`, `tooltip`, `waiters` |
| `panelmodel.luau` | `build(link, opts)` (band, sessions, filter, the fold level and your folds), `level` (open, quiet or crowded: the first that fits the panel, estimated from the sizes in `theme.luau`), `note`, `sessionFolder` |
| `present.luau` | `parseTitle`, `shortModel`, `loudness`, `failed`, `shape`, `shapeChar`, `parts`, `plural`, `statusInfo` (each status's message and action) |
| `launch.luau` | The `/t` query: `target`, `candidates`, `isPrompt`, `sessionFacts` |
| `commands.luau` | `sync`, `focus`, `switch`, `start`, `interrupt`, `stop`, `close`, `tail` (each with an optional `onDone(outcome)`), `send`, `poll`, `raise`, `canStartTern`, `startTern` |
| `theme.luau`, `assets.luau`, `buttons.luau` | Board 8 colours and sizes; the mark and state shapes (`assets/*.svg`, drawn in `currentColor`, coloured copies made at runtime, one palette's worth kept); a question's Cancel and Interrupt buttons |
| `paths.luau` | The runtime directory, the `command` setting, the bridge's link command |
| `snapshot.luau`, `inspect.luau` | Used by the service only |

## IPC

`noctalia msg plugin muty/tern:link all <event> [payload]`:

| Event | Does |
| --- | --- |
| `changed` | The bridge's poke: re-read the snapshots |
| `sheet` | Toggle the triage sheet (same as `noctalia msg panel-toggle muty/tern:sheet`) |
| `dump` | Write the service's state to `$XDG_RUNTIME_DIR/tern-noctalia/noctalia-state.json` |
| `send '<json>'` | Send a command through `lib/commands.luau`: `{"cmd": …, "tag"?: …, fields…}`; the outcome shows in the dump under `sent`. A scripting and test hook: it sends `interrupt`, `stop` and `close` without any confirmation, like running `tern close` in a shell |
| `start-tern` | Start Tern (only while no window is open) |

## Development harness (`dev/`)

Everything runs inside a throwaway directory directly under `/tmp` (`/tmp/tern-noc-dev`, or
`$TERN_NOC_DEV`): a hidden headless KWin hosting a nested Hyprland, an isolated Tern with fake agents
and the bridge linked from this checkout, and a second Noctalia on a private session bus (and no
system bus) loading this plugin, with the same look settings as the real bar. Test Tern and test
Noctalia share one runtime directory, so the bridge's unchanged poke reaches the test Noctalia and
never your own.

| Command | Does |
| --- | --- |
| `bash dev/up.sh` | Bring the harness up |
| `bash dev/check.sh` | Restart the harness and run the acceptance checks; one `PASS`/`FAIL` line each, non-zero exit on any failure. Leaves the harness up |
| `bash dev/keys.sh` | Every panel and sheet key as a real key event in the nested compositor, plus jumps from the chip, panel and sheet |
| `bash dev/scenario.sh NAME` then `bash dev/shoot.sh NAME` | Put the test instance into a state and capture it into `/tmp/tern-noc-dev/shots/NAME.png` (names in `scenario.sh`) |
| `bash dev/down.sh` | Stop every test process, remove the directory, print the real side's state |
| `lua5.4 dev/bridge-fixture.lua <window.luau>` | The bridge's publish path in memory with a fake `tern` API (size limit, trimming, dedupe, writer restarts); no harness needed. Check 21 runs it |
| `lua5.4 dev/panel-fixture.lua <plugin dir>` | The panel's fold levels in memory on `dev/fixture.py`'s lists; no harness needed. Check 22 runs it |
| `dev/t …` | The `tern` CLI against the test instance only (`dev/t` alone opens a test window) |
| `. dev/env.sh; nmsg …`, `hc …` | `noctalia msg` and `hyprctl` against the test instances only |

Never run `tern` from an agent's shell without `dev/t`: that shell sits in a pane of your real Tern.
