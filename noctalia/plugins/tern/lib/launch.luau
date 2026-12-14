--!nonstrict
-- The /t launcher's reading of a query (board 6), independent of the launcher API.
--   ""                      waiting agents (with their question), then unseen, then sessions
--   a name                  fuzzy over agent tag, title, session, tab and host; ranked
--                           waiting › unseen › exact tag › session › tab › title words
--   a prompt                three or more words and no name match: "Start an agent in …"
--                           first; otherwise that start result is last, always present
--   "atlas: …" / "@kite …"  target session atlas / a session on host kite; neither: the
--                           session an agent was last started in from the plugin, else the
--                           current session

local model = require("./model.luau")
local barmodel = require("./barmodel.luau")
local present = require("./present.luau")
local panelmodel = require("./panelmodel.luau")

local M = {}

local function lower(s)
  return string.lower(s or "")
end

local function words(text)
  local out = {}
  for w in string.gmatch(text or "", "%S+") do
    table.insert(out, w)
  end
  return out
end

local function sessionByName(sessions, name)
  name = lower(name)
  for _, s in ipairs(sessions) do
    if lower(s.name) == name then
      return s
    end
  end
  return nil
end

local function hostIdByName(link, name)
  name = lower(name)
  for _, w in ipairs(link.windows or {}) do
    for _, h in ipairs(type(w.hosts) == "table" and w.hosts or {}) do
      if type(h) == "table" and lower(h.name) == name then
        return h.id, h.name
      end
    end
  end
  return nil
end

local function hostName(link, id)
  for _, w in ipairs(link.windows or {}) do
    for _, h in ipairs(type(w.hosts) == "table" and w.hosts or {}) do
      if type(h) == "table" and h.id == id then
        return h.name
      end
    end
  end
  return nil
end

-- { session (model.sessions entry), prompt, why = "named" | "host" | "last" | "current" }.
function M.target(link, query)
  local sessions = model.sessions(link)
  local prompt = query
  local session, why = nil, nil
  local name, rest = string.match(query, "^%s*([%w%._%-]+):%s+(.+)$")
  if name ~= nil then
    local s = sessionByName(sessions, name)
    if s ~= nil then
      session, prompt, why = s, rest, "named"
    end
  end
  if session == nil then
    local host, rest2 = string.match(query, "^%s*@([%w%._%-]+)%s+(.+)$")
    if host ~= nil then
      local id = hostIdByName(link, host)
      if id ~= nil then
        for _, s in ipairs(sessions) do
          if s.host == id and (session == nil or s.current) then
            session = s
          end
        end
        if session ~= nil then
          prompt, why = rest2, "host"
        end
      end
    end
  end
  if session == nil then
    local last = noctalia.state.get("lastStartSession")
    for _, s in ipairs(sessions) do
      if s.id == last then
        session, why = s, "last"
      end
    end
  end
  if session == nil then
    for _, s in ipairs(sessions) do
      if s.current and session == nil then
        session, why = s, "current"
      end
    end
    session = session or sessions[1]
    why = why or "current"
  end
  return { session = session, prompt = prompt, why = why, host = session and hostName(link, session.host) or nil }
end

local function fuzzy(query, text)
  if text == nil or text == "" then
    return nil
  end
  return noctalia.fuzzyScore(query, text)
end

-- Every candidate the query can name, scored; `strong` when it is a real name match (a
-- substring of a tag, session, tab or host, or every query word in the title).
function M.candidates(link, query)
  local out = {}
  local q = lower(query)
  local qwords = words(q)
  local waiting = {}
  for _, r in ipairs(barmodel.waiters(link.rows)) do
    waiting[r.pane] = true
  end
  local seenTab = {}
  for _, item in ipairs(model.launcherItems(link)) do
    local row = item.row
    if row ~= nil then
      local name = present.parseTitle(row.title, row.sessionName)
      local best = nil
      for _, field in ipairs(present.parts(name.tag, name.title, row.sessionName, row.tabTitle, row.hostName)) do
        local s = fuzzy(query, field)
        if s ~= nil and (best == nil or s > best) then
          best = s
        end
      end
      if best == nil and #qwords >= 3 then
        -- A prompt-like query: an agent whose title shares two or more of its words is
        -- "something close" (board 6); it ranks after the start result.
        local shared = 0
        for _, w in ipairs(qwords) do
          if #w >= 3 and string.find(lower(name.title), w, 1, true) then
            shared += 1
          end
        end
        if shared >= 2 then
          best = -1000 + shared
        end
      end
      if best ~= nil then
        local strong = false
        for _, field in ipairs(present.parts(name.tag, row.sessionName, row.tabTitle, row.hostName)) do
          if field and string.find(lower(field), q, 1, true) then
            strong = true
          end
        end
        local allWords = #qwords > 0
        for _, w in ipairs(qwords) do
          if not string.find(lower(name.title), w, 1, true) then
            allWords = false
          end
        end
        strong = strong or allWords
        local rank = 0
        if waiting[row.pane] then
          rank = 5
        elseif row.unseen then
          rank = 4
        elseif lower(name.tag) == q then
          rank = 3
        elseif row.sessionName and string.find(lower(row.sessionName), q, 1, true) then
          rank = 2
        elseif row.tabTitle and string.find(lower(row.tabTitle), q, 1, true) then
          rank = 1
        end
        table.insert(out, { kind = "row", row = row, score = best, rank = rank, strong = strong })
      end
    end
    if item.tab ~= nil and not seenTab[item.tab] and item.tabTitle ~= nil then
      seenTab[item.tab] = true
      local s = fuzzy(query, item.tabTitle)
      if s ~= nil then
        table.insert(out, {
          kind = "tab", item = item, score = s, rank = 1,
          strong = string.find(lower(item.tabTitle), q, 1, true) ~= nil,
        })
      end
    end
  end
  for _, s in ipairs(model.sessions(link)) do
    local score = fuzzy(query, s.name)
    if score ~= nil then
      table.insert(out, {
        kind = "session", session = s, score = score, rank = 2,
        strong = string.find(lower(s.name or ""), q, 1, true) ~= nil,
      })
    end
  end
  table.sort(out, function(a, b)
    if a.rank ~= b.rank then
      return a.rank > b.rank
    end
    return a.score > b.score
  end)
  return out
end

-- Reads like a prompt: three or more words and no strong name match.
function M.isPrompt(query, candidates)
  if #words(query) < 3 then
    return false
  end
  for _, c in ipairs(candidates) do
    if c.strong then
      return false
    end
  end
  return true
end

-- Agents and shells per session, and its folder, for session results.
function M.sessionFacts(link, session)
  local agents = 0
  for _, r in ipairs(link.rows or {}) do
    if r.session == session.id and r.class == "agent" then
      agents += 1
    end
  end
  return agents, panelmodel.sessionFolder(link, session.id, nil)
end

return M
