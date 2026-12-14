--!nonstrict
-- How a row is named and marked on every surface (boards 2, 3, 6, 9): title parsing, the
-- short model name, the loudness step of a wait, the state shape and its colour.

local M = {}

-- Text as one line, the way the panel and sheet draw an agent's question and estimate its
-- height: every run of whitespace (ASCII space, tab, CR, LF, VT, FF, and U+00A0, U+2028,
-- U+2029) becomes one space, both ends trimmed; "" for anything not a string.
function M.oneLine(text)
  if type(text) ~= "string" then
    return ""
  end
  local s = string.gsub(text, "\194\160", " ")
  s = string.gsub(s, "\226\128[\168\169]", " ")
  s = string.gsub(s, "%s+", " ")
  s = string.gsub(s, "^ ", "")
  s = string.gsub(s, " $", "")
  return s
end

local function isPrivateUse(cp)
  return (cp >= 0xE000 and cp <= 0xF8FF) or (cp >= 0xF0000 and cp <= 0x10FFFD)
end

-- Board 9: ^(\p{Co})\s+([A-Z0-9][A-Z0-9-]*):\s+(.+)$ -> glyph, tag, title. Without a match
-- (a pane the user named) there is no glyph (views draw the mark) and the tag is the session
-- name in capitals. Returns { glyph?, tag, title }.
function M.parseTitle(title, sessionName)
  title = type(title) == "string" and title or ""
  local ok, first = pcall(utf8.codepoint, title, 1)
  if ok and first ~= nil and isPrivateUse(first) then
    local rest = string.sub(title, utf8.offset(title, 2))
    local tag, text = string.match(rest, "^%s+([A-Z0-9][A-Z0-9%-]*):%s+(.+)$")
    if tag ~= nil then
      return { glyph = utf8.char(first), tag = tag, title = text }
    end
  end
  return { glyph = nil, tag = string.upper(sessionName or ""), title = title }
end

-- "Fable 5.2" -> "Fable", "GPT-6.1 Sol" -> "Sol": the last word that starts with a letter.
function M.shortModel(model)
  if type(model) ~= "string" then
    return nil
  end
  local words = string.split(model, " ")
  for i = #words, 1, -1 do
    if string.match(words[i], "^%a") then
      return words[i]
    end
  end
  return words[#words]
end

M.LOUD_TINT_S = 5 * 60
M.LOUD_SOLID_S = 15 * 60

-- Loudness of a wait (board 2): "outline" under 5 min, "tint" 5-14 min, "solid" from 15 min.
-- A wait whose start is unknown (it predates the bridge) is "tint" and shows no age.
function M.loudness(since, nowSec)
  if type(since) ~= "number" then
    return "tint"
  end
  local age = (nowSec or os.time()) - since
  if age >= M.LOUD_SOLID_S then
    return "solid"
  elseif age >= M.LOUD_TINT_S then
    return "tint"
  end
  return "outline"
end

-- An unseen item that failed (board 9): a shell or program whose exit status is not 0, or an
-- agent that exited.
function M.failed(row)
  if not row.unseen then
    return false
  end
  if row.class == "agent" then
    return row.state == "exited"
  end
  return type(row.status) == "number" and row.status ~= 0
end

-- The state shape of a row and its colour token (lib/theme.luau):
--   waiting diamond · working arc · unseen dot · idle ring · exited square · failed cross ·
--   running shell prompt.
function M.shape(row)
  if row.degraded then
    return row.working and "arc" or "ring", row.working and "working" or "quiet"
  end
  if M.failed(row) then
    return "cross", "failed"
  end
  if row.class == "agent" then
    if row.state == "waiting_input" then
      return "diamond", "waitingFg"
    elseif row.state == "working" then
      return "arc", "working"
    elseif row.state == "exited" then
      return "square", "quiet"
    elseif row.unseen then
      return "dot", "unseen"
    end
    return "ring", "quiet"
  end
  if row.unseen then
    return "dot", "unseen"
  end
  return "prompt", "working"
end

-- The physical key behind a chord, to match a key's release to its press: modifiers dropped,
-- case folded, and the Bulgarian phonetic keysyms of x folded onto x.
local PHYSICAL = { cyrillic_softsign = "x", u045d = "x" }
function M.physicalKey(chord)
  local key = string.lower(string.match(tostring(chord), "([^+]+)$") or "")
  return PHYSICAL[key] or key
end

-- Whether a chord types text into a focused input: a letter or digit (with or without Shift),
-- slash, space, or a Bulgarian keysym. Ctrl and Alt chords, arrows, Tab and Enter are not.
function M.isTextKey(chord)
  chord = tostring(chord)
  if string.find(chord, "Ctrl+", 1, true) or string.find(chord, "Alt+", 1, true) then
    return false
  end
  local key = M.physicalKey(chord)
  return #key == 1 or key == "slash" or key == "space" or string.sub(key, 1, 9) == "cyrillic_"
    or string.match(key, "^u%x%x%x%x$") ~= nil
end

-- What a question about a row was asked about: if any of these change before it is confirmed,
-- the question is void. Class, state (agent state; running / alert / exited for a shell), the
-- start of that state or run, the command line, the flag and the exit status.
function M.identity(row)
  return table.concat({
    row.class or "",
    row.state or "",
    tostring(row.since),
    row.line or "",
    tostring(row.alert),
    tostring(row.status),
  }, "|")
end

-- The parts that are non-empty strings, in order. A nil part is skipped (ipairs over a table
-- literal would stop at it).
function M.parts(...)
  local out = {}
  for i = 1, select("#", ...) do
    local part = select(i, ...)
    if type(part) == "string" and part ~= "" then
      table.insert(out, part)
    end
  end
  return out
end

-- tr(key) for n other than 1, tr(key .. "_one") for 1.
function M.plural(key, n, subst)
  return noctalia.tr(n == 1 and (key .. "_one") or key, subst)
end

-- Every status other than "live": the sheet's and the launcher's message and what activating
-- them does: "start" starts Tern (a new window when the daemon runs), "panel" opens the panel
-- (it shows the fix), nil does nothing.
M.STATUS = {
  not_running = { sheet = "sheet.off", launcher = "launcher.off", action = "start" },
  no_window = { sheet = "sheet.closed", launcher = "launcher.closed", action = "start" },
  no_bridge = { sheet = "sheet.no_bridge", launcher = "launcher.no_bridge", action = "panel" },
  update = { sheet = "sheet.update", launcher = "launcher.update", action = "panel" },
}

function M.statusInfo(status)
  return M.STATUS[status] or M.STATUS.not_running
end

-- The shape as one character, for text-only places (launcher badges, board 6).
local CHARS = { diamond = "◆", arc = "◠", dot = "●", ring = "○", square = "■", cross = "×", prompt = "›" }
function M.shapeChar(row)
  return CHARS[(M.shape(row))]
end

return M
