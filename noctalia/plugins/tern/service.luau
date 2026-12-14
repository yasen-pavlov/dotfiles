--!nonstrict
-- [[service]] link: the only entry that reads the bridge's files or runs `tern inspect`.
-- Publishes state "link" (shape in lib/model.luau) for the views.
--
-- Status: live (a snapshot v1 whose window process exists) · update (a snapshot with another
-- version: the views show "update the plugin" and nothing else) · no_bridge (inspect sees a
-- window client but no snapshot is live) · no_window (the daemon answers, no window client) ·
-- not_running (no daemon).
--
-- While live nothing is spawned on a timer: the bridge pokes `changed` after every write, and
-- every 2 s an in-process check notices a window that died or a write whose poke was lost.
-- While not live, `tern inspect --json` runs every 3 s.

local paths = require("./lib/paths.luau")
local snapshot = require("./lib/snapshot.luau")
local inspect = require("./lib/inspect.luau")
local model = require("./lib/model.luau")
local commands = require("./lib/commands.luau")
local barmodel = require("./lib/barmodel.luau")
local assets = require("./lib/assets.luau")
local panelmodel = require("./lib/panelmodel.luau")

local LIVE_CHECK_MS = 2000
local INSPECT_MS = 3000
local RESULTS_KEPT = 64
local SENT_KEPT = 32

local cache = {} -- snapshot path -> { entry, snap } for every file read
local files = {} -- snapshot path -> { entry, snap }: the newest generation of every live window
local order = {} -- those paths in window order (lib/snapshot.luau scan order)
local status = "not_running"
local inspectRows = {}
local inspecting = false
local inspectGen = 0
local results = {} -- command id -> { ok, error?, pane? }
local resultOrder = {}
local lastSignature = nil
local published = nil
local interval = 0
local sent = {} -- commands sent through onIpc("send"/"start"), for the dump
-- For the dump: the last pokes ({ at, seqs = { "<pid>.<key>" = seq } }) and inspect runs.
local POKES_KEPT = 32
local pokes = {}
local inspects = 0

local function setInterval(ms)
  if ms ~= interval then
    interval = ms
    noctalia.setUpdateInterval(ms)
  end
end

local function isLive()
  return status == "live" or status == "update"
end

local function mergeResults(snap)
  for _, r in ipairs(type(snap.results) == "table" and snap.results or {}) do
    if type(r) == "table" and type(r.id) == "string" and results[r.id] == nil then
      results[r.id] = {
        ok = r.ok == true, error = r.error, pane = r.pane, lines = r.lines, linesDropped = r.lines_dropped == true,
      }
      table.insert(resultOrder, r.id)
      while #resultOrder > RESULTS_KEPT do
        results[table.remove(resultOrder, 1)] = nil
      end
    end
  end
end

local function windows()
  local out = {}
  for _, path in ipairs(order) do
    local f = files[path]
    local s = f.snap
    table.insert(out, {
      pid = f.entry.pid,
      key = f.entry.key,
      cmd = f.entry.cmd,
      seq = s.seq,
      at = s.at,
      focused = s.focused,
      hosts = s.hosts,
      sessions = s.sessions,
      tabs = s.tabs,
      panes = s.panes,
    })
  end
  return out
end

local function compute()
  local now = os.time()
  local value = {
    status = status,
    windows = {},
    rows = {},
    counts = model.emptyCounts(),
    longest = nil,
    degraded = false,
    results = results,
    command = paths.command(),
  }
  if status == "live" then
    value.windows = windows()
    value.rows = model.rows(value.windows, now)
  elseif status == "no_bridge" or status == "no_window" then
    value.rows = model.degradedRows(inspectRows)
    value.degraded = true
  end
  value.counts = model.counts(value.rows)
  value.longest = model.longestWaiting(value.rows)
  return value
end

-- Publishes when anything a view shows changed: the status, a window's snapshot or generation,
-- the rows (they depend on the time: a shell becomes a row after 5 s) or a new command result.
local function publish()
  local value = compute()
  local stamp = {}
  for _, w in ipairs(value.windows) do
    -- The command file names the generation: a reload's first snapshot can repeat the seq and
    -- at of the previous generation's, and commands must go to the new file.
    table.insert(stamp, { w.pid, w.key, w.seq, w.at, w.cmd })
  end
  local signature = noctalia.json.encode({
    value.status,
    stamp,
    value.rows,
    resultOrder[#resultOrder] or "",
    value.command,
  })
  if signature == lastSignature then
    return
  end
  lastSignature = signature
  value.at = noctalia.nowMs()
  published = value
  noctalia.state.set("link", value)
  commands.poll(value)
end

local function runInspect()
  if inspecting or isLive() then
    return
  end
  inspecting = true
  inspects += 1
  inspectGen += 1
  local gen = inspectGen
  local started = inspect.run(function(r)
    if gen ~= inspectGen then
      return
    end
    inspecting = false
    if isLive() then
      return
    end
    inspectRows = r.rows
    if not r.daemon then
      status = "not_running"
    elseif r.window then
      status = "no_bridge"
    else
      status = "no_window"
    end
    publish()
  end)
  if not started then
    inspecting = false
  end
end

-- Re-scan the snapshot directory; force re-reads every file (a poke), otherwise only files
-- whose mtime or size changed are read again.
local function refresh(force)
  local wasLive = isLive()
  local entries = snapshot.scan()
  local nextCache, best, windowOrder = {}, {}, {}
  local update = false
  for _, e in ipairs(entries) do
    local known = cache[e.path]
    local snap = known and known.snap or nil
    if force or snap == nil or snapshot.changed(known.entry, e) then
      snap = snapshot.read(e) or snap
    end
    -- A snapshot written by an earlier process with the same pid is not a live window.
    if snap ~= nil and (snap.v ~= snapshot.VERSION or snapshot.ownedBy(snap, e)) then
      nextCache[e.path] = { entry = e, snap = snap }
      if snap.v == snapshot.VERSION then
        mergeResults(snap)
      end
      local b = best[e.window]
      if b == nil then
        table.insert(windowOrder, e.window)
      end
      if b == nil or snapshot.newer(e, b.entry) then
        best[e.window] = nextCache[e.path]
      end
    end
  end
  local nextFiles, nextOrder = {}, {}
  for _, window in ipairs(windowOrder) do
    local b = best[window]
    if b.snap.v ~= snapshot.VERSION then
      update = true
    else
      nextFiles[b.entry.path] = b
      table.insert(nextOrder, b.entry.path)
    end
  end
  cache, files, order = nextCache, nextFiles, nextOrder
  if update then
    status = "update"
  elseif #order > 0 then
    status = "live"
    inspectRows = {}
  elseif wasLive then
    -- Until inspect answers: a removed file means the bridge went away, a dead pid the window.
    status = #entries == 0 and "no_window" or "no_bridge"
    inspectGen += 1
    inspecting = false
    runInspect()
  end
  setInterval(isLive() and LIVE_CHECK_MS or INSPECT_MS)
end

function update()
  -- The minute, for open views whose ages and loudness move with the clock (panels get no
  -- update() calls of their own).
  local minute = math.floor(os.time() / 60)
  if noctalia.state.get("clock.minute") ~= minute then
    noctalia.state.set("clock.minute", minute)
  end
  refresh(false)
  if not isLive() then
    runInspect()
  end
  publish()
  -- Pending commands time out even when nothing else changes: this runtime's own, and every
  -- other entry's through the "commands.tick" heartbeat (lib/commands.luau).
  commands.poll(published)
  -- The first tick after the deadline beats however late it comes (a suspend), then the
  -- deadline is cleared; a later command announces a new one.
  local deadline = tonumber(noctalia.state.get("commands.deadline"))
  if deadline ~= nil then
    local now = noctalia.nowMs()
    noctalia.state.set("commands.tick", now)
    if now > deadline then
      noctalia.state.set("commands.deadline", nil)
    end
  end
end

function onConfigChanged()
  lastSignature = nil
  if not isLive() then
    inspectGen += 1
    inspecting = false
    runInspect()
  end
  publish()
end

local function remember(entry)
  table.insert(sent, entry)
  while #sent > SENT_KEPT do
    table.remove(sent, 1)
  end
end

local function dump()
  local path = paths.dumpPath()
  if path == nil then
    return
  end
  noctalia.mkdirAll(paths.runtimeDir())
  local link = published or compute()
  local ws = {}
  for _, w in ipairs(link.windows or {}) do
    table.insert(ws, { pid = w.pid, key = w.key, seq = w.seq, at = w.at, cmd = w.cmd })
  end
  local now = os.time()
  local ages = {}
  for _, r in ipairs(link.rows or {}) do
    table.insert(ages, { pane = r.pane, age = model.age(r.since, now), cwd = model.tildePath(r.cwd) })
  end
  local groups = {}
  if link.status == "live" or link.degraded then
    for _, e in ipairs(panelmodel.build(link, {}).entries) do
      for _, g in ipairs(e.kind == "merged" and e.groups or { e.group }) do
        table.insert(groups, { id = g.id, name = g.name, parked = g.parked })
      end
    end
  end
  local text = noctalia.json.encode({
    status = link.status,
    panelGroups = groups,
    statusText = noctalia.tr(model.statusKey(link.status)),
    windows = ws,
    ages = ages,
    rows = link.rows,
    counts = link.counts,
    longest = link.longest and link.longest.pane or nil,
    degraded = link.degraded,
    results = link.results,
    sent = sent,
    pokes = pokes,
    inspects = inspects,
    launcher = #model.launcherItems(link),
    sessions = #model.sessions(link),
    canStartTern = commands.canStartTern(link),
    barModel = barmodel.derive(link, now, 0),
    bar = noctalia.state.get("bar"),
    panelView = noctalia.state.get("panel.view"),
    sheetView = noctalia.state.get("sheet.view"),
    heartbeat = { tick = noctalia.state.get("commands.tick"), deadline = noctalia.state.get("commands.deadline") },
    bridgeLink = paths.bridgeLinkHint(),
    now = now,
    at = link.at,
  }, true)
  if text ~= nil then
    noctalia.writeFile(path .. ".tmp", text)
    noctalia.renameFile(path .. ".tmp", path)
  end
end

-- `noctalia msg plugin muty/tern:link all <event> [payload]`:
--   changed               the bridge wrote a snapshot (its poke)
--   dump                  write the service's state to $XDG_RUNTIME_DIR/tern-noctalia/noctalia-state.json
--   send '<json>'         send a command through lib/commands.luau: {"cmd":…, "tag"?: …, fields…}
--   start-tern            start Tern through lib/commands.luau (only while no window is open)
--   sheet                 toggle the triage sheet (same as `noctalia msg panel-toggle muty/tern:sheet`)
function onIpc(event, payload)
  if event == "changed" then
    refresh(true)
    if not isLive() then
      runInspect()
    end
    publish()
    local seqs = {}
    for _, path in ipairs(order) do
      local f = files[path]
      seqs[f.entry.pid .. "." .. f.entry.key] = f.snap.seq
    end
    table.insert(pokes, { at = noctalia.nowMs(), seqs = seqs })
    while #pokes > POKES_KEPT do
      table.remove(pokes, 1)
    end
  elseif event == "dump" then
    dump()
  elseif event == "send" then
    local msg = noctalia.json.decode(payload or "")
    if type(msg) ~= "table" or type(msg.cmd) ~= "string" then
      noctalia.log("tern: send needs a JSON object with cmd")
      return
    end
    local fields = {}
    for k, v in pairs(msg) do
      if k ~= "cmd" and k ~= "tag" then
        fields[k] = v
      end
    end
    local record = { tag = msg.tag, cmd = msg.cmd, sentAt = noctalia.nowMs() }
    remember(record)
    record.id = commands.send(msg.cmd, fields, function(outcome)
      record.outcome = outcome
      record.doneAt = noctalia.nowMs()
    end)
  elseif event == "sheet" then
    noctalia.togglePanel("muty/tern:sheet")
  elseif event == "start-tern" then
    remember({ tag = payload, cmd = "start-tern", started = commands.startTern(), sentAt = noctalia.nowMs() })
  end
end

assets.clearOtherGenerations()
refresh(true)
if not isLive() then
  runInspect()
end
publish()
