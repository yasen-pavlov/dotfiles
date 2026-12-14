--!nonstrict
-- [[widget]] bar: the capsule (board 2). When someone waits it names the longest waiter in a
-- chip (diamond, the agent's glyph, tag, age) that gets louder with the wait; everything else
-- is a count with its own shape. Mouse map on board 5.
--
-- Rendering is change-driven: the capsule is rebuilt only when lib/barmodel.luau's signature
-- changes. The one timer runs once a minute and only while someone waits (age label and
-- loudness step); otherwise the update interval is an hour and does nothing new.

local model = require("./lib/model.luau")
local barmodel = require("./lib/barmodel.luau")
local present = require("./lib/present.luau")
local commands = require("./lib/commands.luau")
local theme = require("./lib/theme.luau")
local assets = require("./lib/assets.luau")

local px = theme.px
local fs = theme.fontSize
local S = theme.size

local WAIT_TICK_MS = 60000
local IDLE_TICK_MS = 3600000

local link = model.link()
local cursor = 0 -- scroll steps over the chip, away from the longest waiter
local overChip = false
local current = barmodel.derive(link, os.time(), cursor)
local renderedSignature = nil
local renders = 0
local interval = 0

local function setInterval(ms)
  if ms ~= interval then
    interval = ms
    noctalia.setUpdateInterval(ms)
  end
end

local function count(n, color)
  return ui.label({ text = tostring(n), fontSize = fs(S.count), fontWeight = "semibold", color = color })
end

local function jumpToChip()
  if current.chip ~= nil then
    commands.focus(current.chip.pane)
  end
end

local function chipHover(state)
  overChip = state == "true"
  if not overChip and cursor ~= 0 then
    cursor = 0
    current = barmodel.derive(link, os.time(), cursor)
    render()
  end
end

local function chipNode(chip, c)
  local fill, border, ink = c.panelBg, c.waitingFg, c.waitingFg
  if chip.step == "tint" then
    fill = c.waitingTint
  elseif chip.step == "solid" then
    fill, border, ink = c.primary, c.primary, c.onPrimary
  end
  local children = { assets.image("diamond", 9, ink) }
  if chip.glyph ~= nil then
    table.insert(children, ui.label({
      text = chip.glyph, fontSize = fs(S.glyphBar), fontFamily = theme.mono(), color = ink, baseline = "pictographic",
    }))
  else
    table.insert(children, assets.image("mark", 16, ink))
  end
  table.insert(children, ui.label({ text = chip.tag, fontSize = fs(S.tag), fontWeight = "bold", color = ink }))
  if chip.age ~= "" then
    table.insert(children, ui.label({ text = chip.age, fontSize = fs(S.age), fontWeight = "semibold", color = ink }))
  end
  return ui.row({
    key = "chip",
    height = px(S.chipH),
    radius = px(S.chipRadius),
    paddingH = px(S.chipPad),
    gap = px(4),
    align = "center",
    fill = fill,
    border = border,
    borderWidth = px(1),
    onClick = jumpToChip,
    onHover = chipHover,
  }, children)
end

function render()
  local m = current
  local signature = barmodel.signature(m)
  if signature == renderedSignature then
    return
  end
  renderedSignature = signature
  setInterval(#m.waiters > 0 and WAIT_TICK_MS or IDLE_TICK_MS)

  if m.look == "off" and noctalia.getConfig("hide_when_not_running") == true then
    barWidget.clearTooltip()
    barWidget.setVisible(false)
    return
  end
  barWidget.setVisible(true)

  local c = theme.colors()
  local children = {}
  if m.chip ~= nil then
    table.insert(children, chipNode(m.chip, c))
  elseif m.mark == "outline" then
    table.insert(children, assets.image("mark-outline", 16, c.text, { key = "mark", opacity = 0.55 }))
  elseif m.mark == "window" then
    table.insert(children, assets.image("mark-window", 16, c.text, { key = "mark" }))
  else
    table.insert(children, assets.image("mark", 16, m.ink and c.text or c.quiet, { key = "mark" }))
  end
  if m.plus > 0 then
    table.insert(children, ui.label({
      key = "plus", text = "+" .. m.plus, fontSize = fs(S.count), fontWeight = "semibold", color = c.waitingFg,
    }))
  end
  if m.working > 0 then
    table.insert(children, ui.row({ key = "work", gap = px(3), align = "center" }, {
      assets.image("arc", 11, c.working),
      count(m.working, c.working),
    }))
  end
  if m.unseen > 0 then
    local color = m.failed and c.failed or c.unseen
    table.insert(children, ui.row({ key = "unseen", gap = px(3), align = "center" }, {
      assets.image(m.failed and "cross" or "dot", 9, color),
      count(m.unseen, color),
    }))
  end
  for _, host in ipairs(m.hostsOff) do
    table.insert(children, ui.row({ key = "off-" .. host, gap = px(3), align = "center" }, {
      assets.image("slash", 11, c.quiet),
      ui.label({ text = host, fontSize = fs(S.age), color = c.quiet }),
    }))
  end

  local vertical = barWidget.isVertical()
  local container = vertical and ui.column or ui.row
  -- Counted right at the only barWidget.render call: check 16 reads this to prove the bar
  -- redraws nothing while nobody waits.
  renders += 1
  noctalia.state.set("bar", { renders = renders, signature = signature })
  barWidget.render(container({
    gap = px(6),
    align = "center",
    fill = m.ink and c.capsuleInk or nil,
    radius = m.ink and px(S.chipRadius + 2) or nil,
    paddingH = m.ink and px(3) or nil,
    height = m.ink and px(S.capsuleH - 4) or nil,
  }, children))
  barWidget.setTooltip(barmodel.tooltip(m))
end

local function refresh()
  current = barmodel.derive(link, os.time(), cursor)
  render()
end

noctalia.state.watch("link", function(value)
  link = type(value) == "table" and value or model.link()
  refresh()
end)

function update()
  refresh()
  commands.poll(link)
end

-- Without a live Tern, clicks follow lib/present.luau STATUS like the launcher and the sheet:
-- not running / no window start Tern, bridge missing / update open the panel (it shows the fix).
local function statusAction()
  return present.statusInfo(link.status).action
end

function onClick()
  if link.status == "not_running" then
    commands.startTern()
  else
    noctalia.togglePanel("muty/tern:panel")
  end
end

function onMiddleClick()
  if model.isLive(link) then
    if overChip then
      noctalia.togglePanel("muty/tern:panel")
    else
      local w = link.windows and link.windows[1]
      if w ~= nil then
        commands.raise(w.pid)
      end
    end
  elseif statusAction() == "start" then
    commands.startTern()
  else
    noctalia.togglePanel("muty/tern:panel")
  end
end

function onRightClick()
  local kind = "capsule"
  if not model.isLive(link) then
    kind = statusAction() == "start" and "off" or "fix"
  elseif overChip and current.chip ~= nil then
    kind = "chip"
  end
  noctalia.state.set("menu", { kind = kind, pane = current.chip and current.chip.pane or nil, at = noctalia.nowMs() })
  noctalia.togglePanel("muty/tern:menu")
end

-- Scrolling over the chip names the next or previous waiter; it does nothing else.
function onScroll(axis, steps)
  if not overChip or #current.waiters < 2 then
    return
  end
  local n = tonumber(steps) or 0
  if n == 0 then
    return
  end
  cursor += n > 0 and 1 or -1
  refresh()
end

refresh()
