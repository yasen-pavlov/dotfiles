--!nonstrict
-- The plugin's view of Tern, derived from the bridge's snapshots (contract rules). The service
-- computes rows and counts with these functions and publishes them as state "link"; views read
-- that state through M.link() and format with M.age / M.statusKey. Nothing here reads files.
--
-- state "link":
--   status    "live" | "no_bridge" | "no_window" | "not_running" | "update"
--   windows   live only: one per Tern window { pid, key, cmd, seq, at, focused, hosts,
--             sessions, tabs, panes } (snapshot v1, panes unfiltered: the launcher's source)
--   rows      live: M.rows; no_bridge / no_window: M.degradedRows (title, folder, working)
--   counts    { need, working, unseen, rows, agents }      longest  the longest waiting row
--   degraded  rows came from `tern inspect` (no states, no commands)
--   results   command id -> { ok, error?, pane?, lines? } as the bridge reported them
--   command   the `command` setting, expanded             at  noctalia.nowMs() of the publish

local M = {}

local tr = noctalia.tr

M.SHELL_ROW_AFTER_S = 5

function M.link()
  local link = noctalia.state.get("link")
  if type(link) ~= "table" then
    return { status = "not_running", rows = {}, counts = M.emptyCounts(), windows = {}, results = {} }
  end
  return link
end

function M.isLive(link)
  return type(link) == "table" and link.status == "live"
end

-- Translation key for a status line ("status.no_window", …).
function M.statusKey(status)
  return "status." .. tostring(status or "not_running")
end

function M.emptyCounts()
  return { need = 0, working = 0, unseen = 0, rows = 0, agents = 0 }
end

local function num(v)
  if type(v) == "number" then
    return v
  end
  return nil
end

local function str(v)
  if type(v) == "string" then
    return v
  end
  return nil
end

local function index(list, field)
  local out = {}
  for _, item in ipairs(type(list) == "table" and list or {}) do
    if type(item) == "table" and item[field] ~= nil then
      out[item[field]] = item
    end
  end
  return out
end

-- A pane without a tab (parked) has no session; wherever a session name is shown it says
-- "parked" instead.
local function parkedName()
  return noctalia.tr("model.parked")
end

-- One row per pane the bar shows, in Tern's order (windows, sessions, tabs, panes):
--   every agent; a shell whose command has run longer than 5 s; a shell or exited program
--   that Tern flags (alert). A pane is listed once even when two windows report it.
function M.rows(windows, nowSec)
  local rows = {}
  local seen = {}
  for _, w in ipairs(windows or {}) do
    local sessions = index(w.sessions, "id")
    local tabs = index(w.tabs, "id")
    local hosts = index(w.hosts, "id")
    for _, p in ipairs(type(w.panes) == "table" and w.panes or {}) do
      if type(p) == "table" and p.pane ~= nil and not seen[p.pane] then
        local agent = type(p.agent) == "table" and p.agent or nil
        local running = type(p.running) == "table" and p.running or nil
        local last = type(p.last) == "table" and p.last or nil
        local exited = num(p.exited)
        local alert = p.alert == true
        local class, state, since = nil, nil, nil
        if agent ~= nil then
          class, state, since = "agent", str(agent.state) or "idle", num(agent.since)
        elseif p.kind == "terminal" or p.kind == "agent" then
          local runningFor = running and num(running.since) and (nowSec - running.since) or nil
          if exited ~= nil and alert then
            class, state = "exited", "exited"
          elseif alert then
            class, state, since = "shell", running and "running" or "alert", running and num(running.since) or nil
          elseif exited == nil and runningFor ~= nil and runningFor > M.SHELL_ROW_AFTER_S then
            class, state, since = "shell", "running", num(running.since)
          end
        end
        if class ~= nil then
          seen[p.pane] = true
          local tab = p.tab ~= nil and tabs[p.tab] or nil
          local sessionId = tab and tab.session or nil
          local session = sessionId ~= nil and sessions[sessionId] or nil
          local host = session and session.host ~= nil and hosts[session.host] or nil
          table.insert(rows, {
            pane = p.pane,
            window = { pid = w.pid, key = w.key },
            tab = p.tab,
            tabTitle = tab and (str(tab.name) or str(tab.title)) or nil,
            tabPosition = tab and num(tab.position) or nil,
            session = sessionId,
            sessionName = session and str(session.name) or (tab == nil and parkedName() or nil),
            sessionCurrent = session and session.current == true or false,
            host = session and session.host or nil,
            hostName = host and str(host.name) or nil,
            hostLocal = host == nil or host["local"] == true,
            class = class,
            state = state,
            since = since,
            title = str(p.title) or "",
            cwd = str(p.cwd),
            program = str(p.program),
            model = agent and str(agent.model) or nil,
            command = agent and str(agent.command) or nil,
            lastMessage = agent and str(agent.last_message) or nil,
            line = (running and str(running.line)) or (last and str(last.line)) or nil,
            status = exited or (last and num(last.status)) or nil,
            alert = alert,
            needsYou = class == "agent" and state == "waiting_input",
            working = class == "agent" and state == "working",
            -- unseen: an idle agent or an exit (an exited agent too) that Tern flags
            unseen = alert and (class ~= "agent" or state == "idle" or state == "exited"),
            focused = w.focused ~= nil and w.focused == p.pane,
            parked = p.parked == true,
            floating = p.floating == true,
            degraded = false,
          })
        end
      end
    end
  end
  return rows
end

-- Rows while no bridge publishes, from `tern inspect` (lib/inspect.luau): title, folder and
-- whether the pane works; no states, no window to send commands to.
function M.degradedRows(inspectRows)
  local rows = {}
  for _, r in ipairs(inspectRows or {}) do
    table.insert(rows, {
      pane = r.pane,
      session = r.session,
      sessionName = r.sessionName or (r.session == nil and parkedName() or nil),
      class = "pane",
      state = r.working and "working" or nil,
      title = r.title or "",
      cwd = r.cwd,
      working = r.working == true,
      needsYou = false,
      unseen = false,
      alert = false,
      degraded = true,
    })
  end
  return rows
end

-- Bar counts: needs you = agents waiting for input; working = agents working (degraded rows:
-- panes that work); unseen = idle or exited agents Tern flags, plus flagged shells and exits.
function M.counts(rows)
  local c = M.emptyCounts()
  for _, r in ipairs(rows or {}) do
    c.rows += 1
    if r.class == "agent" then
      c.agents += 1
    end
    if r.needsYou then
      c.need += 1
    end
    if r.working then
      c.working += 1
    end
    if r.unseen then
      c.unseen += 1
    end
  end
  return c
end

-- The waiting agent that has waited longest: smallest `since`; unknown `since` (the state
-- predates the bridge) counts as longest. nil when nothing waits.
function M.longestWaiting(rows)
  local best = nil
  for _, r in ipairs(rows or {}) do
    if r.needsYou then
      if best == nil then
        best = r
      elseif best.since ~= nil and (r.since == nil or r.since < best.since) then
        best = r
      end
    end
  end
  return best
end

function M.findRow(link, pane)
  for _, r in ipairs(link and link.rows or {}) do
    if r.pane == pane then
      return r
    end
  end
  return nil
end

-- The window a pane belongs to ({ pid, key, cmd }), or nil.
function M.windowOf(link, pane)
  for _, w in ipairs(link and link.windows or {}) do
    for _, p in ipairs(type(w.panes) == "table" and w.panes or {}) do
      if type(p) == "table" and p.pane == pane then
        return w
      end
    end
  end
  return nil
end

-- The window a session belongs to, or nil.
function M.windowOfSession(link, session)
  for _, w in ipairs(link and link.windows or {}) do
    for _, s in ipairs(type(w.sessions) == "table" and w.sessions or {}) do
      if type(s) == "table" and s.id == session then
        return w
      end
    end
  end
  return nil
end

-- Every pane of every window, for the launcher: { pane, window, session, sessionName, tab,
-- tabTitle, tabPosition, kind, title, cwd, row } (row: the row the bar shows for it, if any).
function M.launcherItems(link)
  local items = {}
  local rowsByPane = {}
  for _, r in ipairs(link and link.rows or {}) do
    rowsByPane[r.pane] = r
  end
  local seen = {}
  for _, w in ipairs(link and link.windows or {}) do
    local sessions = index(w.sessions, "id")
    local tabs = index(w.tabs, "id")
    for _, p in ipairs(type(w.panes) == "table" and w.panes or {}) do
      if type(p) == "table" and p.pane ~= nil and not seen[p.pane] then
        seen[p.pane] = true
        local tab = p.tab ~= nil and tabs[p.tab] or nil
        local session = tab and sessions[tab.session] or nil
        table.insert(items, {
          pane = p.pane,
          window = { pid = w.pid, key = w.key },
          session = tab and tab.session or nil,
          sessionName = session and str(session.name) or (tab == nil and parkedName() or nil),
          tab = p.tab,
          tabTitle = tab and (str(tab.name) or str(tab.title)) or nil,
          tabPosition = tab and num(tab.position) or nil,
          kind = str(p.kind),
          title = str(p.title) or "",
          cwd = str(p.cwd),
          row = rowsByPane[p.pane],
        })
      end
    end
  end
  return items
end

-- Every session of every window: { id, name, host, current, window }.
function M.sessions(link)
  local out = {}
  for _, w in ipairs(link and link.windows or {}) do
    for _, s in ipairs(type(w.sessions) == "table" and w.sessions or {}) do
      if type(s) == "table" then
        table.insert(out, {
          id = s.id,
          name = str(s.name),
          host = s.host,
          current = s.current == true,
          locked = s.locked == true,
          window = { pid = w.pid, key = w.key },
        })
      end
    end
  end
  return out
end

-- "<1m", "4m", "2h", "3d" since `sinceSec` (unix seconds); "" when unknown.
function M.age(sinceSec, nowSec)
  if type(sinceSec) ~= "number" then
    return ""
  end
  local mins = math.floor(math.max(0, (nowSec or os.time()) - sinceSec) / 60)
  if mins < 1 then
    return tr("age.now")
  elseif mins < 60 then
    return tr("age.minutes", { n = mins })
  elseif mins < 24 * 60 then
    return tr("age.hours", { n = math.floor(mins / 60) })
  end
  return tr("age.days", { n = math.floor(mins / 1440) })
end

-- A path for display: "~/…" under $HOME, and past `max` characters (default 60) its middle
-- replaced by "…". Never use the result as a path.
function M.displayPath(path, max)
  local shown = M.tildePath(path)
  max = max or 60
  local ok, len = pcall(utf8.len, shown)
  if not ok or len == nil or len <= max then
    return shown
  end
  local head = math.floor((max - 1) / 3)
  local tail = max - 1 - head
  return string.sub(shown, 1, utf8.offset(shown, head + 1) - 1) .. "…" .. string.sub(shown, utf8.offset(shown, len - tail + 1))
end

-- "~/…" for paths under $HOME.
local home = noctalia.getenv("HOME") or ""
function M.tildePath(path)
  if type(path) ~= "string" then
    return ""
  end
  if home ~= "" and string.sub(path, 1, #home) == home and (#path == #home or string.sub(path, #home + 1, #home + 1) == "/") then
    return "~" .. string.sub(path, #home + 1)
  end
  return path
end

return M
