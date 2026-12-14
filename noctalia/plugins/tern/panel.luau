--!nonstrict
-- [[panel]] panel (boards 3, 4, 5): the "Needs you" band on top (one card per waiting agent,
-- longest first, with its question), then the sessions in Tern's order with a row for every
-- agent or shell that says something. Folding follows what fits (lib/panelmodel.luau levels):
-- everything shown, else idle agents already seen folded into "N quiet", else crowded.
--
-- Keys (board 5, without the reply key): ↑↓ / k j move · Tab / Shift+Tab next / previous
-- item that needs you · ↵ jump and close · Space fold or unfold · l last lines (l again folds
-- them, Shift+L reads them again) · x interrupt (asks in the row, x again confirms) · Shift+X
-- stop the agent / close the shell (asks in the row) · n new agent (Shift+Tab back to the
-- list) · / filter · Shift+R ask Tern for a fresh snapshot. Esc closes the panel: Noctalia 5.7
-- keeps Esc for itself, so an open question also ends with the panel; ↵ cancels it. While the
-- filter or the form's prompt has the keyboard, letters, digits, `/` and space only type.
--
-- A question asked by a key confirms only with a press after the release of that same key
-- (lib/present.luau physicalKey); one asked by the mouse or the chip menu, with the next
-- confirm press. Noctalia 5.7.0 delivers one press per physical press and no repeats for a
-- held key (measured with a 1.5 s hold), so a key held since before the question was armed
-- can't produce a press after it: every press seen after arming is a new one. A question
-- confirms only while its row is shown and unchanged (lib/present.luau identity), and a row
-- whose command is pending takes no new question.
--
-- Motion only while open, on the frame tick: the 4-frame spinner (150 ms), a 200 ms fade of a
-- row's new shape, the 5 s limit of a row question. Ages refresh once a minute while open.
-- Every snapshot is drawn when it arrives: holding them while the pointer is over the list can't
-- be done in Noctalia 5.7, which reports hover only to rows (never to the scroll or a container
-- around it) and sends no hover-out when the pointer moves to empty space or off the panel.

local model = require("./lib/model.luau")
local panelmodel = require("./lib/panelmodel.luau")
local present = require("./lib/present.luau")
local commands = require("./lib/commands.luau")
local theme = require("./lib/theme.luau")
local assets = require("./lib/assets.luau")
local buttons = require("./lib/buttons.luau")

local tr = noctalia.tr
local px = theme.px
local fs = theme.fontSize
local S = theme.size
local P = theme.panel

-- Final pixels (board 3), shared with lib/panelmodel.luau through theme.panel.
local CONTENT_W = P.contentW
local SPIN_MS = 150
local FADE_MS = 200
local ASK_MS = 5000
local TAG_MAX_W = 144

local link = model.link()
local shown = link -- what is drawn: the latest snapshot
local isOpen = false
local openGen = 0 -- grows with every open; a late result of an earlier open changes nothing

local mode = "list" -- "list" | "form"
local selected = nil -- item key: "card:<pane>", "row:<pane>", "session:<id>", "merged:<i>"
-- session id -> "shown" | "folded": the user's choice for its quiet agents; without one they
-- follow the level (shown in "open", folded otherwise).
local folds = {}
local expanded = {} -- session id -> crowded session expanded
local built = nil -- the panel model of the last render
local filter = nil -- nil: no filter field; "" or text: shown
local filterKey = 0
-- The filter field has the keyboard: from `/` (or the first character typed into it) until the
-- panel closes. Noctalia gives no focus events; nothing else in the panel takes focus.
local filterFocused = false
-- ask: { pane, kind = "interrupt" | "stop" | "close", at, sent, state, identity,
--        key (physical key that asked; nil when armed by the mouse or the chip menu), ready }
local ask = nil
local busy = {} -- pane -> true while a confirmed command on it is pending
local lines = nil -- { pane, at, lines?, error?, id? }
local hoverPane = nil
local menuFor = nil -- pane whose inline action menu is open
-- session: the session shown, stored when the form opens (the one asked for, else the selected
--   row's, else the one used last, else the first), when the user picks one, or, for a form
--   opened before any session existed, when the first one is displayed.
-- pending: the identity of the submission in flight; leaving or replacing the form clears it,
--   so a late result changes nothing.
local form = { session = nil, prompt = "", key = 0, error = nil, busy = false, pending = nil, submissions = 0 }
local spinFrame = 0
local spinAcc = 0
local lastShape = {} -- pane -> shape name
local changedAt = {} -- pane -> nowMs of a shape change
local items = {} -- navigation order of the last render: { key, kind, row?, group? }

local render -- forward

local function c()
  return theme.colors()
end

local function glyphLabel(glyph, size, color)
  return ui.label({ text = glyph, fontSize = fs(size), fontFamily = theme.mono(), color = color, baseline = "pictographic" })
end

-- The agent's glyph, else the mark in its place.
local function glyphOrMark(name, size, color)
  if name.glyph ~= nil then
    return glyphLabel(name.glyph, size, color)
  end
  return assets.image("mark", 16, color)
end

local function rowByPane(pane)
  return model.findRow(shown, pane)
end

local function jump(pane)
  commands.focus(pane)
  panel.close()
end

local function close()
  panel.close()
end

-- ── questions inside a row ───────────────────────────────────────────────────────────

local function shownItem(pane)
  for _, it in ipairs(items) do
    if it.row ~= nil and it.row.pane == pane then
      return true
    end
  end
  return false
end

-- The question's row is still displayed, and unchanged both in what is drawn and in the latest
-- snapshot.
local function askValid()
  if ask == nil then
    return false
  end
  local drawn = rowByPane(ask.pane)
  local latest = model.findRow(link, ask.pane)
  return drawn ~= nil and latest ~= nil and shownItem(ask.pane)
    and present.identity(drawn) == ask.identity and present.identity(latest) == ask.identity
end

-- chord: the key press that asked, nil for the mouse or the chip menu.
local function startAsk(row, kind, chord)
  if row == nil or row.degraded or busy[row.pane] then
    return
  end
  if kind == "stop" and row.class ~= "agent" then
    kind = "close"
  end
  if kind == "interrupt" and row.class ~= "agent" then
    return
  end
  local key = chord and present.physicalKey(chord) or nil
  ask = {
    pane = row.pane, kind = kind, at = noctalia.nowMs(), sent = false, state = row.state,
    identity = present.identity(row), key = key, ready = key == nil,
  }
  render()
end

local function confirmAsk()
  if ask == nil or ask.sent then
    return
  end
  if not askValid() then
    ask = nil
    render()
    return
  end
  ask.sent = true
  ask.at = noctalia.nowMs()
  local pane = ask.pane
  busy[pane] = true
  local done = function(outcome)
    busy[pane] = nil
    if ask ~= nil and ask.pane == pane and not outcome.ok then
      ask.error = outcome.error
      render()
    end
  end
  if ask.kind == "interrupt" then
    commands.interrupt(pane, done)
  elseif ask.kind == "stop" then
    commands.stop(pane, done)
  else
    commands.close(pane, done)
  end
  render()
end

local function cancelAsk()
  ask = nil
  render()
end

-- ── last lines ───────────────────────────────────────────────────────────────────────

local function fetchLines(pane)
  local entry = { pane = pane, at = os.time(), loading = true }
  lines = entry
  commands.tail(pane, 8, function(outcome)
    if lines ~= entry then
      return
    end
    entry.loading = false
    if outcome.ok and outcome.linesDropped then
      entry.dropped = true
    elseif outcome.ok then
      entry.lines = outcome.lines or {}
    else
      entry.error = outcome.error
    end
    render()
  end)
  render()
end

-- l: open the pane's last lines, or fold them when they are open.
local function toggleLines(pane)
  if pane == nil then
    return
  end
  if lines ~= nil and lines.pane == pane then
    lines = nil
    render()
    return
  end
  fetchLines(pane)
end

-- ── new-agent form ───────────────────────────────────────────────────────────────────

local function sessionsForForm()
  local out = {}
  for _, s in ipairs(model.sessions(shown)) do
    local folder = panelmodel.sessionFolder(shown, s.id, nil)
    table.insert(out, { id = s.id, name = s.name or "", folder = folder })
  end
  return out
end

local function findSession(list, id)
  for i, s in ipairs(list) do
    if s.id == id then
      return s, i
    end
  end
  return nil
end

local function leaveForm()
  mode = "list"
  form.pending = nil
  form.busy = false
end

local function openForm(session, prompt)
  mode = "form"
  local list = sessionsForForm()
  if session == nil then
    local selRow = selected and rowByPane(tonumber(string.match(selected, "%d+$") or ""))
    local default = (selRow and findSession(list, selRow.session))
      or findSession(list, noctalia.state.get("lastStartSession"))
      or list[1]
    session = default and default.id or nil
  end
  form.session = session
  form.prompt = prompt or ""
  form.key += 1
  form.error = nil
  form.busy = false
  form.pending = nil
  render()
end

-- The form's session and whether it is gone (then the user must choose again). A form opened
-- while no session existed pins the first session it displays, once there is one.
local function formTarget(list)
  if form.session == nil then
    if list[1] == nil then
      return nil, false
    end
    form.session = list[1].id
  end
  local s = findSession(list, form.session)
  return s, s == nil
end

-- The folder the agent starts in, or nil and why Start can't run.
local function formFolder(list)
  local chosen, gone = formTarget(list)
  if gone then
    return nil, nil, tr("panel.form_session_gone")
  elseif chosen == nil then
    return nil, nil, tr("panel.form_no_session")
  end
  local selRow = selected and rowByPane(tonumber(string.match(selected, "%d+$") or ""))
  local cwd = panelmodel.sessionFolder(shown, chosen.id, selRow) or chosen.folder
  if cwd == nil then
    return chosen, nil, tr("panel.form_no_folder", { session = chosen.name })
  end
  return chosen, cwd, nil
end

local function submitForm(stay)
  if form.busy or not model.isLive(shown) then
    return
  end
  local chosen, cwd = formFolder(sessionsForForm())
  if cwd == nil then
    render()
    return
  end
  form.busy = true
  local prompt = form.prompt
  if not string.match(prompt or "", "%S") then
    prompt = nil
  end
  local gen = openGen
  form.submissions += 1
  local id = form.submissions
  form.pending = id
  commands.start(cwd, prompt, chosen.id, function(outcome)
    -- Only for the form that submitted it, still open in the same panel opening.
    if gen ~= openGen or not isOpen or mode ~= "form" or form.pending ~= id then
      return
    end
    form.pending = nil
    form.busy = false
    if not outcome.ok then
      form.error = outcome.error
      render()
      return
    end
    if stay then
      leaveForm()
      if outcome.pane ~= nil then
        selected = "row:" .. outcome.pane
      end
      form.prompt = ""
      render()
    else
      if outcome.pane ~= nil then
        commands.focus(outcome.pane)
      end
      close()
    end
  end)
  render()
end

-- ── context menus (native menus open only from a button's right click) ─────────────────

local function rowMenuItems(row)
  local items = { { id = "jump", label = tr("panel.menu_jump") }, { id = "lines", label = tr("panel.menu_lines") } }
  if row.class == "agent" then
    table.insert(items, { id = "interrupt", label = tr("panel.menu_interrupt") })
    table.insert(items, { id = "stop", label = tr("panel.menu_stop") })
    table.insert(items, { kind = "separator" })
    table.insert(items, { id = "copy_title", label = tr("panel.menu_copy_title") })
  else
    table.insert(items, { id = "close", label = tr("panel.menu_close") })
    table.insert(items, { kind = "separator" })
    table.insert(items, { id = "copy_command", label = tr("panel.menu_copy_command") })
  end
  return items
end

function onRowMenu(id, context)
  local pane = tonumber(context)
  local row = rowByPane(pane)
  menuFor = nil
  if row == nil then
    render()
    return
  end
  if id == "jump" then
    jump(pane)
  elseif id == "lines" then
    toggleLines(pane)
  elseif id == "interrupt" then
    startAsk(row, "interrupt")
  elseif id == "stop" or id == "close" then
    startAsk(row, "stop")
  elseif id == "copy_title" then
    noctalia.copyToClipboard(present.parseTitle(row.title, row.sessionName).title, "text/plain")
  elseif id == "copy_command" then
    noctalia.copyToClipboard(row.line or row.title or "", "text/plain")
  end
end

function onSessionMenu(id, context)
  local session = tonumber(context) or context
  if id == "switch" then
    commands.switch(session)
    close()
  elseif id == "new" then
    openForm(session)
  end
end

local function openRowMenu(row)
  panel.openContextMenu({ items = rowMenuItems(row), onActivate = "onRowMenu", context = row.pane })
end

local function openSessionMenu(g)
  panel.openContextMenu({
    items = {
      { kind = "header", label = g.name },
      { id = "switch", label = tr("panel.menu_switch") },
      { id = "new", label = tr("panel.menu_new_here") },
    },
    onActivate = "onSessionMenu",
    context = g.id,
  })
end

-- ── pieces ───────────────────────────────────────────────────────────────────────────

local function button(props)
  props.height = props.height or px(S.control)
  props.fontSize = props.fontSize or fs(12)
  return ui.button(props)
end

local function ageChip(row, col)
  local step = present.loudness(row.since, os.time())
  local age = model.age(row.since, os.time())
  if age == "" then
    return nil
  end
  local fill, border, ink = col.waitingCard, col.waitingFg, col.waitingFg
  if step == "tint" then
    fill = col.waitingTint
  elseif step == "solid" then
    fill, border, ink = col.primary, col.primary, col.onPrimary
  end
  return ui.row({ paddingH = px(5), height = px(19), radius = px(4), align = "center", fill = fill, border = border, borderWidth = px(1) }, {
    ui.label({ text = age, fontSize = fs(11), fontWeight = "bold", color = ink }),
  })
end

local function shapeImage(row, col)
  local shape, token = present.shape(row)
  if shape == "arc" then
    shape = "spin" .. spinFrame
  end
  local props = {}
  local at = changedAt[row.pane]
  if at ~= nil then
    local t = (noctalia.nowMs() - at) / FADE_MS
    if t < 1 then
      props.opacity = math.max(0.15, t)
    end
  end
  return assets.image(shape, 11, col[token], props)
end

-- The row turned into its own question (board 5).
local function askRow(row, col)
  local name = present.parseTitle(row.title, row.sessionName)
  local kind = ask.kind
  local text
  if ask.error ~= nil then
    text = ask.error
  elseif ask.sent then
    text = tr("panel.pending")
  elseif kind == "interrupt" then
    text = tr("panel.q_interrupt", { tag = name.tag })
  elseif kind == "stop" then
    local age = model.age(row.since, os.time())
    text = age ~= "" and tr("panel.q_stop", { tag = name.tag, age = age }) or tr("panel.q_stop_noage", { tag = name.tag })
  else
    text = row.line and tr("panel.q_close", { command = row.line }) or tr("panel.q_close_idle")
  end
  local danger = kind ~= "interrupt"
  local shape = kind == "interrupt" and "pause" or (kind == "stop" and "square" or "cross")
  local accent = danger and col.failed or col.waitingFg
  local children = {
    assets.image(shape, 11, accent),
    ui.label({ text = text, fontSize = fs(13), color = col.strong, maxLines = 1, maxWidth = px(CONTENT_W - 220), flexGrow = 1 }),
  }
  if not ask.sent then
    table.insert(children, buttons.cancel(tr("panel.cancel"), px(S.control), cancelAsk))
    local text = kind == "interrupt" and tr("panel.interrupt") or (kind == "stop" and tr("panel.stop") or tr("panel.close"))
    if danger then
      table.insert(children, button({ text = text, variant = "destructive", onClick = confirmAsk }))
    else
      table.insert(children, buttons.accent(text, px(S.control), confirmAsk))
    end
  end
  return ui.row({
    key = "ask-" .. row.pane,
    height = px(40),
    paddingH = px(10),
    gap = px(8),
    align = "center",
    radius = px(S.rowRadius),
    fill = danger and col.failedBg or col.waitingCard,
    border = accent,
    borderWidth = px(1),
  }, children)
end

local function linesBlock(col)
  local children = {}
  if lines.loading then
    table.insert(children, ui.label({ text = "…", fontSize = fs(12), color = col.quiet }))
  elseif lines.error ~= nil then
    table.insert(children, ui.label({ text = tr("panel.lines_failed", { error = lines.error }), fontSize = fs(12), color = col.failed }))
  elseif lines.dropped then
    table.insert(children, ui.label({ text = tr("panel.lines_dropped"), fontSize = fs(12), color = col.quiet }))
  elseif #lines.lines == 0 then
    table.insert(children, ui.label({ text = tr("panel.lines_empty"), fontSize = fs(12), color = col.quiet }))
  else
    for i, line in ipairs(lines.lines) do
      table.insert(children, ui.label({
        key = "l" .. i, text = line, fontSize = fs(12), fontFamily = theme.mono(), color = col.strong, maxLines = 1,
        maxWidth = px(CONTENT_W - 24),
      }))
    end
  end
  table.insert(children, ui.label({
    text = table.concat({ tr("panel.lines_from", { time = os.date("%H:%M:%S", lines.at) }), tr("panel.lines_again"), tr("panel.lines_fold") }, " · "),
    maxWidth = px(CONTENT_W - 24),
    fontSize = fs(11), color = col.quiet,
  }))
  return ui.column({ key = "lines-" .. lines.pane, padding = px(10), gap = px(2), radius = px(S.rowRadius), fill = col.rowActive }, children)
end

local function iconButton(glyph, tip, onClick, row)
  return ui.button({
    glyph = glyph,
    glyphSize = px(13),
    variant = "ghost",
    width = px(24),
    height = px(24),
    tooltip = tip,
    onClick = onClick,
    onRightClick = row and function()
      openRowMenu(row)
    end or nil,
  })
end

local function agentRow(row, col, isSel)
  if ask ~= nil and ask.pane == row.pane then
    return askRow(row, col)
  end
  local name = present.parseTitle(row.title, row.sessionName)
  local hovered = hoverPane == row.pane
  local trailing = {}
  local shell = row.class ~= "agent" and not row.degraded
  if hovered and not row.degraded then
    if shell then
      table.insert(trailing, iconButton("align-left", tr("panel.menu_lines"), function() toggleLines(row.pane) end, row))
      table.insert(trailing, iconButton("x", tr("panel.close"), function() startAsk(row, "stop") end, row))
    else
      table.insert(trailing, iconButton("player-pause", tr("panel.interrupt"), function() startAsk(row, "interrupt") end, row))
      table.insert(trailing, iconButton("player-stop", tr("panel.stop"), function() startAsk(row, "stop") end, row))
    end
    table.insert(trailing, iconButton("dots", tr("panel.menu_lines"), function()
      menuFor = menuFor ~= row.pane and row.pane or nil
      render()
    end, row))
  else
    local meta, metaColor = nil, col.quiet
    if row.degraded then
      meta = row.working and tr("panel.working_word") or tr("panel.quiet_word")
    elseif shell then
      if present.failed(row) and type(row.status) == "number" then
        meta, metaColor = tr("panel.exit", { code = row.status }), col.failed
      else
        meta = tr("panel.shell")
      end
    else
      meta = present.shortModel(row.model)
    end
    if meta ~= nil then
      table.insert(trailing, ui.label({ text = meta, fontSize = fs(11), color = metaColor }))
    end
    if not row.degraded then
      local age = model.age(row.since, os.time())
      if age ~= "" then
        local ageColor = col.quiet
        if present.failed(row) then
          ageColor = col.failed
        elseif row.unseen then
          ageColor = col.unseen
        end
        table.insert(trailing, ui.label({ text = age, fontSize = fs(12), color = ageColor, width = px(36), textAlign = "end" }))
      end
    end
  end

  local fixed = 11 + 8 + 8 + 16
  local middle = {}
  if shell then
    local text = row.line or row.title or ""
    table.insert(middle, ui.label({
      text = text, fontSize = fs(13), fontFamily = theme.mono(), color = col.strong, maxLines = 1,
      maxWidth = px(CONTENT_W - fixed - 130),
    }))
  else
    table.insert(middle, glyphOrMark(name, S.glyphRow, col.text))
    local tagW = math.min(TAG_MAX_W, theme.textWidth(name.tag, S.tag)) + 4
    table.insert(middle, ui.label({ text = name.tag, fontSize = fs(S.tag), fontWeight = "bold", color = col.text, maxLines = 1, maxWidth = px(TAG_MAX_W) }))
    table.insert(middle, ui.label({
      text = name.title, fontSize = fs(13), color = col.strong, maxLines = 1,
      maxWidth = px(math.max(60, CONTENT_W - fixed - 17 - tagW - 24 - 120)),
    }))
  end
  local children = { shapeImage(row, col) }
  for _, m in ipairs(middle) do
    table.insert(children, m)
  end
  table.insert(children, ui.spacer({ flexGrow = 1 }))
  for _, t in ipairs(trailing) do
    table.insert(children, t)
  end
  return ui.row({
    key = "row-" .. row.pane,
    height = px(S.rowH),
    paddingH = px(8),
    gap = px(8),
    align = "center",
    radius = px(S.rowRadius),
    fill = (isSel or hovered) and col.rowActive or nil,
    border = isSel and col.working or nil,
    borderWidth = isSel and px(1.5) or nil,
    onClick = function()
      if row.degraded then
        if shown.status == "no_window" then
          commands.startTern()
          close()
        end
      else
        jump(row.pane)
      end
    end,
    onHover = function(state)
      local now = hoverPane
      if state == "true" then
        now = row.pane
      elseif hoverPane == row.pane then
        now = nil
      end
      if now ~= hoverPane then
        hoverPane = now
        render()
      end
    end,
  }, children)
end

-- The inline action list under a row (the left-click twin of the native row menu).
local function inlineMenu(row, col)
  local entries = {}
  for _, item in ipairs(rowMenuItems(row)) do
    if item.id ~= nil then
      table.insert(entries, ui.button({
        text = item.label, variant = "ghost", height = px(24), fontSize = fs(12),
        onClick = function()
          onRowMenu(item.id, row.pane)
        end,
      }))
    end
  end
  return ui.row({ key = "menu-" .. row.pane, gap = px(4), paddingH = px(8) }, entries)
end

local function card(row, col, isSel, compact)
  if ask ~= nil and ask.pane == row.pane then
    return askRow(row, col)
  end
  local name = present.parseTitle(row.title, row.sessionName)
  local head = {
    glyphOrMark(name, S.glyphCard, col.waitingFg),
    ui.label({ text = name.tag, fontSize = fs(S.tag), fontWeight = "bold", color = col.waitingFg, maxLines = 1, maxWidth = px(TAG_MAX_W) }),
    ui.label({
      text = name.title, fontSize = fs(13), fontWeight = "semibold", color = col.strong, maxLines = 1,
      maxWidth = px(math.max(60, CONTENT_W - 24 - 19 - math.min(TAG_MAX_W, theme.textWidth(name.tag, S.tag)) - 84)), flexGrow = 1,
    }),
  }
  local chip = ageChip(row, col)
  if chip ~= nil then
    table.insert(head, chip)
  end
  local children = { ui.row({ height = px(P.cardHeadH), gap = px(6), align = "center" }, head) }
  if row.lastMessage ~= nil then
    table.insert(children, ui.label({
      text = present.oneLine(row.lastMessage), fontSize = fs(S.question), color = col.strong, maxLines = compact and 1 or S.questionLines,
      maxWidth = px(panelmodel.QUESTION_W),
    }))
  end
  if not compact then
    local meta = present.parts(row.model, row.sessionName, row.hostName)
    table.insert(children, ui.row({ gap = px(6), align = "center" }, {
      ui.label({ text = table.concat(meta, " · "), fontSize = fs(11), color = col.quiet, maxLines = 1, flexGrow = 1 }),
      button({ text = tr("panel.interrupt"), variant = "outline", onClick = function() startAsk(row, "interrupt") end }),
      button({ text = isSel and tr("panel.jump_key") or tr("panel.jump"), variant = isSel and "primary" or "outline", onClick = function() jump(row.pane) end }),
    }))
  end
  return ui.column({
    key = "card-" .. row.pane,
    gap = px(P.cardGap),
    paddingV = px(S.cardPadV),
    paddingH = px(S.cardPadH),
    radius = px(S.cardRadius),
    fill = col.waitingCard,
    border = isSel and col.working or col.waitingFg,
    borderWidth = isSel and px(2) or px(1),
    onClick = function()
      jump(row.pane)
    end,
  }, children)
end

local function toggleGroup(g, crowded)
  panelmodel.toggle(g, crowded, folds, expanded)
end

local function sessionHeader(g, col, isSel, crowded)
  local left = { ui.label({ text = g.host and (g.name .. " · " .. g.host) or g.name, fontSize = fs(12), fontWeight = "semibold", color = col.text }) }
  if g.waiting then
    table.insert(left, assets.image("diamond", 9, col.waitingFg))
  end
  local right = {}
  if crowded and g.collapsed then
    if g.counts.working > 0 then
      table.insert(right, assets.image("arc", 11, col.working))
      table.insert(right, ui.label({ text = tostring(g.counts.working), fontSize = fs(12), fontWeight = "semibold", color = col.working }))
    end
    local seen = g.counts.unseen - g.counts.failed
    if seen > 0 then
      table.insert(right, assets.image("dot", 9, col.unseen))
      table.insert(right, ui.label({ text = tostring(seen), fontSize = fs(12), fontWeight = "semibold", color = col.unseen }))
    end
    if g.counts.failed > 0 then
      table.insert(right, assets.image("cross", 9, col.failed))
      table.insert(right, ui.label({ text = tostring(g.counts.failed), fontSize = fs(12), fontWeight = "semibold", color = col.failed }))
    end
  end
  -- "N quiet ›" while they are folded, "N quiet ⌄" while shown by the user's choice; nothing
  -- while shown because everything fits.
  local folded = #g.quiet > 0 and not g.showQuiet
  local chosen = #g.quiet > 0 and g.showQuiet and g.choice == "shown"
  if folded or chosen or (crowded and g.collapsed) then
    local open = g.showQuiet or (crowded and not g.collapsed)
    local text = #g.quiet > 0 and tr("panel.quiet", { n = #g.quiet }) or ""
    table.insert(right, ui.button({
      text = text .. (open and " ⌄" or " ›"),
      variant = "ghost",
      height = px(22),
      fontSize = fs(11),
      onClick = function()
        toggleGroup(g, crowded)
        render()
      end,
      onRightClick = not g.parked and function()
        openSessionMenu(g)
      end or nil,
    }))
  end
  local children = left
  table.insert(children, ui.spacer({ flexGrow = 1 }))
  for _, r in ipairs(right) do
    table.insert(children, r)
  end
  return ui.row({
    key = "session-" .. tostring(g.id),
    height = px(S.sessionH),
    paddingH = px(8),
    gap = px(6),
    align = "center",
    radius = px(S.rowRadius),
    fill = isSel and col.rowActive or nil,
    border = isSel and col.working or nil,
    borderWidth = isSel and px(1.5) or nil,
    onClick = function()
      toggleGroup(g, crowded)
      render()
    end,
  }, children)
end

local function mergedLine(e, index, col, isSel)
  local names = {}
  for _, g in ipairs(e.groups) do
    table.insert(names, g.name)
  end
  return ui.row({
    key = "merged-" .. index,
    height = px(S.sessionH),
    paddingH = px(8),
    gap = px(6),
    align = "center",
    radius = px(S.rowRadius),
    fill = isSel and col.rowActive or nil,
    border = isSel and col.working or nil,
    borderWidth = isSel and px(1.5) or nil,
    onClick = function()
      for _, g in ipairs(e.groups) do
        folds[g.id] = "shown"
      end
      render()
    end,
  }, {
    ui.label({ text = table.concat(names, " · "), fontSize = fs(12), fontWeight = "semibold", color = col.text, maxLines = 1, maxWidth = px(CONTENT_W - 120) }),
    ui.spacer({ flexGrow = 1 }),
    ui.label({ text = tr("panel.quiet", { n = e.quiet }) .. " ›", fontSize = fs(11), color = col.quiet }),
  })
end

-- ── header and footer ────────────────────────────────────────────────────────────────

local function hostNames()
  local names, seen = {}, {}
  for _, w in ipairs(shown.windows or {}) do
    for _, h in ipairs(type(w.hosts) == "table" and w.hosts or {}) do
      if type(h) == "table" and type(h.name) == "string" and not seen[h.name] then
        seen[h.name] = true
        table.insert(names, h.name)
      end
    end
  end
  return table.concat(names, " · ")
end

local function header(col, pm)
  local live = model.isLive(shown)
  local sub = ""
  if live and pm ~= nil then
    sub = pm.crowded
        and (present.plural("panel.agents_count", pm.agents, { n = pm.agents }) .. " · " .. present.plural("panel.sessions_count", pm.sessions, { n = pm.sessions }))
      or hostNames()
  end
  local markName = live and "mark" or (shown.status == "no_window" or shown.status == "no_bridge") and "mark-window" or "mark-outline"
  local children = {
    assets.image(markName, 16, col.strong),
    ui.label({ text = tr("app.name"), fontSize = fs(15), fontWeight = "semibold", color = col.strong }),
    ui.label({ text = sub, fontSize = fs(11), color = col.quiet, maxLines = 1 }),
    ui.spacer({ flexGrow = 1 }),
  }
  if live then
    table.insert(children, button({
      text = tr("panel.new_agent"), glyph = "plus", variant = "primary",
      onClick = function()
        openForm(nil)
      end,
    }))
    table.insert(children, ui.button({
      glyph = "refresh", variant = "outline", width = px(S.control), height = px(S.control), tooltip = tr("panel.refresh"),
      onClick = function()
        commands.sync()
      end,
    }))
  elseif shown.status == "no_window" then
    table.insert(children, button({
      text = tr("panel.open_tern"), variant = "primary",
      onClick = function()
        commands.startTern()
        close()
      end,
    }))
  end
  return ui.row({ key = "header", height = px(P.headerH), gap = px(8), align = "center" }, children)
end

-- The keys that do something in this status (the list is drawn only live and degraded).
local FOOTER = {
  live = { "move", "jump", "new", "filter", "interrupt", "lines" },
  no_window = { "move", "open", "fold", "filter" },
  no_bridge = { "move", "fold", "filter" },
}

local function footer(col)
  local hints = {}
  -- Once the filter was used, letters type into it until the panel closes.
  local keys = FOOTER[shown.status] or {}
  if filterFocused and shown.status == "live" then
    keys = { "move", "jump", "filter_on" }
  elseif filterFocused then
    keys = { "move", "filter_on" }
  end
  for _, key in ipairs(keys) do
    table.insert(hints, ui.label({ text = tr("panel.footer_" .. key), fontSize = fs(11), color = col.quiet }))
  end
  return ui.row({ key = "footer", height = px(P.footerH), gap = px(10), align = "center" }, hints)
end

local function centered(col, children)
  return ui.column({ key = "center", flexGrow = 1, align = "center", justify = "center", gap = px(12) }, children)
end

-- note: lib/panelmodel.luau note(status), which also estimates its height.
local function noteCard(col, note)
  local children = {
    ui.row({ gap = px(8), align = "center" }, {
      ui.glyph({ name = note.glyph, size = px(14), color = col.text }),
      ui.label({ text = note.title, fontSize = fs(S.noteTitle), fontWeight = "semibold", color = col.strong, maxWidth = px(CONTENT_W - P.noteTitleInset) }),
    }),
  }
  if note.body ~= nil then
    table.insert(children, ui.label({ text = note.body, fontSize = fs(S.noteBody), color = col.text, maxWidth = px(CONTENT_W - 2 * P.notePad) }))
  end
  if note.mono ~= nil then
    table.insert(children, ui.label({ text = note.mono, fontSize = fs(S.noteMono), fontFamily = theme.mono(), color = col.strong, maxWidth = px(CONTENT_W - 2 * P.notePad) }))
  end
  return ui.column({ key = "note", padding = px(P.notePad), gap = px(P.noteGap), radius = px(S.cardRadius), fill = col.rowActive }, children)
end

-- ── the list ─────────────────────────────────────────────────────────────────────────

local function navItems(pm)
  local out = {}
  for _, r in ipairs(pm.band) do
    table.insert(out, { key = "card:" .. r.pane, kind = "card", row = r })
  end
  for i, e in ipairs(pm.entries) do
    if e.kind == "merged" then
      table.insert(out, { key = "merged:" .. i, kind = "merged", entry = e })
    else
      local g = e.group
      table.insert(out, { key = "session:" .. tostring(g.id), kind = "session", group = g })
      for _, r in ipairs(g.shown or {}) do
        table.insert(out, { key = "row:" .. r.pane, kind = "row", row = r })
      end
      if g.showQuiet then
        for _, r in ipairs(g.quiet) do
          table.insert(out, { key = "row:" .. r.pane, kind = "row", row = r })
        end
      end
    end
  end
  return out
end

local function selectedItem()
  for _, it in ipairs(items) do
    if it.key == selected then
      return it
    end
  end
  return nil
end

-- A selection that left the list moves to the first item; with nothing listed (a filter
-- that matches nothing) it is kept for when the list comes back.
local function ensureSelection()
  if selectedItem() == nil and items[1] ~= nil then
    selected = items[1].key
  end
end

local function listView(col, pm)
  local children = {}
  if filter ~= nil or pm.crowded then
    table.insert(children, ui.input({
      key = "filter-" .. filterKey,
      value = filter or "",
      placeholder = tr("panel.filter"),
      controlSize = "sm",
      focus = filter ~= nil and filter == "" and filterKey > 0,
      onChange = function(v)
        filter = v
        filterFocused = true
        render()
      end,
    }))
  end
  local note = panelmodel.note(shown.status)
  if note ~= nil then
    table.insert(children, noteCard(col, note))
  end

  if pm.allQuiet then
    table.insert(children, ui.label({ text = present.plural("panel.all_quiet", pm.agents, { n = pm.agents }), fontSize = fs(S.allQuiet), color = col.text }))
  end
  if #pm.band > 0 then
    table.insert(children, ui.row({ key = "band", height = px(P.bandH), gap = px(6), align = "center" }, {
      assets.image("diamond", 9, col.waitingFg),
      ui.label({ text = tr("panel.needs_you", { n = #pm.band }), fontSize = fs(11), fontWeight = "bold", color = col.waitingFg }),
    }))
    for _, r in ipairs(pm.band) do
      table.insert(children, card(r, col, selected == "card:" .. r.pane, pm.crowded))
      if lines ~= nil and lines.pane == r.pane then
        table.insert(children, linesBlock(col))
      end
    end
  end
  for i, e in ipairs(pm.entries) do
    if e.kind == "merged" then
      table.insert(children, mergedLine(e, i, col, selected == "merged:" .. i))
    else
      local g = e.group
      table.insert(children, sessionHeader(g, col, selected == "session:" .. tostring(g.id), pm.crowded))
      local rows = {}
      for _, r in ipairs(g.shown or {}) do
        table.insert(rows, r)
      end
      if g.showQuiet then
        for _, r in ipairs(g.quiet) do
          table.insert(rows, r)
        end
      end
      for _, r in ipairs(rows) do
        table.insert(children, agentRow(r, col, selected == "row:" .. r.pane))
        if menuFor == r.pane then
          table.insert(children, inlineMenu(r, col))
        end
        if lines ~= nil and lines.pane == r.pane then
          table.insert(children, linesBlock(col))
        end
      end
    end
  end
  if filter ~= nil and filter ~= "" and #pm.band == 0 and #pm.entries == 0 then
    table.insert(children, ui.label({ text = tr("panel.no_match", { query = filter }), fontSize = fs(12), color = col.quiet }))
  end
  return ui.scroll({
    key = "list",
    flexGrow = 1,
    gap = px(P.listGap),
    revealKey = selected and (string.gsub(selected, ":", "-")) or nil,
  }, children)
end

local function formView(col)
  local list = sessionsForForm()
  local target, gone = formTarget(list)
  local _, cwd, reason = formFolder(list)
  -- A chosen session that is gone shows "choose" first, so picking any session is a change.
  local options, index = {}, 1
  local offset = gone and 1 or 0
  if gone then
    table.insert(options, tr("panel.form_choose"))
  end
  for i, s in ipairs(list) do
    table.insert(options, s.folder and (s.name .. "   " .. model.displayPath(s.folder)) or s.name)
    if not gone and target ~= nil and s.id == target.id then
      index = i + offset
    end
  end
  local children = {
    ui.row({ gap = px(8), align = "center" }, {
      ui.label({ text = tr("panel.form_title"), fontSize = fs(15), fontWeight = "semibold", color = col.strong }),
      ui.spacer({ flexGrow = 1 }),
      ui.label({ text = tr("panel.form_back"), fontSize = fs(11), color = col.quiet }),
    }),
    ui.label({ text = tr("panel.form_session"), fontSize = fs(12), fontWeight = "semibold", color = col.text }),
    ui.select({
      key = "form-session-" .. (gone and "gone" or "ok"),
      options = options,
      selectedIndex = index - 1,
      onChange = function(i)
        local s = list[(tonumber(i) or 0) + 1 - offset]
        if s ~= nil then
          form.session = s.id
          form.error = nil
          render()
        end
      end,
    }),
    ui.label({ text = tr("panel.form_session_note"), fontSize = fs(11), color = col.quiet, maxWidth = px(CONTENT_W) }),
    ui.label({ text = tr("panel.form_prompt"), fontSize = fs(12), fontWeight = "semibold", color = col.text }),
    ui.input({
      key = "form-prompt-" .. form.key,
      value = form.prompt,
      placeholder = tr("panel.form_prompt_placeholder"),
      focus = true,
      onChange = function(v)
        form.prompt = v
        publishView() -- no redraw: the input keeps its own text
      end,
      onSubmit = function(v)
        form.prompt = v
        submitForm(false)
      end,
    }),
  }
  if form.error ~= nil then
    table.insert(children, ui.label({ text = form.error, fontSize = fs(12), color = col.failed, maxWidth = px(CONTENT_W - 24) }))
  end
  if reason ~= nil then
    table.insert(children, ui.label({ text = reason, fontSize = fs(12), color = col.failed, maxWidth = px(CONTENT_W - 24) }))
  end
  table.insert(children, ui.label({ text = form.busy and tr("panel.form_waiting") or tr("panel.form_hint"), fontSize = fs(11), color = col.quiet }))
  table.insert(children, ui.row({ gap = px(8), align = "center" }, {
    ui.spacer({ flexGrow = 1 }),
    button({ text = tr("panel.cancel"), variant = "outline", onClick = function()
      leaveForm()
      render()
    end }),
    button({ text = tr("panel.form_start"), variant = "primary", enabled = not form.busy and model.isLive(shown) and cwd ~= nil, onClick = function()
      submitForm(false)
    end }),
  }))
  return ui.column({ key = "form", gap = px(8), padding = px(12), radius = px(S.cardRadius), border = col.line, borderWidth = px(1) }, children)
end

-- What the panel shows, as state "panel.view" (the dev dump and the key tests read it).
function publishView()
  -- Per listed session with quiet agents: shown or folded now; and the user's own choices.
  local quietShown, quietFolded = {}, {}
  for _, e in ipairs(built and built.entries or {}) do
    for _, g in ipairs(e.kind == "merged" and e.groups or { e.group }) do
      if #g.quiet > 0 then
        table.insert(g.showQuiet and e.kind == "session" and quietShown or quietFolded, g.id)
      end
    end
  end
  local chosenShown, chosenFolded = {}, {}
  for id, choice in pairs(folds) do
    table.insert(choice == "shown" and chosenShown or chosenFolded, id)
  end
  local target, gone = nil, false
  if mode == "form" then
    target, gone = formTarget(sessionsForForm())
  end
  noctalia.state.set("panel.view", {
    open = isOpen,
    mode = mode,
    prompt = mode == "form" and form.prompt or nil,
    session = target and target.id or nil,
    sessionGone = gone or nil,
    selected = selected,
    ask = ask and { pane = ask.pane, kind = ask.kind, sent = ask.sent, ready = ask.ready, key = ask.key } or nil,
    lines = lines and { pane = lines.pane, count = lines.lines and #lines.lines or nil, error = lines.error } or nil,
    filter = filter,
    level = built and built.level or nil,
    quietShown = quietShown,
    quietFolded = quietFolded,
    folds = { shown = chosenShown, folded = chosenFolded },
    items = #items,
    first = items[1] and items[1].key or nil,
    hoverPane = hoverPane,
    drawnAt = os.time(),
  })
end

local function needsTick()
  if not isOpen then
    return false
  end
  if ask ~= nil then
    return true
  end
  for _, at in pairs(changedAt) do
    if noctalia.nowMs() - at < FADE_MS then
      return true
    end
  end
  for _, r in ipairs(shown.rows or {}) do
    if r.working and not r.degraded then
      return true
    end
  end
  return false
end

local ticking = false
local function updateTick()
  local want = needsTick()
  if want ~= ticking then
    ticking = want
    panel.setNeedsFrameTick(want)
  end
end

-- Remember when a row's shape changed, for its 200 ms fade.
local function noteShapes()
  local now = noctalia.nowMs()
  local seen = {}
  for _, r in ipairs(shown.rows or {}) do
    local shape = (present.shape(r))
    seen[r.pane] = true
    if lastShape[r.pane] ~= nil and lastShape[r.pane] ~= shape then
      changedAt[r.pane] = now
    end
    lastShape[r.pane] = shape
  end
  for pane in pairs(lastShape) do
    if not seen[pane] then
      lastShape[pane] = nil
      changedAt[pane] = nil
    end
  end
end

function render()
  local col = c()
  local children = {}
  local status = shown.status
  local pm = nil
  if status == "live" or status == "no_window" or status == "no_bridge" then
    pm = panelmodel.build(shown, { filter = filter, folds = folds, expanded = expanded })
  end
  built = pm
  table.insert(children, header(col, pm))

  if status ~= "live" or mode == "form" then
    ask = nil
  end
  if status == "not_running" or status == nil then
    items = {}
    table.insert(children, centered(col, {
      assets.image("mark-outline", 32, col.text),
      ui.label({ text = tr("panel.not_running"), fontSize = fs(15), fontWeight = "semibold", color = col.strong }),
      ui.row({ gap = px(8) }, {
        button({ text = tr("panel.start_tern"), variant = "primary", onClick = function()
          commands.startTern()
          close()
        end }),
        button({ text = tr("panel.start_with_agent"), variant = "outline", onClick = function()
          commands.startTern()
          openForm(nil)
        end }),
      }),
    }))
  elseif status == "update" then
    items = {}
    table.insert(children, centered(col, {
      assets.image("mark-outline", 32, col.text),
      ui.label({ text = tr("panel.update_title"), fontSize = fs(15), fontWeight = "semibold", color = col.strong }),
      ui.label({ text = tr("panel.update_body"), fontSize = fs(12), color = col.text, maxWidth = px(CONTENT_W - 40), textAlign = "center" }),
    }))
  elseif mode == "form" then
    items = {}
    table.insert(children, formView(col))
    table.insert(children, ui.spacer({ flexGrow = 1 }))
  elseif status == "live" and pm.empty then
    items = {}
    table.insert(children, centered(col, {
      assets.image("mark", 32, col.quiet),
      ui.label({ text = tr("panel.empty_title"), fontSize = fs(15), fontWeight = "semibold", color = col.strong }),
      ui.label({ text = tr("panel.empty_body"), fontSize = fs(12), color = col.text, maxWidth = px(CONTENT_W - 60), textAlign = "center" }),
      button({ text = tr("panel.new_agent_more"), variant = "primary", onClick = function()
        openForm(nil)
      end }),
    }))
  else
    items = navItems(pm)
    ensureSelection()
    -- A question whose row left the list or changed is void.
    if ask ~= nil and not ask.sent and not askValid() then
      ask = nil
    end
    table.insert(children, listView(col, pm))
    table.insert(children, ui.separator({ color = col.line }))
    table.insert(children, footer(col))
  end
  panel.render(ui.column({ flexGrow = 1, gap = px(P.gap) }, children))
  updateTick()
  publishView()
end

-- ── input ────────────────────────────────────────────────────────────────────────────

local function move(delta)
  if #items == 0 then
    return
  end
  local index = 1
  for i, it in ipairs(items) do
    if it.key == selected then
      index = i
    end
  end
  index = math.clamp(index + delta, 1, #items)
  selected = items[index].key
  ask = nil
  render()
end

-- Tab: the next item that needs you, waiting first, then unseen.
local function nextNeed(delta)
  local need = {}
  for _, it in ipairs(items) do
    if it.kind == "card" then
      table.insert(need, it)
    end
  end
  for _, it in ipairs(items) do
    if it.kind == "row" and it.row.unseen then
      table.insert(need, it)
    end
  end
  if #need == 0 then
    return
  end
  local at = 0
  for i, it in ipairs(need) do
    if it.key == selected then
      at = i
    end
  end
  at = (at - 1 + delta) % #need + 1
  selected = need[at].key
  ask = nil
  render()
end

local function selectedRow()
  local it = selectedItem()
  return it and it.row or nil
end

local function toggleFold()
  local it = selectedItem()
  if it == nil then
    return
  end
  local g = it.group
  if g == nil and it.row ~= nil then
    for _, i2 in ipairs(items) do
      if i2.kind == "session" and i2.group.id == panelmodel.groupId(it.row) then
        g = i2.group
      end
    end
  end
  if it.kind == "merged" then
    for _, g2 in ipairs(it.entry.groups) do
      folds[g2.id] = "shown"
    end
  elseif g ~= nil then
    toggleGroup(g, built ~= nil and built.crowded)
  end
  render()
end

local KEYS = {
  Down = "down", j = "down", Cyrillic_shorti = "down",
  Up = "up", k = "up", Cyrillic_ka = "up",
  Tab = "next", ISO_Left_Tab = "prev", ["Shift+Tab"] = "prev", ["Shift+ISO_Left_Tab"] = "prev",
  Return = "enter", KP_Enter = "enter", ["Ctrl+Return"] = "enter_stay",
  space = "fold",
  l = "lines", Cyrillic_el = "lines",
  ["Shift+l"] = "lines_again", ["Shift+L"] = "lines_again", L = "lines_again",
  ["Shift+Cyrillic_el"] = "lines_again", ["Shift+Cyrillic_EL"] = "lines_again", Cyrillic_EL = "lines_again",
  x = "interrupt", Cyrillic_softsign = "interrupt",
  ["Shift+x"] = "stop", ["Shift+X"] = "stop", ["Shift+Cyrillic_softsign"] = "stop", ["Shift+U045D"] = "stop", U045D = "stop",
  n = "new", Cyrillic_en = "new",
  slash = "filter",
  ["Shift+r"] = "sync", ["Shift+R"] = "sync", ["Shift+Cyrillic_er"] = "sync", ["Shift+Cyrillic_ER"] = "sync", Cyrillic_ER = "sync",
  Escape = "escape",
}

function onKey(chord, pressed)
  -- While the filter or the form's prompt has the keyboard, text keys belong to it, press and
  -- release: no action, no change to a question's release tracking.
  if (mode == "form" or filterFocused) and present.isTextKey(chord) then
    return
  end
  if pressed ~= true and pressed ~= "true" then
    -- The release of the key that asked: its next press may confirm.
    if ask ~= nil and not ask.sent and not ask.ready and present.physicalKey(chord) == ask.key then
      ask.ready = true
      render()
    end
    return
  end
  local action = KEYS[chord]
  if action == nil then
    return
  end
  if mode == "form" then
    if action == "enter" then
      submitForm(false)
    elseif action == "enter_stay" then
      submitForm(true)
    elseif action == "prev" then
      leaveForm()
      render()
    end
    return
  end
  if not model.isLive(shown) and shown.status ~= "no_window" and shown.status ~= "no_bridge" then
    if action == "enter" and shown.status == "not_running" then
      commands.startTern()
      close()
    end
    return
  end
  if ask ~= nil and not ask.sent then
    if (action == "interrupt" and ask.kind == "interrupt") or (action == "stop" and ask.kind ~= "interrupt") then
      if ask.ready then
        confirmAsk()
      end
      return
    elseif action == "enter" or action == "escape" then
      cancelAsk()
      return
    end
  end
  if action == "down" then
    move(1)
  elseif action == "up" then
    move(-1)
  elseif action == "next" then
    nextNeed(1)
  elseif action == "prev" then
    nextNeed(-1)
  elseif action == "enter" or action == "enter_stay" then
    local it = selectedItem()
    if it == nil then
      return
    end
    if it.row ~= nil and not it.row.degraded then
      jump(it.row.pane)
    elseif it.kind == "session" and model.isLive(shown) and not it.group.parked then
      commands.switch(it.group.id)
      close()
    elseif it.row ~= nil and shown.status == "no_window" then
      commands.startTern()
      close()
    else
      toggleFold()
    end
  elseif action == "fold" then
    toggleFold()
  elseif action == "lines" or action == "lines_again" then
    local row = selectedRow()
    if row ~= nil and not row.degraded then
      if action == "lines" then
        toggleLines(row.pane)
      else
        fetchLines(row.pane)
      end
    end
  elseif action == "interrupt" then
    startAsk(selectedRow(), "interrupt", chord)
  elseif action == "stop" then
    startAsk(selectedRow(), "stop", chord)
  elseif action == "new" then
    if model.isLive(shown) then
      local row = selectedRow()
      openForm(row and row.session or nil)
    end
  elseif action == "filter" then
    filter = filter or ""
    filterKey += 1
    filterFocused = true
    render()
  elseif action == "sync" then
    commands.sync()
  elseif action == "escape" then
    close()
  end
end

function onFrameTick(deltaMs)
  local dirty = false
  spinAcc += deltaMs
  if spinAcc >= SPIN_MS then
    spinAcc = 0
    spinFrame = (spinFrame + 1) % 4
    dirty = true
  end
  for pane, at in pairs(changedAt) do
    if noctalia.nowMs() - at < FADE_MS + 50 then
      dirty = true
    end
  end
  if ask ~= nil and not ask.sent and noctalia.nowMs() - ask.at > ASK_MS then
    ask = nil
    dirty = true
  end
  if ask ~= nil and ask.sent then
    local row = rowByPane(ask.pane)
    -- The row stays a question until Tern reports the new state (or the pane is gone).
    if row == nil or row.state ~= ask.state or noctalia.nowMs() - ask.at > commands.TIMEOUT_MS then
      ask = nil
      dirty = true
    end
  end
  commands.poll(link)
  if dirty then
    render()
  else
    updateTick()
  end
end

-- ── lifecycle ────────────────────────────────────────────────────────────────────────

noctalia.state.watch("link", function(value)
  link = type(value) == "table" and value or model.link()
  shown = link
  noteShapes()
  if isOpen then
    render()
  end
end)

-- Ages and loudness move with the clock even when no snapshot changes: the service publishes
-- the minute.
noctalia.state.watch("clock.minute", function()
  if isOpen then
    render()
  end
end)

function onOpen(context)
  filterFocused = false
  isOpen = true
  openGen += 1
  shown = link
  noteShapes()
  ask, lines, menuFor, hoverPane = nil, nil, nil, nil
  leaveForm()
  filter = nil
  local intent = noctalia.state.get("panel.intent")
  noctalia.state.set("panel.intent", nil)
  -- The longest waiter is selected when the panel opens, unless something asked otherwise.
  local waiters = model.isLive(shown) and panelmodel.build(shown, {}).band or {}
  selected = waiters[1] and ("card:" .. waiters[1].pane) or nil
  if type(intent) == "table" and noctalia.nowMs() - (tonumber(intent.at) or 0) < 5000 then
    if intent.select ~= nil then
      local key = "row:" .. intent.select
      for _, r in ipairs(waiters) do
        if r.pane == intent.select then
          key = "card:" .. r.pane
        end
      end
      selected = key
    end
    if intent.form then
      openForm(intent.session, intent.prompt)
    elseif intent.ask ~= nil and intent.select ~= nil then
      -- The chip menu's Interrupt: the row's question, armed (a click, not a held key).
      render()
      startAsk(model.findRow(shown, intent.select), intent.ask, nil)
    end
  end
  if model.isLive(shown) then
    commands.sync()
  end
  render()
end

function onClose()
  filterFocused = false
  isOpen = false
  ask, lines, menuFor = nil, nil, nil
  leaveForm()
  ticking = false
  panel.setNeedsFrameTick(false)
  publishView()
end

render()
