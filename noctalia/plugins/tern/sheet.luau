--!nonstrict
-- [[panel]] sheet: the keyboard triage sheet (board 7, without the reply layer). One waiter at
-- a time, longest first, with the whole question; Tab / Shift+Tab (or ↓ ↑, j k) walk the
-- waiters, then the unseen items. ↵ jumps and closes, x interrupts (asks in the sheet; x
-- again, after that x was released, confirms; ↵ cancels), Esc closes. Nobody waits and
-- nothing is unseen: one calm line; ↵ opens the panel. Without a live Tern: the status's line
-- and ↵ does its action (lib/present.luau STATUS). Opened only by
-- `noctalia msg panel-toggle muty/tern:sheet` (the lead binds Super+U).
--
-- The selection is the pane shown: it stays across snapshots and moves only when that pane
-- leaves the walk.
--
-- A [[panel]] rather than a [[layer]]: a layer shown from IPC gets the keyboard in Noctalia
-- 5.7, but only text keys and Enter reach Lua (through a focused input), never Tab or Esc.

local model = require("./lib/model.luau")
local barmodel = require("./lib/barmodel.luau")
local present = require("./lib/present.luau")
local commands = require("./lib/commands.luau")
local theme = require("./lib/theme.luau")
local assets = require("./lib/assets.luau")
local buttons = require("./lib/buttons.luau")

local tr = noctalia.tr
local px = theme.px
local fs = theme.fontSize
local S = theme.size

local CONTENT_W = 688
local SPIN_MS = 150
local TAG_MAX_W = 192

local link = model.link()
local isOpen = false
local index = 1 -- position of selectedPane in the walk, as last drawn
local selectedPane = nil
-- ask: { pane, at, sent, state, identity, key (physical key that asked; nil for the mouse),
--        ready }. As in the panel: a key-armed question confirms only with a press after the
-- release of that same key; Noctalia 5.7.0 sends no repeats for a held key (measured), so a
-- press seen after arming is a new press.
local ask = nil
local busy = {} -- pane -> true while its interrupt is pending
local spinFrame, spinAcc = 0, 0

-- Waiters (longest first), then unseen rows in Tern's order.
local function walk()
  local out = {}
  for _, r in ipairs(barmodel.waiters(link.rows)) do
    table.insert(out, { row = r, kind = "waiting" })
  end
  for _, r in ipairs(link.rows or {}) do
    if r.unseen and not r.needsYou then
      table.insert(out, { row = r, kind = "unseen" })
    end
  end
  return out
end

-- Keep the selected pane; a pane that left the walk hands over to the item now at its place.
local function place(list)
  if #list == 0 then
    index = 1
    return
  end
  for i, it in ipairs(list) do
    if it.row.pane == selectedPane then
      index = i
      return
    end
  end
  index = math.clamp(index, 1, #list)
  selectedPane = list[index].row.pane
end

local function counts(list, kind)
  local n, at = 0, 0
  for i, it in ipairs(list) do
    if it.kind == kind then
      n += 1
      if i == index then
        at = n
      end
    end
  end
  return n, at
end

local function close()
  panel.close()
end

local function jumpTo(it)
  commands.focus(it.row.pane)
  close()
end

local function ageChip(row, col)
  local age = model.age(row.since, os.time())
  if age == "" then
    return nil
  end
  local step = present.loudness(row.since, os.time())
  local fill, border, ink = col.waitingCard, col.waitingFg, col.waitingFg
  if step == "tint" then
    fill = col.waitingTint
  elseif step == "solid" then
    fill, border, ink = col.primary, col.primary, col.onPrimary
  end
  return ui.row({ paddingH = px(6), height = px(24), radius = px(5), gap = px(4), align = "center", fill = fill, border = border, borderWidth = px(1) }, {
    assets.image("diamond", 9, ink),
    ui.label({ text = age, fontSize = fs(13), fontWeight = "bold", color = ink }),
  })
end

local function glyphOrMark(name, size, color)
  if name.glyph ~= nil then
    return ui.label({ text = name.glyph, fontSize = fs(size), fontFamily = theme.mono(), color = color, baseline = "pictographic" })
  end
  return assets.image("mark", 16, color)
end

-- The calm line and its hint; `working` adds the spinner (the sheet's frame tick turns it).
local function calm(col, text, working, hint)
  local line = { assets.image("mark", 16, col.quiet), ui.label({ text = text, fontSize = fs(16), fontWeight = "semibold", color = col.strong }) }
  if working then
    table.insert(line, assets.image("spin" .. spinFrame, 11, col.working))
  end
  return ui.column({ key = "calm", flexGrow = 1, align = "center", justify = "center", gap = px(8) }, {
    ui.row({ gap = px(8), align = "center" }, line),
    ui.label({ text = hint, fontSize = fs(12), color = col.quiet }),
  })
end

local function publishView(list)
  local it = list and list[index] or nil
  noctalia.state.set("sheet.view", {
    open = isOpen, index = index, count = list and #list or 0,
    pane = it and it.row.pane or nil, kind = it and it.kind or nil,
    ask = ask and { pane = ask.pane, sent = ask.sent, ready = ask.ready, key = ask.key } or nil,
    drawnAt = os.time(),
  })
end

local function render()
  local col = theme.colors()
  local status = link.status
  if status ~= "live" then
    ask = nil
    publishView(nil)
    panel.render(calm(col, tr(present.statusInfo(status).sheet), nil, tr("sheet.esc_closes")))
    return
  end
  local list = walk()
  place(list)
  local it = list[index]
  if ask ~= nil and not ask.sent and (it == nil or ask.pane ~= it.row.pane or present.identity(it.row) ~= ask.identity) then
    ask = nil -- its pane moved away or changed
  end
  publishView(list)
  if #list == 0 then
    local c = link.counts or model.emptyCounts()
    panel.render(calm(col, tr("sheet.calm", { working = c.working or 0 }), (c.working or 0) > 0, tr("sheet.calm_hint")))
    return
  end
  local row = it.row
  local name = present.parseTitle(row.title, row.sessionName)
  local waiting = it.kind == "waiting"
  local accent = waiting and col.waitingFg or col.unseen

  local n, at = counts(list, it.kind)
  local top = ui.row({ gap = px(8), align = "center" }, {
    ui.label({
      text = tr(waiting and "sheet.needs_you" or "sheet.unseen", { i = at, n = n }),
      fontSize = fs(11), fontWeight = "bold", color = accent,
    }),
    ui.spacer({ flexGrow = 1 }),
    ui.label({ text = tr("sheet.tab_next") .. " · " .. tr("sheet.esc_close"), fontSize = fs(11), color = col.quiet }),
  })

  local titleRow = {
    glyphOrMark(name, S.glyphSheet, accent),
    ui.label({ text = name.tag, fontSize = fs(13), fontWeight = "bold", color = accent, maxLines = 1, maxWidth = px(TAG_MAX_W) }),
    ui.label({ text = name.title, fontSize = fs(18), fontWeight = "semibold", color = col.strong, maxLines = 1, maxWidth = px(math.max(120, CONTENT_W - 250 - math.min(TAG_MAX_W, utf8.len(name.tag) * 13 * theme.SCALE * 0.62))) }),
    ui.spacer({ flexGrow = 1 }),
  }
  if waiting then
    local chip = ageChip(row, col)
    if chip ~= nil then
      table.insert(titleRow, chip)
    end
  end

  local tabText = row.tabPosition and tr("sheet.tab", { n = row.tabPosition }) or nil
  local meta = present.parts(row.model, row.sessionName, tabText, row.hostName)

  local body
  if waiting then
    body = present.oneLine(row.lastMessage)
  elseif row.class == "agent" and row.state ~= "exited" then
    body = tr("sheet.finished")
  else
    body = tr("sheet.exited", { code = tostring(row.status or "?") })
  end

  local actions
  if ask ~= nil and ask.pane == row.pane then
    actions = ui.row({ key = "ask", gap = px(8), align = "center", padding = px(8), radius = px(6), fill = col.waitingCard, border = col.waitingFg, borderWidth = px(1) }, {
      assets.image("pause", 11, col.waitingFg),
      ui.label({ text = ask.sent and tr("panel.pending") or tr("panel.q_interrupt", { tag = name.tag }), fontSize = fs(13), color = col.strong, flexGrow = 1 }),
      ask.sent and ui.spacer({}) or buttons.cancel(tr("panel.cancel"), px(28), function()
        ask = nil
        render()
      end),
      ask.sent and ui.spacer({}) or buttons.accent(tr("panel.interrupt"), px(28), function()
        confirm()
      end),
    })
  else
    local buttons = { ui.spacer({ flexGrow = 1 }) }
    if row.class == "agent" and (row.state == "waiting_input" or row.state == "working") then
      table.insert(buttons, ui.button({ text = tr("sheet.interrupt"), variant = "outline", height = px(32), onClick = function()
        startAsk(row)
      end }))
    end
    table.insert(buttons, ui.button({ text = tr("sheet.jump"), variant = "primary", height = px(32), onClick = function()
      jumpTo(it)
    end }))
    actions = ui.row({ key = "actions", gap = px(8), align = "center" }, buttons)
  end

  -- Footer: the next item, then the glyphs of what is unseen.
  local footer = {}
  local nextItem = list[index + 1]
  if nextItem ~= nil then
    local nn = present.parseTitle(nextItem.row.title, nextItem.row.sessionName)
    table.insert(footer, ui.label({ text = tr("sheet.next"), fontSize = fs(12), color = col.quiet }))
    table.insert(footer, glyphOrMark(nn, 14, nextItem.kind == "waiting" and col.waitingFg or col.unseen))
    table.insert(footer, ui.label({ text = nn.tag, fontSize = fs(11), fontWeight = "bold", color = nextItem.kind == "waiting" and col.waitingFg or col.unseen }))
    table.insert(footer, ui.label({ text = nn.title, fontSize = fs(12), color = col.text, maxLines = 1, maxWidth = px(260) }))
    local extra = {}
    local age = model.age(nextItem.row.since, os.time())
    if age ~= "" then
      table.insert(extra, age)
    end
    if nextItem.row.hostName and not nextItem.row.hostLocal then
      table.insert(extra, nextItem.row.hostName)
    end
    if #extra > 0 then
      table.insert(footer, ui.label({ text = table.concat(extra, " · "), fontSize = fs(12), color = col.quiet }))
    end
  end
  table.insert(footer, ui.spacer({ flexGrow = 1 }))
  local unseenGlyphs = {}
  for i, other in ipairs(list) do
    if other.kind == "unseen" and i ~= index then
      table.insert(unseenGlyphs, other)
    end
  end
  if #unseenGlyphs > 0 then
    table.insert(footer, ui.label({ text = tr("sheet.then_unseen"), fontSize = fs(12), color = col.quiet }))
    for _, other in ipairs(unseenGlyphs) do
      local on = present.parseTitle(other.row.title, other.row.sessionName)
      if present.failed(other.row) then
        table.insert(footer, assets.image("cross", 9, col.failed))
      elseif on.glyph ~= nil then
        table.insert(footer, ui.label({ text = on.glyph, fontSize = fs(13), fontFamily = theme.mono(), color = col.unseen }))
      else
        table.insert(footer, assets.image("dot", 9, col.unseen))
      end
    end
  end

  panel.render(ui.column({ key = "sheet", flexGrow = 1, gap = px(10) }, {
    top,
    ui.row({ gap = px(8), align = "center" }, titleRow),
    ui.label({ text = table.concat(meta, " · "), fontSize = fs(12), color = col.quiet, maxLines = 1 }),
    ui.column({ padding = px(12), radius = px(6), fill = col.rowActive }, {
      ui.label({ text = body, fontSize = fs(S.sheetQuestion), color = col.strong, maxLines = 5, maxWidth = px(CONTENT_W - 24) }),
    }),
    actions,
    ui.spacer({ flexGrow = 1 }),
    ui.separator({ color = col.line }),
    ui.row({ key = "footer", gap = px(6), align = "center" }, footer),
  }))
end

-- chord: the key press that asked, nil for the mouse.
function startAsk(row, chord)
  if busy[row.pane] then
    return
  end
  local key = chord and present.physicalKey(chord) or nil
  ask = { pane = row.pane, at = noctalia.nowMs(), sent = false, state = row.state, identity = present.identity(row), key = key, ready = key == nil }
  render()
end

function confirm()
  if ask == nil or ask.sent then
    return
  end
  -- Right before sending: the pane must still be in the walk, unchanged.
  local row = model.findRow(link, ask.pane)
  if row == nil or present.identity(row) ~= ask.identity then
    ask = nil
    render()
    return
  end
  ask.sent = true
  ask.at = noctalia.nowMs()
  local pane = ask.pane
  busy[pane] = true
  commands.interrupt(pane, function()
    busy[pane] = nil
  end)
  render()
end

local function walkBy(delta)
  local list = walk()
  if #list == 0 then
    return
  end
  place(list)
  index = (index - 1 + delta) % #list + 1
  selectedPane = list[index].row.pane
  ask = nil
  render()
end

local KEYS = {
  Tab = "next", Down = "next", j = "next", Cyrillic_shorti = "next",
  ISO_Left_Tab = "prev", ["Shift+Tab"] = "prev", ["Shift+ISO_Left_Tab"] = "prev", Up = "prev", k = "prev", Cyrillic_ka = "prev",
  Return = "enter", KP_Enter = "enter",
  x = "interrupt", Cyrillic_softsign = "interrupt",
  Escape = "escape",
}

function onKey(chord, pressed)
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
  local list = walk()
  place(list)
  local it = list[index]
  if action == "escape" then
    close()
  elseif action == "next" then
    walkBy(1)
  elseif action == "prev" then
    walkBy(-1)
  elseif action == "enter" then
    if ask ~= nil and not ask.sent then
      ask = nil
      render()
    elseif link.status ~= "live" then
      local action = present.statusInfo(model.link().status).action
      close()
      if action == "start" then
        commands.startTern()
      elseif action == "panel" then
        noctalia.togglePanel("muty/tern:panel")
      end
    elseif it ~= nil then
      jumpTo(it)
    else
      close()
      noctalia.togglePanel("muty/tern:panel")
    end
  elseif action == "interrupt" and it ~= nil then
    if ask ~= nil and ask.pane == it.row.pane then
      if ask.ready and not ask.sent then
        confirm()
      end
    elseif it.row.class == "agent" and (it.row.state == "waiting_input" or it.row.state == "working") then
      startAsk(it.row, chord)
    end
  end
end

function onFrameTick(deltaMs)
  spinAcc += deltaMs
  local dirty = false
  if ask ~= nil and not ask.sent and noctalia.nowMs() - ask.at > 5000 then
    ask = nil
    dirty = true
  end
  if ask ~= nil and ask.sent then
    local row = model.findRow(link, ask.pane)
    if row == nil or row.state ~= ask.state or noctalia.nowMs() - ask.at > commands.TIMEOUT_MS then
      ask = nil
      dirty = true
    end
  end
  if spinAcc >= SPIN_MS then
    spinAcc = 0
    spinFrame = (spinFrame + 1) % 4
    local list = walk()
    if #list == 0 and (link.counts and link.counts.working or 0) > 0 then
      dirty = true
    end
  end
  commands.poll(link)
  if dirty then
    render()
  end
end

noctalia.state.watch("link", function(value)
  link = type(value) == "table" and value or model.link()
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

function onOpen()
  isOpen = true
  index = 1
  selectedPane = nil
  ask = nil
  panel.setNeedsFrameTick(true)
  if model.isLive(link) then
    commands.sync()
  end
  render()
end

function onClose()
  isOpen = false
  ask = nil
  panel.setNeedsFrameTick(false)
  publishView(nil)
end

render()
