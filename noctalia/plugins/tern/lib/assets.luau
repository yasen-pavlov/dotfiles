--!nonstrict
-- The mark and the state shapes (board 8): assets/<name>-<px>.svg draw in `currentColor` at
-- their final pixel size. ui.image has no tint, so each colour in use gets a copy with the
-- colour written in, in the plugin's data directory. A copy's name starts with the palette
-- generation (a hash of the palette's roles) and carries its colour, so a palette change makes
-- new files instead of fighting the image cache. While Noctalia runs no copy is deleted (an
-- entry may still draw a path it resolved before the change); the service clears the other
-- generations when it starts (M.clearOtherGenerations). A copy counts only when writeFile
-- succeeded and returned true, or an existing file has exactly the expected content; otherwise
-- the file is deleted, the uncoloured asset is drawn instead and the write is tried again on
-- the next render.
--
-- Shapes: diamond (waiting), arc (working, static) and spin0..3 (spinner frames), dot
-- (unseen), ring (idle), cross (failed), square (exited), prompt (running shell), slash (host
-- disconnected), pause (interrupt), mark / mark-outline (not running) / mark-window (closed).

local theme = require("./theme.luau")

local M = {}

local PALETTE_CHECK_MS = 1000

local genDir = nil
local templates = {}
local made = {} -- "<generation>-<name>-<hex>" -> path, written copies only
local generation = nil
local checkedAt = -math.huge

local function dir()
  if genDir == nil then
    local base = noctalia.pluginDataDir()
    if base == nil then
      return nil
    end
    genDir = base .. "/shapes"
    noctalia.mkdirAll(genDir)
  end
  return genDir
end

-- djb2 over the palette's roles, as 8 hex digits.
local function hash(text)
  local h = 5381
  for i = 1, #text do
    h = (h * 33 + string.byte(text, i)) % 4294967296
  end
  return string.format("%08x", h)
end

local function paletteHash()
  local c = theme.colors()
  return hash(table.concat({
    c.surface, c.primary, c.onPrimary, c.waitingFg, c.working, c.unseen, c.failed, c.quiet, c.text, c.strong,
  }, ","))
end

-- The current palette generation, checked at most once a second.
local function currentGeneration()
  local now = noctalia.nowMs()
  if generation ~= nil and now - checkedAt < PALETTE_CHECK_MS then
    return generation
  end
  checkedAt = now
  local g = paletteHash()
  if g ~= generation then
    generation = g
    made = {}
  end
  return generation
end

-- Delete every coloured copy that is not of the current palette. Only the service calls this,
-- once, when it starts: no entry has drawn an older generation's path in this run yet.
function M.clearOtherGenerations()
  local d = dir()
  if d == nil then
    return
  end
  local g = paletteHash()
  for _, name in ipairs(noctalia.listDir(d) or {}) do
    if string.sub(name, 1, #g + 1) ~= g .. "-" and string.match(name, "%.svg$") then
      pcall(noctalia.removeFile, d .. "/" .. name)
    end
  end
end

local function uncoloured(name)
  local plugin = noctalia.pluginDir()
  return plugin and (plugin .. "/assets/" .. name .. ".svg") or nil
end

-- Path of `name` (e.g. "diamond-9") drawn in `color` ("#RRGGBB"); the uncoloured asset when
-- the copy can't be written.
function M.shape(name, color)
  local d = dir()
  if d == nil then
    return uncoloured(name)
  end
  local key = currentGeneration() .. "-" .. name .. "-" .. string.gsub(color or "#000000", "#", "")
  local path = made[key]
  if path ~= nil then
    return path
  end
  local template = templates[name]
  if template == nil then
    template = noctalia.readFile("assets/" .. name .. ".svg")
    if template == nil then
      return nil
    end
    templates[name] = template
  end
  path = d .. "/" .. key .. ".svg"
  -- An existing copy counts only with exactly the content this run would write.
  local text = (string.gsub(template, "currentColor", color))
  if noctalia.fileInfo(path) == nil or noctalia.readFile(path) ~= text then
    local ok, written = pcall(noctalia.writeFile, path, text)
    if not ok or written ~= true then
      pcall(noctalia.removeFile, path)
      return uncoloured(name)
    end
  end
  made[key] = path
  return path
end

-- A ui.image of a shape at its final pixel size (`px` must be the size in its file name).
function M.image(name, px, color, props)
  local p = props or {}
  p.path = M.shape(name .. "-" .. px, color)
  p.width = theme.px(px)
  p.height = theme.px(px)
  return ui.image(p)
end

return M
