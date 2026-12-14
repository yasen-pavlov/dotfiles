--!nonstrict
-- The panel's structure (boards 3 and 4), independent of how it is drawn: the "Needs you"
-- band, then sessions in Tern's order with their rows; idle agents already seen fold into
-- "N quiet"; past CROWDED rows (every agent and shown shell, before folding) the panel
-- collapses sessions to shape counts and merges
-- neighbouring all-quiet sessions into one line.

local model = require("./model.luau")
local barmodel = require("./barmodel.luau")
local present = require("./present.luau")

local M = {}

-- The group id of panes without a session (parked panes).
M.PARKED = "parked"

-- The id of the group a row is listed in: its session, or M.PARKED without one.
function M.groupId(row)
  if row.session ~= nil then
    return row.session
  end
  return M.PARKED
end

M.CROWDED = 16

-- An idle agent the user has seen: folded into its session's "N quiet".
function M.isQuiet(row)
  return row.class == "agent" and row.state == "idle" and not row.unseen
end

-- Kept in a collapsed session (crowded mode): unseen, failed or exited items.
local function keepsWhenCollapsed(row)
  return row.unseen or row.state == "exited" or present.failed(row)
end

local function lower(s)
  return string.lower(s or "")
end

-- Case-insensitive match of every word of `filter` against tag, title, session and host.
function M.matches(row, filter)
  if filter == nil or filter == "" then
    return true
  end
  local name = present.parseTitle(row.title, row.sessionName)
  local hay = lower(table.concat({ name.tag or "", name.title or "", row.sessionName or "", row.hostName or "", row.tabTitle or "" }, " "))
  for word in string.gmatch(lower(filter), "%S+") do
    if not string.find(hay, word, 1, true) then
      return false
    end
  end
  return true
end

-- opts: { filter, unfolded = { [sessionId] = true }, expanded = { [sessionId] = true } }
-- Returns {
--   band      waiting rows, longest first
--   entries   in Tern's order: { kind = "session", group } | { kind = "merged", groups, quiet }
--             group = { id, name, host?, rows, quiet, waiting, collapsed, counts = {working,
--             unseen, failed, quiet} }
--   crowded, empty, allQuiet, agents, sessions (counts for the header)
-- }
function M.build(link, opts)
  opts = opts or {}
  local rows = link.rows or {}
  local filter = opts.filter
  local unfolded = opts.unfolded or {}
  local expanded = opts.expanded or {}

  local band = {}
  local waiting = {}
  for _, r in ipairs(barmodel.waiters(rows)) do
    waiting[r.pane] = true
    if M.matches(r, filter) then
      table.insert(band, r)
    end
  end

  local groups, order = {}, {}
  local function groupFor(id, name, host)
    local g = groups[id]
    if g == nil then
      g = {
        id = id, name = name or "", host = host, rows = {}, quiet = {}, waiting = false, collapsed = false,
        parked = id == M.PARKED,
        counts = { working = 0, unseen = 0, failed = 0, quiet = 0 },
      }
      groups[id] = g
      table.insert(order, g)
    end
    return g
  end
  -- Session order from the snapshots (degraded rows carry their own session ids).
  for _, s in ipairs(model.sessions(link)) do
    local host = nil
    for _, w in ipairs(link.windows or {}) do
      for _, h in ipairs(type(w.hosts) == "table" and w.hosts or {}) do
        if type(h) == "table" and h.id == s.host and h["local"] ~= true then
          host = h.name
        end
      end
    end
    groupFor(s.id, s.name, host)
  end

  local agents, live = 0, 0
  for _, r in ipairs(rows) do
    if r.class == "agent" or r.degraded then
      agents += 1
    end
    -- Panes without a session (parked) share one group under "Parked", after the sessions.
    local id = M.groupId(r)
    local g = id ~= M.PARKED and groupFor(id, r.sessionName, (not r.hostLocal) and r.hostName or nil)
      or groupFor(M.PARKED, noctalia.tr("panel.parked"), nil)
    if waiting[r.pane] then
      g.waiting = true
    elseif M.matches(r, filter) then
      if M.isQuiet(r) or (r.degraded and not r.working) then
        table.insert(g.quiet, r)
        g.counts.quiet += 1
      else
        table.insert(g.rows, r)
        live += 1
        if r.working then
          g.counts.working += 1
        end
        if r.unseen then
          g.counts.unseen += 1
        end
        if present.failed(r) then
          g.counts.failed += 1
        end
      end
    end
  end

  -- Past CROWDED rows in all (quiet agents included) sessions collapse (board 4 A).
  local crowded = #rows > M.CROWDED
  local entries = {}
  local quietTotal = 0
  for _, g in ipairs(order) do
    quietTotal += #g.quiet
    local has = #g.rows > 0 or #g.quiet > 0 or g.waiting
    if has then
      if crowded then
        g.collapsed = not expanded[g.id]
        if g.collapsed then
          local kept = {}
          for _, r in ipairs(g.rows) do
            if keepsWhenCollapsed(r) then
              table.insert(kept, r)
            end
          end
          g.shown = kept
        else
          g.shown = g.rows
        end
      else
        g.shown = g.rows
      end
      g.showQuiet = unfolded[g.id] == true
      local allQuiet = #g.rows == 0 and not g.waiting
      local prev = entries[#entries]
      if crowded and allQuiet and not g.showQuiet and prev ~= nil and prev.kind == "merged" then
        table.insert(prev.groups, g)
        prev.quiet += #g.quiet
      elseif crowded and allQuiet and not g.showQuiet then
        table.insert(entries, { kind = "merged", groups = { g }, quiet = #g.quiet })
      else
        table.insert(entries, { kind = "session", group = g })
      end
    end
  end
  -- A merged line of one session is just that session.
  for i, e in ipairs(entries) do
    if e.kind == "merged" and #e.groups == 1 then
      entries[i] = { kind = "session", group = e.groups[1] }
    end
  end

  local sessions = 0
  for _, g in ipairs(order) do
    if #g.rows > 0 or #g.quiet > 0 or g.waiting then
      sessions += 1
    end
  end

  return {
    band = band,
    entries = entries,
    crowded = crowded,
    empty = #rows == 0,
    allQuiet = #rows > 0 and #band == 0 and live == 0 and not filter,
    agents = agents,
    sessions = sessions,
    quiet = quietTotal,
  }
end

-- The folder a new agent in `session` starts in: the given row's folder when it is in that
-- session, else the folder of the session's first pane (in tab order).
function M.sessionFolder(link, session, row)
  if row ~= nil and row.session == session and type(row.cwd) == "string" and row.cwd ~= "" then
    return row.cwd
  end
  for _, item in ipairs(model.launcherItems(link)) do
    if item.session == session and type(item.cwd) == "string" and item.cwd ~= "" then
      return item.cwd
    end
  end
  return nil
end

return M
