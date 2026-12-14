--!nonstrict
-- Commands to Tern (contract "Commands v1"): one JSON line appended to the target window's
-- command file by an argv call, so user text (a prompt, a reply) is an argument and never part
-- of a shell string. The bridge reports each outcome in its snapshot's `results`; the service
-- collects them into state "link".results, and M.poll() hands them to the callbacks here.
--
-- Any entry can send; each entry's runtime tracks its own pending commands.

local model = require("./model.luau")
local paths = require("./paths.luau")

local M = {}

M.TIMEOUT_MS = 10000

-- Appends $1 as one line to $2, and only to an existing command file: a window that went away
-- must not get a stray file created for it.
local APPEND_SH = '[ -f "$2" ] && printf \'%s\\n\' "$1" >> "$2"'

-- Commands after which the Tern window is brought to the front. `start` does not raise: a
-- caller that jumps to the new agent focuses it once it exists, which raises.
local RAISES = { focus = true, switch = true }

local counter = 0
-- Ids must not collide between entries (each has its own runtime and counter) or across
-- restarts (the bridge keeps the last results): start time, a table address and a random part.
local prefix = string.format(
  "n%x%s%04x",
  math.floor(noctalia.nowMs()) % 0xFFFFFFFF,
  string.match(tostring({}), "(%x%x%x%x)$") or "",
  math.random(0, 0xFFFF)
)
local pending = {} -- id -> { cmd, sentAt, onDone }
local watching = false

local function finish(id, outcome)
  local p = pending[id]
  if p == nil then
    return
  end
  pending[id] = nil
  if p.onDone then
    p.onDone(outcome)
  end
end

-- Resolve pending commands from state "link" and time out the ones Tern never answered.
-- Views call it from their own tick; it also runs on every change of "link".
function M.poll(link)
  link = link or model.link()
  local results = type(link.results) == "table" and link.results or {}
  local now = noctalia.nowMs()
  for id, p in pairs(pending) do
    local r = results[id]
    if type(r) == "table" then
      finish(id, { ok = r.ok == true, error = r.error, pane = r.pane, lines = r.lines, linesDropped = r.linesDropped })
    elseif now - p.sentAt > M.TIMEOUT_MS then
      finish(id, { ok = false, error = noctalia.tr("error.timeout") })
    end
  end
end

local function watch()
  if watching then
    return
  end
  watching = true
  noctalia.state.watch("link", function(value)
    if type(value) == "table" then
      M.poll(value)
    end
  end)
  -- The service beats "commands.tick" on its 2-3 s tick while any entry has a deadline
  -- announced in "commands.deadline", and once more on the first tick after it (however late),
  -- so every pending command here gets its outcome even when nothing else changes.
  noctalia.state.watch("commands.tick", function()
    M.poll()
  end)
end

local function announceDeadline(at)
  local current = tonumber(noctalia.state.get("commands.deadline"))
  if current == nil or current < at then
    noctalia.state.set("commands.deadline", at)
  end
end

-- Bring the Tern window with this pid to the front (Hyprland). Without hyprctl the command
-- still ran; the window just isn't raised.
function M.raise(pid)
  if type(pid) ~= "number" or noctalia.getenv("HYPRLAND_INSTANCE_SIGNATURE") == nil or not noctalia.commandExists("hyprctl") then
    return false
  end
  return noctalia.runAsync({
    "hyprctl",
    "dispatch",
    string.format("hl.dsp.focus({ window = 'pid:%d' })", pid),
  }, function() end, 3000)
end

-- The window a command goes to: the one holding `fields.pane` or `fields.session`, else the
-- first window (the oldest main one). An unknown pane or session goes to the first window too,
-- so Tern itself reports what is wrong.
local function targetWindow(link, fields)
  local w = nil
  if fields.pane ~= nil then
    w = model.windowOf(link, fields.pane)
  elseif fields.session ~= nil then
    w = model.windowOfSession(link, fields.session)
  end
  return w or (link.windows and link.windows[1]) or nil
end

local function nextId()
  counter += 1
  return prefix .. "-" .. counter
end

-- Appends one command to `window`'s file; onDone(outcome) once Tern answered or timed out.
local function sendTo(window, cmd, fields, onDone)
  local id = nextId()
  local message = {}
  for k, v in pairs(fields) do
    message[k] = v
  end
  message.id = id
  message.cmd = cmd
  local line = noctalia.json.encode(message)
  if line == nil then
    if onDone then
      onDone({ ok = false, error = noctalia.tr("error.not_sent") })
    end
    return nil
  end
  watch()
  local sentAt = noctalia.nowMs()
  pending[id] = { cmd = cmd, sentAt = sentAt, onDone = onDone }
  announceDeadline(sentAt + M.TIMEOUT_MS)
  local started = noctalia.runAsync({ "sh", "-c", APPEND_SH, "sh", line, window.cmd }, function(result)
    if result == nil or result.exitCode ~= 0 then
      finish(id, { ok = false, error = noctalia.tr("error.not_sent") })
    elseif RAISES[cmd] then
      M.raise(window.pid)
    end
  end, 3000)
  if not started then
    finish(id, { ok = false, error = noctalia.tr("error.not_sent") })
    return nil
  end
  return id
end

-- send("focus", { pane = 123 }, function(outcome) … end) -> id, or nil when nothing was sent.
-- outcome: { ok, error?, pane?, lines?, linesDropped? } (pane: the agent `start` opened;
-- lines: `tail`'s text; linesDropped: the bridge had to leave them out of its snapshot). Without a live link onDone gets { ok = false } at once and nil is returned. `sync`
-- goes to every live window (see M.sync).
function M.send(cmd, fields, onDone)
  if cmd == "sync" then
    return M.sync(onDone)
  end
  fields = fields or {}
  local link = model.link()
  local window = model.isLive(link) and targetWindow(link, fields) or nil
  if window == nil or type(window.cmd) ~= "string" then
    if onDone then
      onDone({ ok = false, error = noctalia.tr("error.not_live") })
    end
    return nil
  end
  return sendTo(window, cmd, fields, onDone)
end

-- The contract's commands, one function each.
-- Every live window publishes now. onDone gets ok once all answered ok, else the first
-- failure. Returns the id of the first window's command.
function M.sync(onDone)
  local link = model.link()
  local windows = model.isLive(link) and link.windows or {}
  if #windows == 0 then
    if onDone then
      onDone({ ok = false, error = noctalia.tr("error.not_live") })
    end
    return nil
  end
  local left, failed, first = #windows, nil, nil
  for _, w in ipairs(windows) do
    local id = sendTo(w, "sync", {}, function(outcome)
      left -= 1
      if not outcome.ok and failed == nil then
        failed = outcome
      end
      if left == 0 and onDone then
        onDone(failed or { ok = true })
      end
    end)
    first = first or id
  end
  return first
end
function M.focus(pane, onDone)
  return M.send("focus", { pane = pane }, onDone)
end
function M.switch(session, onDone)
  return M.send("switch", { session = session }, onDone)
end
-- start(cwd, prompt?, session?): a new agent with Tern's default agent command in its own tab.
-- On success the session is remembered as state "lastStartSession" (the launcher's default).
function M.start(cwd, prompt, session, onDone)
  return M.send("start", { cwd = cwd, prompt = prompt, session = session }, function(outcome)
    if outcome.ok and session ~= nil then
      noctalia.state.set("lastStartSession", session)
    end
    if onDone then
      onDone(outcome)
    end
  end)
end
function M.interrupt(pane, onDone)
  return M.send("interrupt", { pane = pane }, onDone)
end
-- Ends the agent and closes its block; views confirm first.
function M.stop(pane, onDone)
  return M.send("stop", { pane = pane }, onDone)
end
-- Closes a non-agent pane; views confirm first when it is busy.
function M.close(pane, onDone)
  return M.send("close", { pane = pane }, onDone)
end
-- The pane's last visible lines (1..20, default 8) as plain text: outcome.lines, or
-- outcome.linesDropped when the bridge had to leave them out of its snapshot (size limit).
function M.tail(pane, lines, onDone)
  return M.send("tail", { pane = pane, lines = lines }, onDone)
end

function M.isPending(id)
  return pending[id] ~= nil
end

-- Start Tern (the `command` setting), detached. Offered while no window is open.
function M.canStartTern(link)
  link = link or model.link()
  return link.status == "no_window" or link.status == "not_running"
end

function M.startTern()
  if not M.canStartTern() then
    return false
  end
  return noctalia.runAsync({ paths.command() })
end

return M
