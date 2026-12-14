--!nonstrict
-- What the bar capsule shows (boards 2 and 9), derived from state "link". The bar re-renders
-- only when M.signature changes; ages are in the model, so the one bar timer (once a minute,
-- only while someone waits) re-renders exactly when an age label or a loudness step moves.
--
-- model = {
--   look      "live" | "closed" (window closed or bridge missing) | "off" (not running, or a
--             snapshot version this plugin can't read)
--   status    link.status
--   mark      "solid" | "window" | "outline" | nil (nil: the waiting chip takes its place)
--   chip      { pane, pid, glyph?, tag, age, step } the waiter the chip names
--   waiters   every waiting agent, longest first: { pane, pid, glyph?, tag, age, step }
--   plus      waiters besides the named one
--   working, unseen   counts; failed: an unseen item failed (the dot becomes a ×),
--             failedCount: how many
--   hosts     names of every host; hostsOff: remote hosts that are not connected
--   active    the chip or a working or unseen count shows (the solid mark is drawn in text
--             colour instead of quiet)
-- }

local model = require("./model.luau")
local present = require("./present.luau")
local paths = require("./paths.luau")

local M = {}

local tr = noctalia.tr

local function waiterOf(row, nowSec)
  local name = present.parseTitle(row.title, row.sessionName)
  return {
    pane = row.pane,
    pid = row.window and row.window.pid or nil,
    glyph = name.glyph,
    tag = name.tag,
    age = model.age(row.since, nowSec),
    step = present.loudness(row.since, nowSec),
  }
end

-- Waiting agents, longest first (an unknown start counts as longest), else Tern's order.
function M.waiters(rows)
  local list = {}
  for i, r in ipairs(rows or {}) do
    if r.needsYou then
      table.insert(list, { row = r, index = i })
    end
  end
  table.sort(list, function(a, b)
    local x, y = a.row.since, b.row.since
    if x ~= y then
      if x == nil then
        return true
      elseif y == nil then
        return false
      end
      return x < y
    end
    return a.index < b.index
  end)
  local out = {}
  for _, e in ipairs(list) do
    table.insert(out, e.row)
  end
  return out
end

local function hostsOf(link)
  local names, off, seen = {}, {}, {}
  for _, w in ipairs(link.windows or {}) do
    for _, h in ipairs(type(w.hosts) == "table" and w.hosts or {}) do
      if type(h) == "table" and type(h.name) == "string" and not seen[h.name] then
        seen[h.name] = true
        table.insert(names, h.name)
        if h["local"] ~= true and h.state ~= "connected" then
          table.insert(off, h.name)
        end
      end
    end
  end
  return names, off
end

-- cursor: how far scrolling over the chip moved from the longest waiter (0 = longest).
function M.derive(link, nowSec, cursor)
  link = link or model.link()
  nowSec = nowSec or os.time()
  local status = link.status
  local m = {
    look = "live",
    status = status,
    mark = "solid",
    chip = nil,
    waiters = {},
    plus = 0,
    working = 0,
    unseen = 0,
    failed = false,
    failedCount = 0,
    hosts = {},
    hostsOff = {},
    active = false,
  }
  if status == "not_running" or status == "update" or status == nil then
    m.look, m.mark = "off", "outline"
    return m
  end
  local counts = link.counts or model.emptyCounts()
  if status ~= "live" then
    m.look, m.mark = "closed", "window"
    m.working = counts.working or 0
    m.active = m.working > 0
    return m
  end
  local waiting = M.waiters(link.rows)
  for _, r in ipairs(waiting) do
    table.insert(m.waiters, waiterOf(r, nowSec))
  end
  if #m.waiters > 0 then
    local i = ((cursor or 0) % #m.waiters) + 1
    m.chip = m.waiters[i]
    m.mark = nil
    m.plus = #m.waiters - 1
  end
  m.working = counts.working or 0
  m.unseen = counts.unseen or 0
  for _, r in ipairs(link.rows or {}) do
    if present.failed(r) then
      m.failed = true
      m.failedCount += 1
    end
  end
  m.hosts, m.hostsOff = hostsOf(link)
  m.active = m.chip ~= nil or m.working > 0 or m.unseen > 0
  return m
end

function M.signature(m)
  return noctalia.json.encode({
    m.look, m.status, m.mark, m.chip or false, m.plus, m.working, m.unseen, m.failed,
    m.failedCount, m.hosts, m.hostsOff, m.waiters,
  })
end

-- Tooltip rows (key/value, never a message preview): Waiting, Working, Unseen, Hosts.
function M.tooltip(m)
  local rows = {}
  if m.look == "off" then
    rows[1] = { key = tr("app.name"), value = tr(m.status == "update" and "status.update" or "status.not_running") }
    if m.status ~= "update" then
      rows[2] = { key = "", value = tr("tooltip.start_hint") }
    end
    return rows
  end
  if m.look == "closed" then
    rows[1] = { key = tr("app.name"), value = tr("status." .. tostring(m.status)) }
    if m.status == "no_bridge" then
      rows[2] = { key = tr("tooltip.fix"), value = paths.bridgeLinkHint() }
    end
    table.insert(rows, { key = tr("tooltip.working"), value = tostring(m.working) })
    return rows
  end
  if #m.waiters > 0 then
    local names = {}
    for _, w in ipairs(m.waiters) do
      local label = (w.glyph and (w.glyph .. " ") or "") .. w.tag
      table.insert(names, w.age ~= "" and (label .. " " .. w.age) or label)
    end
    table.insert(rows, { key = tr("tooltip.waiting"), value = table.concat(names, " · ") })
  end
  table.insert(rows, { key = tr("tooltip.working"), value = tostring(m.working) })
  if m.unseen > 0 then
    table.insert(rows, {
      key = tr("tooltip.unseen"),
      value = m.failed and tr("tooltip.unseen_failed", { n = m.unseen, failed = m.failedCount }) or tostring(m.unseen),
    })
  end
  if #m.hosts > 0 then
    local names = {}
    local off = {}
    for _, h in ipairs(m.hostsOff) do
      off[h] = true
    end
    for _, h in ipairs(m.hosts) do
      table.insert(names, off[h] and tr("tooltip.host_off", { host = h }) or h)
    end
    table.insert(rows, { key = tr("tooltip.hosts"), value = table.concat(names, " · ") })
  end
  return rows
end

return M
