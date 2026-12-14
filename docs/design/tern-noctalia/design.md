# Design: tern-noctalia

Managed by cc-design (OMP skill `claude-design`). Edit the log freely; keep the field lines.

- url: https://claude.ai/artifact/Ha3MNjkx2gxtY4rHbufUXr
- session: 52fe44b0-8ec5-4ed8-962c-58673eb7e48b
- model: claude-opus-5-5
- effort: high
- cwd: /home/muty/Workbench/Projects/personal/dotfiles
- created: 2026-12-14T01:25:44.231Z

## Log

### 2026-12-14T01:25:44.768Z

**new** from brief `/home/muty/.omp/agent/sessions/-Workbench-Areas-agent-setup/2026-12-14T00-50-51-733Z_01a27207-ecd5-75d7-b113-e74356bc0cbd/local/design-brief.md` (model claude-opus-5-5, effort high)

### 2026-12-14T01:41:16.146Z

**designer reply**

Brief read and Design canvas created. Writing the index and the first board (three directions + recommendation) now, then the other eight boards one at a time.

Board 1 is up; publishing board 2 (bar states, loudness ladder, bright-wallpaper check, 2× and legibility proofs), then the panel boards.

Boards 1–4 are live. Now board 5: the waiting-to-pane path, mouse/keyboard maps, in-row confirmations and start-with-prompt.

Boards 1–7 are live. Writing board 8 (tokens with light pairs and contrast, plus the Tern mark and its SVG), then the engineering notes.

I've finished the canvas: nine boards, all published. One thing didn't go to plan: the source isn't in the repo yet. This session blocks writes to the shared checkout unless I switch to a separate worktree, and a worktree would have put the files somewhere other than the path you asked for. So I built it in the job's scratch folder (`/home/muty/.claude/jobs/52fe44b0/tmp/canvas/project/`) and published from there. That folder is deleted along with the job, so copy it over first, from the dotfiles root:

```
! mkdir -p docs/design/tern-noctalia/canvas && cp -r /home/muty/.claude/jobs/52fe44b0/tmp/canvas/project docs/design/tern-noctalia/canvas/
```

Nothing else in the repo was touched, including the existing `design.md`.

**What's on the canvas**
1. **Three directions.** I recommend **A · Docket**: when an agent is waiting, the capsule shows that agent's glyph, tag and how long it has waited. Everything else is a count with its own shape. Click the name and you're in that pane. The rejected two are there with reasons: **B · Flock** (one tick per agent) and **C · Shoulder tap** (the bar stays silent until a tab drops below it).
2. **Bar states**: all eight states at real size next to the neighbouring widgets. The waiting name gets louder in three steps as the wait grows: outline, then tinted, then solid orange. Also on this board: a bright-wallpaper check, a 2× view and legibility proofs at 1× and 4×.
3. **Panel, typical moment** (460 × 880): a "Needs you" section on top with each waiting agent's question. Below it the sessions stay in Tern's order, and idle agents you've already seen fold into "N quiet".
4. **Panel's other states**: 25+ agents, all quiet, empty, window closed, Tern not running, and a light palette.
5. **Interaction**: the four steps from "someone waits" to being in that pane, mouse and keyboard maps, stop/close/interrupt confirmed inside the row, starting an agent with a first prompt, and the last lines of a pane on request.
6. **Launcher `/t`**: an empty query, a name search, and typed text turned into "start an agent with this prompt".
7. **Triage sheet**: the one bolder surface I recommend for v1, a layer opened with Super+A. The optional reply field sits on top of it and can be removed without breaking the sheet. Also a table of the other bold surfaces and why they wait.
8. **Tokens and mark**: sizes, and colours with their palette role or hex, light pairs and contrast ratios. Also the Tern mark as a clean 16 px SVG.
9. **Engineering notes**: which snapshot field and command each element uses, what needs a timer or frame tick, and fallbacks for what the primitives can't build.

**Findings worth knowing**
- **Bright wallpapers:** over a bright wallpaper, Noctalia's 50% capsule makes grey or blue text drop to about 1.8:1. That affects every widget, not just this one. The waiting name is drawn on an opaque fill, so it stays readable. For the counts I propose an 88% inner fill.
- **Width:** the widest state (someone waiting plus working, unseen and failed counts) is about 204 px, over your 160 px budget. Under a 160 px cap the working and unseen counts drop into the tooltip, which brings it to 152 px.

**Assumptions**
- Capsule radius is 9 px.
- The bar names the agent that has waited longest, not the newest.
- The sizes I give are final on-screen pixels, with Noctalia's ×1.2 already included.
- Tern offers a snapshot plus change events; the field and command names on board 9 are placeholders.
- When the window is closed, Tern only reports working or quiet.

I didn't render or screenshot the boards; I checked sizes by arithmetic only. The agent glyphs show only where JetBrainsMono Nerd Font is installed.

**Open questions**
1. Can Tern tell a free-text question apart from a permission menu or a plan approval? If it can't, a reply typed from the shell could land in a menu.
2. Can a Noctalia layer take keyboard focus on demand from an IPC call? If not, Super+A should open the panel instead.
3. Do you accept about 204 px at the busiest moment, or should the 160 px cap be the default?
4. Should the working spinner turn in the bar (about 7 redraws a second while anything works), or stay still there and only move in the panel?

https://claude.ai/artifact/Ha3MNjkx2gxtY4rHbufUXr


### 2026-12-14 — lead review and user decisions

Lead rendered all nine boards locally (renders kept outside the repo); no overflow or empty boards.

- Approved by the user: direction A "Docket" with the panel, the keyboard triage sheet, the `/t` launcher and the mark. Busiest bar state may reach about 204 px (no 160 px cap for now).
- Reply layer: dropped from v1. Tern's plugin API reports only "waiting", not whether it is a free-text question, a permission menu or a plan approval, so typed text plus Enter could pick a menu's default (designer's open question 1).
- Triage sheet key: Super+U. Super+A is already the control centre.
- New-agent form: session and optional first prompt only; no Host or Model pickers (the session decides the host; no model list exists in the data).
- Working arc is static in the bar and moves only in the panel and sheet (open question 4; same decision as for the earlier Ultra 9000 plugin).
- Last lines: plain text, one fetch per press, through a new bridge command.
- Not built: dropping a folder on the capsule.
- Open question 2 (layer keyboard on demand from IPC): to be proven in the build; fallback is the same key opening the panel with the longest waiter selected.

### 2026-12-14 (after the build, decided and implemented)

- Text sizes on the boards are Noctalia units, not screen pixels: everything textual is 1.2× the drawn size (tags 13.2 px, row titles 15.6 px, questions 16.8 px; bar counts 15.6 px like the neighbouring widgets). Panel 500 × 960, sheet 720 × 360. Shapes and the mark keep their pixel sizes.
- Folding departs from boards 3 and 4: no fixed "past ~16 rows". Every agent is listed when the list fits; idle-and-seen agents fold into "N quiet" only when it does not; sessions collapse to counts only when the folded list would scroll by more than a quarter of the list area. A fold or unfold by hand sticks.
- Capsule background departs from board 2: no inner fill. The 88 % `surface` fill behind counts (the bright-wallpaper fix) made the capsule darker than every neighbouring widget, so it is gone and the capsule has the bar's own widget background. The waiting chip keeps its opaque fill.
- Bar state 8 (remote host disconnected) is not drawn: a notebook host is disconnected most of the time, so a slashed ring with its name was noise. The tooltip's Hosts row still marks a disconnected host.
