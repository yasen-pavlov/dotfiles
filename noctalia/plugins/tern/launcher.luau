--!nonstrict
-- [[launcher_provider]] /t (board 6): jump to a session, tab or agent by name, act on whoever
-- waits, or start a new agent with the typed text as its first prompt. The query is read by
-- lib/launch.luau; badges are text, with the state shape as a character.

local model = require("./lib/model.luau")
local barmodel = require("./lib/barmodel.luau")
local present = require("./lib/present.luau")
local launch = require("./lib/launch.luau")
local panelmodel = require("./lib/panelmodel.luau")
local commands = require("./lib/commands.luau")

local tr = noctalia.tr

local MAX_RESULTS = 12

local link = model.link()
local lastTarget = nil -- launch.target() of the last query, for activation

noctalia.state.watch("link", function(value)
  link = type(value) == "table" and value or model.link()
end)

local function badgeFor(row)
  local char = present.shapeChar(row) or ""
  local age = model.age(row.since, os.time())
  if age ~= "" then
    return char .. " " .. age
  end
  return char
end

local function rowResult(row, withQuestion)
  local name = present.parseTitle(row.title, row.sessionName)
  local subtitle
  local remote = (not row.hostLocal) and row.hostName or nil
  if row.needsYou and withQuestion and row.lastMessage ~= nil then
    subtitle = tr("launcher.question", { text = row.lastMessage })
    if remote then
      subtitle = subtitle .. " · " .. remote
    end
  elseif row.unseen then
    subtitle = tr(present.failed(row) and "launcher.failed_away" or "launcher.finished", { session = row.sessionName or "" })
  else
    subtitle = table.concat(present.parts(row.model, row.sessionName, remote), " · ")
  end
  return {
    id = "jump:" .. row.pane,
    title = (row.class == "agent" and (name.tag .. " ") or "") .. (row.class == "agent" and name.title or (row.line or row.title or "")),
    subtitle = subtitle,
    glyph = row.class == "agent" and "robot" or "terminal-2",
    badge = badgeFor(row),
  }
end

local function sessionResult(s)
  local agents, folder = launch.sessionFacts(link, s)
  return {
    id = "session:" .. tostring(s.id),
    title = s.name or "",
    subtitle = table.concat(present.parts(
      tr("launcher.session"),
      present.plural("launcher.agents", agents, { n = agents }),
      folder and model.displayPath(folder) or nil
    ), " · "),
    glyph = "app-window",
    badge = tr("launcher.session_kind"),
  }
end

local function tabResult(item)
  return {
    id = "jump:" .. item.pane,
    title = item.tabTitle or item.title,
    subtitle = tr("launcher.tab", { position = tostring(item.tabPosition or "?"), session = item.sessionName or "" }),
    glyph = "layout-sidebar",
    badge = tr("launcher.tab_kind"),
  }
end

local function startResult(target, query)
  local s = target.session
  local sub = target.why == "last" and "launcher.start_sub" or "launcher.start_sub_current"
  if target.prompt == nil or target.prompt == "" then
    return {
      id = "start",
      title = tr("launcher.new_in", { session = s.name or "" }),
      subtitle = tr("launcher.new_sub", { host = target.host or "" }),
      glyph = "plus",
      badge = tr("launcher.new_badge"),
    }
  end
  return {
    id = "start",
    title = tr("launcher.start_in", { session = s.name or "", prompt = target.prompt }),
    subtitle = tr(sub, { session = s.name or "", host = target.host or "" }),
    glyph = "plus",
    badge = tr("launcher.start_badge"),
  }
end

-- Without a live Tern every result says what is wrong and does the status's action.
local function notLive(results)
  local note = tr(present.statusInfo(link.status).launcher)
  for _, r in ipairs(results) do
    r.subtitle = note
    r.id = "status"
  end
  if #results == 0 then
    table.insert(results, { id = "status", title = tr("app.name"), subtitle = note, glyph = "terminal-2" })
  end
  return results
end

-- The status's action, for the status as it is now (it may have changed since the query).
local function statusAction()
  local action = present.statusInfo(model.link().status).action
  if action == "start" then
    commands.startTern()
  elseif action == "panel" then
    noctalia.togglePanel("muty/tern:panel")
  end
end

function onQuery(text)
  local query = noctalia.string.trim(text or "")
  local results = {}
  if not model.isLive(link) then
    for _, r in ipairs(link.rows or {}) do
      table.insert(results, { title = r.title, glyph = "terminal-2" })
    end
    launcher.setResults(text, notLive(results))
    return
  end
  if query == "" then
    lastTarget = nil
    for _, r in ipairs(barmodel.waiters(link.rows)) do
      table.insert(results, rowResult(r, true))
    end
    for _, r in ipairs(link.rows or {}) do
      if r.unseen and not r.needsYou then
        table.insert(results, rowResult(r, false))
      end
    end
    for _, s in ipairs(model.sessions(link)) do
      table.insert(results, sessionResult(s))
    end
  else
    local target = launch.target(link, query)
    lastTarget = target
    local aimed = target.why == "named" or target.why == "host"
    local candidates = launch.candidates(link, aimed and target.prompt or query)
    local prompt = aimed or launch.isPrompt(query, candidates)
    if prompt and target.session ~= nil then
      table.insert(results, startResult(target, query))
      table.insert(results, {
        id = "other",
        title = tr("launcher.other"),
        subtitle = tr("launcher.other_sub"),
        glyph = "plus",
        badge = tr("launcher.other_badge"),
      })
    end
    for _, c in ipairs(candidates) do
      if #results >= MAX_RESULTS then
        break
      end
      if c.kind == "row" then
        table.insert(results, rowResult(c.row, true))
      elseif c.kind == "session" then
        table.insert(results, sessionResult(c.session))
      elseif c.kind == "tab" then
        table.insert(results, tabResult(c.item))
      end
    end
    if not prompt and target.session ~= nil then
      -- A name query: the start result is last, always present; it names the matched session.
      for _, c in ipairs(candidates) do
        if c.kind == "session" and c.strong then
          target = { session = c.session, prompt = nil, why = "named", host = target.host }
          lastTarget = target
          break
        end
      end
      if target.why ~= "named" then
        target.prompt = query
      end
      table.insert(results, startResult(target, query))
    end
  end
  for i, r in ipairs(results) do
    r.score = 1000 - i
  end
  launcher.setResults(text, results)
end

local function startFromTarget(target)
  local s = target.session
  if s == nil then
    return
  end
  local cwd = panelmodel.sessionFolder(link, s.id, nil)
  if cwd == nil then
    return
  end
  local prompt = target.prompt
  if prompt ~= nil and not string.match(prompt, "%S") then
    prompt = nil
  end
  commands.start(cwd, prompt, s.id, function(outcome)
    if outcome.ok and outcome.pane ~= nil then
      commands.focus(outcome.pane)
    end
  end)
end

function onActivate(id)
  if id == "status" or not model.isLive(model.link()) then
    statusAction()
    return
  end
  local pane = tonumber(string.match(id or "", "^jump:(%d+)$"))
  if pane ~= nil then
    commands.focus(pane)
    return
  end
  local session = string.match(id or "", "^session:(.+)$")
  if session ~= nil then
    commands.switch(tonumber(session) or session)
    return
  end
  if id == "start" and lastTarget ~= nil then
    startFromTarget(lastTarget)
  elseif id == "other" then
    noctalia.state.set("panel.intent", {
      form = true, prompt = lastTarget and lastTarget.prompt or nil, at = noctalia.nowMs(),
      session = lastTarget and lastTarget.session and lastTarget.session.id or nil,
    })
    noctalia.togglePanel("muty/tern:panel")
  end
end
