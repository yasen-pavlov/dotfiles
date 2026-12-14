--!nonstrict
-- [[panel]] menu: the capsule's right-click menu (board 5, mouse table). Bar widgets have no
-- native context menu in Noctalia 5.7 (panel.openContextMenu works only from a button inside
-- a panel), so this is a small floating panel at the click, drawn like Noctalia's menu.
-- The bar says which menu through state "menu" = { kind, pane }:
--   chip     Jump · Interrupt (opens the panel with that row's question armed) · Open panel
--   capsule  New agent… · Refresh · Open Tern · Settings
--   off      Start Tern · Start with a new agent…   (not running, or no window)
--   fix      Open panel · Settings                  (bridge missing, or update needed: the
--            panel shows what to do)
-- Keys: ↑ ↓ (j k) move, ↵ runs, Esc closes.

local model = require("./lib/model.luau")
local commands = require("./lib/commands.luau")
local theme = require("./lib/theme.luau")

local tr = noctalia.tr
local px = theme.px
local fs = theme.fontSize

local ROW_H = 34
local GLYPH = 16

local request = { kind = "capsule" }
local highlight = 1

local function openPanel(intent)
  noctalia.state.set("panel.intent", intent)
  noctalia.togglePanel("muty/tern:panel")
end

local function openTern()
  local link = model.link()
  if model.isLive(link) and link.windows[1] ~= nil then
    commands.raise(link.windows[1].pid)
  else
    commands.startTern()
  end
end

local function entries()
  local kind = request.kind
  if kind == "chip" then
    local pane = request.pane
    return {
      { label = tr("menu.jump"), glyph = "arrow-big-right-lines", run = function() commands.focus(pane) end },
      {
        label = tr("menu.interrupt"), glyph = "player-pause",
        run = function() openPanel({ select = pane, ask = "interrupt", at = noctalia.nowMs() }) end,
      },
      { label = tr("menu.open_panel"), glyph = "layout-sidebar-right", run = function() openPanel({ select = pane, at = noctalia.nowMs() }) end },
    }
  elseif kind == "fix" then
    return {
      { label = tr("menu.open_panel"), glyph = "layout-sidebar-right", run = function() openPanel({ at = noctalia.nowMs() }) end },
      { label = tr("menu.settings"), glyph = "settings", run = function() noctalia.openSettings() end },
    }
  elseif kind == "off" then
    return {
      { label = tr("menu.start_tern"), glyph = "player-play", run = function() commands.startTern() end },
      {
        label = tr("menu.start_with_agent"), glyph = "plus",
        run = function()
          commands.startTern()
          openPanel({ form = true, at = noctalia.nowMs() })
        end,
      },
    }
  end
  return {
    { label = tr("menu.new_agent"), glyph = "plus", run = function() openPanel({ form = true, at = noctalia.nowMs() }) end },
    { label = tr("menu.refresh"), glyph = "refresh", run = function() commands.sync() end },
    { label = tr("menu.open_tern"), glyph = "app-window", run = openTern },
    { label = tr("menu.settings"), glyph = "settings", run = function() noctalia.openSettings() end },
  }
end

local function activate(i)
  local e = entries()[i]
  if e == nil then
    return
  end
  panel.close()
  e.run()
end

local function render()
  local c = theme.colors()
  local rows = {}
  for i, e in ipairs(entries()) do
    local on = i == highlight
    table.insert(rows, ui.row({
      key = "e" .. i,
      height = px(ROW_H),
      paddingH = px(10),
      gap = px(10),
      align = "center",
      radius = px(6),
      fill = on and c.rowActive or nil,
      onClick = function()
        activate(i)
      end,
      onHover = function(state)
        if state == "true" and highlight ~= i then
          highlight = i
          render()
        end
      end,
    }, {
      ui.glyph({ name = e.glyph, size = px(GLYPH), color = on and c.strong or c.text }),
      ui.label({ text = e.label, fontSize = fs(13), color = on and c.strong or c.text }),
    }))
  end
  panel.render(ui.column({ padding = px(6), gap = px(2) }, rows))
end

function onOpen()
  local value = noctalia.state.get("menu")
  request = type(value) == "table" and value or { kind = "capsule" }
  highlight = 1
  render()
end

function onKey(chord, pressed)
  if pressed ~= true and pressed ~= "true" then
    return
  end
  local n = #entries()
  if chord == "Down" or chord == "j" or chord == "Cyrillic_shorti" then
    highlight = highlight % n + 1
    render()
  elseif chord == "Up" or chord == "k" or chord == "Cyrillic_ka" then
    highlight = (highlight - 2) % n + 1
    render()
  elseif chord == "Return" or chord == "KP_Enter" then
    activate(highlight)
  elseif chord == "Escape" then
    panel.close()
  end
end

render()
