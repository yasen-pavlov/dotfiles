--!nonstrict
-- `<command> inspect --json`: what the plugin sees of Tern while no bridge publishes. Only the
-- service runs it, every 3 s and only while the link is not live.

local paths = require("./paths.luau")

local M = {}

local TIMEOUT_MS = 2500

local function str(v)
  if type(v) == "string" and v ~= "" then
    return v
  end
  return nil
end

local function basename(path)
  if type(path) ~= "string" then
    return nil
  end
  return string.match(path, "([^/]+)/*$")
end

-- The daemon's answer as { daemon, window, rows }. daemon: the daemon answered. window: a
-- client of kind "window" is attached. rows: panes that run an agent block's command, carry
-- an omp session, or report work; each { pane, session, sessionName, title, cwd, working }.
function M.parse(text)
  local ok, value = pcall(noctalia.json.decode, text or "")
  if not ok or type(value) ~= "table" or type(value.panes) ~= "table" then
    return { daemon = false, window = false, rows = {} }
  end
  local window = false
  for _, c in ipairs(value.clients or {}) do
    if type(c) == "table" and c.kind == "window" then
      window = true
    end
  end
  -- Block facts by pane id: the session it is in, its title and its agent command.
  local blocks = {}
  local order = {}
  for _, s in ipairs(value.sessions or {}) do
    for _, tab in ipairs(type(s) == "table" and s.tabs or {}) do
      for _, b in ipairs(type(tab) == "table" and tab.blocks or {}) do
        if type(b) == "table" and b.id ~= nil then
          blocks[b.id] = { session = s.id, sessionName = s.name, title = str(b.title), command = str(b.command) }
          table.insert(order, b.id)
        end
      end
    end
  end
  local panes = {}
  for _, p in ipairs(value.panes) do
    if type(p) == "table" and p.pane ~= nil then
      panes[p.pane] = p
      if blocks[p.pane] == nil then
        blocks[p.pane] = {}
        table.insert(order, p.pane)
      end
    end
  end
  local rows = {}
  for _, id in ipairs(order) do
    local p = panes[id]
    local b = blocks[id]
    if p ~= nil then
      local working = p.working == true
      if working or b.command ~= nil or str(p.omp_session_file) ~= nil then
        table.insert(rows, {
          pane = id,
          session = b.session,
          sessionName = b.sessionName,
          title = str(p.title) or b.title or b.command or basename(p.cwd) or "",
          cwd = str(p.cwd),
          working = working,
        })
      end
    end
  end
  return { daemon = true, window = window, rows = rows }
end

-- onDone(result) once `inspect` ended (see parse). Returns false when nothing was started.
function M.run(onDone)
  return noctalia.runAsync({ paths.command(), "inspect", "--json" }, function(result)
    if result == nil or result.exitCode ~= 0 then
      onDone({ daemon = false, window = false, rows = {} })
      return
    end
    onDone(M.parse(result.stdout))
  end, TIMEOUT_MS)
end

return M
