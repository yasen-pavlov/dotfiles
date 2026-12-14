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
  questionLines = 3, -- a card shows this many lines of its question (crowded: 1)
  sheetQuestion = 16,
  allQuiet = 13, -- the panel's "All N agents are quiet." line
  noteTitle = 13, -- a degraded status's note: title, body, command
  noteBody = 12,
  noteMono = 11,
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

-- The panel's layout, final pixels: panel.luau lays the panel out with these and
-- lib/panelmodel.luau estimates from them what fits, so the two cannot drift apart. Rows and
-- session headers are S.rowH and S.sessionH, a card's padding and buttons S.cardPadV and
-- S.control.
M.panel = {
  height = 960, -- plugin.toml [[panel]] "panel": 800 units
  frameTop = 24, -- Noctalia's padding above a panel's content (measured)
  frameBottom = 16, -- and below it (measured)
  contentW = 465,
  headerH = 32,
  gap = 10, -- between header, list, separator and footer
  separatorH = 2, -- ui.separator, measured
  footerH = 20,
  listGap = 4, -- between the list's items
  filterH = 40, -- Noctalia's small ui.input (measured)
  bandH = 22, -- the "Needs you · N" line
  cardHeadH = 26,
  cardGap = 6,
  notePad = 12,
  noteGap = 6,
  noteTitleInset = 50, -- a note title's maxWidth is contentW minus this (glyph, gap, padding)
}

-- Line height per on-screen font pixel (measured: 16.8 px text sets 21 px lines).
M.LINE = 1.25

-- The height of one line of text at a text size (Noctalia units), final pixels.
function M.lineHeight(size)
  return math.ceil(size * M.SCALE * M.LINE)
end

-- The typical on-screen width of text at a text size (Noctalia units), final pixels: 0.58 em
-- per proportional character, 0.62 per monospace one. For width limits (how much room a label
-- leaves its neighbours), never for deciding what fits.
function M.textWidth(text, size, mono)
  local n = utf8.len(text or "") or #(text or "")
  return n * size * M.SCALE * (mono and 0.62 or 0.58)
end

-- Upper-bound character widths in em, by class, each at or above the widest glyph of its class
-- in SF Pro Display (the UI font, regular and semibold) and Noto Sans (its fallback). Code points
-- from U+2000 on (symbols, emoji, CJK) come from fallback fonts up to 1.25 em wide.
local NARROW = {}
for c in string.gmatch("iljtfrI.,;:'\"|!()[]", ".") do
  NARROW[c] = true
end
local XWIDE = { W = true, M = true, m = true, w = true, ["@"] = true, ["%"] = true, ["&"] = true }
local EM = { space = 0.28, narrow = 0.56, normal = 0.62, upper = 0.82, wide = 1.0, symbol = 1.3, mono = 0.62 }

local function maxEm(cp, mono)
  if cp >= 0x2000 then
    return EM.symbol
  elseif mono then
    return EM.mono
  elseif cp == 32 then
    return EM.space
  elseif cp >= 128 then
    return EM.wide -- Latin extended, Greek, Cyrillic, …
  end
  local c = string.char(cp)
  if XWIDE[c] then
    return EM.wide
  elseif NARROW[c] then
    return EM.narrow
  elseif string.match(c, "%u") then
    return EM.upper
  end
  return EM.normal
end

-- The code point at byte i and the index after it; a byte that does not start valid UTF-8 is
-- returned as nil and skipped alone.
local function nextCodepoint(text, i, n)
  local b = string.byte(text, i)
  local len = b < 0x80 and 1 or b >= 0xF0 and 4 or b >= 0xE0 and 3 or b >= 0xC2 and 2 or 0
  if len > 0 and i + len - 1 <= n then
    local ok, cp = pcall(utf8.codepoint, text, i)
    if ok and cp ~= nil then
      return cp, i + len
    end
  end
  return nil, i + 1
end

-- An upper bound of the on-screen width of one line of text at a text size, final pixels, by
-- code point (an invalid UTF-8 byte counts as a symbol; a non-string is empty). Accepted limit:
-- glyphs wider than 1.3 em (multi-em dashes, a few ligature letters) can make a question draw
-- one line more than estimated, which costs a one-line scroll in a level that claimed to fit.
function M.textWidthMax(text, size, mono)
  text = type(text) == "string" and text or ""
  local em, i, n = 0, 1, #text
  while i <= n do
    local cp
    cp, i = nextCodepoint(text, i, n)
    em += cp and maxEm(cp, mono) or EM.symbol
  end
  return em * size * M.SCALE
end

-- How many lines text takes when wrapped at `width` final pixels, at most maxLines: an upper
-- bound by M.textWidthMax, for deciding what fits. Input is one line (lib/present.luau oneLine:
-- words separated by single spaces). One pass, words placed greedily, a word wider than a line
-- running on into the next; it stops as soon as maxLines is reached, so the cost is bounded by
-- what fills maxLines lines whatever the length of the text.
function M.wrapLines(text, size, width, maxLines, mono)
  text = type(text) == "string" and text or ""
  local cap = maxLines or math.huge
  local unit = size * M.SCALE
  local space = maxEm(32, mono) * unit
  local lines, used, started = 1, 0, false -- lines so far, width used on the last one
  local word = 0 -- width of the word being read
  -- Lines and the last line's used width once the word being read is placed: after a space on
  -- the same line if it fits, else from a new line, running on over as many lines as it needs.
  local function placed()
    if started and used + space + word <= width then
      return lines, used + space + word
    end
    local k = math.max(1, math.ceil(word / width))
    return (started and lines or 0) + k, word - (k - 1) * width
  end
  local i, n = 1, #text
  while i <= n do
    if string.byte(text, i) == 32 then
      lines, used = placed()
      started = true
      word = 0
      i += 1
    else
      local cp
      cp, i = nextCodepoint(text, i, n)
      word += (cp and maxEm(cp, mono) or EM.symbol) * unit
    end
    if lines >= cap or (placed()) >= cap then
      return cap
    end
  end
  if word > 0 or not started then
    lines = placed()
  end
  return math.min(lines, cap)
end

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
