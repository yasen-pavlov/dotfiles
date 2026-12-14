--!nonstrict
-- Colours and sizes from board 8 (Tokens). A palette role wherever the board names one; a hex
-- only where no role exists, each with its light pair (chosen by the luminance of the
-- palette's `surface`). Accent text darkens in a light palette; accent fills stay bright.
--
-- Two units. Noctalia multiplies every size a plugin gives by its scale (×1.2 here: the user's
-- bar `scale` and `ui_scale`).
--   Geometry (heights, widths, paddings, gaps, radii, SVG images) is in final on-screen pixels
--   as drawn on the boards, so it goes through M.px (board px / 1.2).
--   Text (every fontSize, including the agent glyphs, which are font-rendered) is in Noctalia
--   units, the steps Noctalia's own panels and the user's other plugins use, so it lands at
--   ×1.2 on screen like the text around it. It goes through M.fontSize, nothing else.

local M = {}

M.SCALE = 1.2

-- A board size (final pixels) as the size to hand to Noctalia.
function M.px(n)
  return n / M.SCALE
end

-- A board text size as the fontSize to hand to Noctalia: the board's number taken as Noctalia
-- units (on screen n × SCALE).
function M.fontSize(n)
  return n
end

local function channel(hex, from)
  local v = tonumber(string.sub(hex, from, from + 1), 16) / 255
  if v <= 0.03928 then
    return v / 12.92
  end
  return ((v + 0.055) / 1.055) ^ 2.4
end

local function luminance(hex)
  if type(hex) ~= "string" or not string.match(hex, "^#%x%x%x%x%x%x") then
    return 0
  end
  return 0.2126 * channel(hex, 2) + 0.7152 * channel(hex, 4) + 0.0722 * channel(hex, 6)
end

local function role(name, fallback)
  local ok, value = pcall(noctalia.getColor, name)
  if ok and type(value) == "string" then
    return string.upper(value)
  end
  return fallback
end

-- Resolved per call: a palette switch reaches every entry on its next render.
function M.colors()
  local surface = role("surface", "#212121")
  local dark = luminance(surface) < 0.5
  local c = { dark = dark, surface = surface }
  c.primary = role("primary", "#FF9800") -- fills: solid chip, primary buttons
  c.onPrimary = role("on_primary", "#212121")
  if dark then
    c.waitingFg = c.primary
    c.waitingTint = "#49361B"
    c.waitingCard = "#2A2419"
    c.working = role("secondary", "#82AAFF")
    c.unseen = role("tertiary", "#80CBC4")
    c.failed = role("error", "#FF5370")
    c.failedBg = "#2B1E21"
    c.quiet = role("on_surface_variant", "#8C8B8B")
    c.text = role("on_surface", "#B0BEC5")
    c.strong = "#EEFFFF"
    c.panelBg = surface
    c.rowActive = "#2A2A2A"
    c.line = role("outline_variant", "#474747")
  else
    c.waitingFg = "#A65400"
    c.waitingTint = "#FFE0B2"
    c.waitingCard = "#FFF3E0"
    c.working = "#2F5FD0"
    c.unseen = "#00796B"
    c.failed = "#C62845"
    c.failedBg = "#FDE7EA"
    c.quiet = "#5E6E77"
    c.text = "#455A64"
    c.strong = "#263238"
    c.panelBg = "#FAFAFA"
    c.rowActive = "#ECEFF1"
    c.line = "#CFD8DC"
  end
  -- Inner fill of the capsule while it shows a count (board 2, bright-wallpaper fix).
  c.capsuleInk = "surface/0.88"
  return c
end

-- Board 8 sizes. Geometry in final pixels (pass through M.px); text and glyph sizes in Noctalia
-- units (pass through M.fontSize).
M.size = {
  -- Geometry (final pixels).
  capsuleH = 28,
  chipH = 22,
  chipRadius = 6,
  chipPad = 7,
  chipGap = 5,
  mark = 16,
  shapeBar = 9,
  shapeRow = 11,
  -- Text (Noctalia units).
  glyphBar = 14,
  glyphRow = 14,
  glyphCard = 16,
  glyphSheet = 22,
  tag = 11,
  count = 13, -- board 12, one step up: the caption step the neighbouring bar widgets use
  age = 11,
  rowTitle = 13,
  question = 14,
  sheetQuestion = 16,
  -- Geometry (final pixels).
  panelPad = 14,
  rowH = 34,
  rowRadius = 6,
  rowGap = 8,
  sessionH = 30,
  cardRadius = 9,
  cardPadV = 10,
  cardPadH = 12,
  control = 28,
  sheetW = 720,
}

-- The agent glyph and monospace text: JetBrainsMono Nerd Font, loaded once per runtime.
local monoFamily = nil
-- The proportional-icon build first: its glyphs keep their full width at 14 px.
local MONO_FILES = {
  "/usr/share/fonts/TTF/JetBrainsMonoNerdFont-Regular.ttf",
  "/usr/share/fonts/TTF/JetBrainsMonoNerdFontMono-Regular.ttf",
  "~/.local/share/fonts/JetBrainsMonoNerdFontMono-Regular.ttf",
}
function M.mono()
  if monoFamily == nil then
    monoFamily = false
    for _, path in ipairs(MONO_FILES) do
      if noctalia.fileExists(path) then
        local family = noctalia.loadFont(path)
        if family ~= nil then
          monoFamily = family
          break
        end
      end
    end
  end
  return monoFamily or nil
end

return M
