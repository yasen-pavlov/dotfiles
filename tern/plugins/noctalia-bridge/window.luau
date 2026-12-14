--!nonstrict
-- noctalia-bridge, window half: publishes this window's sessions, tabs, panes and agents as
-- snapshot v1 for the Noctalia plugin muty/tern, and runs the commands it appends to a file.
--
-- Files, in $XDG_RUNTIME_DIR/tern-noctalia/ (0700). Every load of this plugin in a window is a
-- generation <gen> = "<pid_start>-<n>" (the window process's start time, then a number that grows
-- with every load in that process) and owns exactly two files, <base> = "<pid>.<key>.<gen>":
--   <base>.json     the snapshot (<key> is cx:window_key(), "" written as "main")
--   <base>.cmd      one JSON command per line, appended by Noctalia; created empty, read from
--                   its first byte
--
-- Invariants:
--   * A generation writes, reads and removes only its own two files (and its own temporary
--     file). At load it deletes files whose process is gone or was replaced (the start time in
--     the name differs from the live process's) and the older generations of its own window.
--     Two generations never share a file, so a reload needs no hand-over: an old writer that is
--     still draining writes only its own snapshot, which the reader ranks below the new one,
--     and removes its own pair when it reaches the end of its queue.
--   * Every snapshot goes through ONE long-lived writer child, one JSON line on its stdin per
--     publish; it writes a temporary file, renames it over the snapshot and pokes Noctalia
--     (bounded to 3 s), strictly in order. Snapshot text is never part of a shell string.
--   * Only newline-terminated lines of the command file are commands: the reader keeps its own
--     line buffer over raw chunks (at most 64 KiB; a longer line is skipped to its newline),
--     runs every complete line of a chunk and then publishes once, and a restarted reader
--     resumes at the byte after the last complete line. A command in flight while the plugin reloads is lost; the view reports a
--     timeout.
--   * Events and command lines drive publishing. Timers do not run while the window is on a
--     hidden workspace, so the 2 s timer is only a convenience for panes created from outside
--     (they fire no event) while the window is visible.
--   * A publish whose body (everything but seq and at) equals the last one writes nothing, so
--     every `since` is assigned once, when the bridge first sees that state, and kept.

local POKE = { "noctalia", "msg", "plugin", "muty/tern:link", "all", "changed" }
-- Results stay in the snapshot for the last RESULTS_KEPT commands; a batch publishes after
-- every BATCH_PUBLISH of them, so consecutive snapshots of a dense batch overlap and one missed
-- poke drops no outcome.
local RESULTS_KEPT = 32
local BATCH_PUBLISH = 8
local TAIL_DEFAULT = 8
local TAIL_MAX = 20
local LINE_CHARS = 200
local MESSAGE_CHARS = 280
-- Every other string is cut too, so the body is bounded by construction (characters).
local TITLE_CHARS = 300 -- pane and tab titles
local CWD_CHARS = 4096 -- PATH_MAX: a real path is never cut (it can become a command's cwd)
local PROGRAM_CHARS = 100
local COMMAND_CHARS = 200 -- an agent's command
local NAME_CHARS = 100 -- session, host and tab names, model names
local SNAPSHOT_LIMIT = 256 * 1024
-- A command line longer than this is discarded up to its newline, never buffered further.
local COMMAND_LIMIT = 64 * 1024
local TIMER_MS = 2000
-- A child that keeps dying is restarted at most this often per window of time.
local RESPAWN_LIMIT = 5
local RESPAWN_WINDOW_MS = 60000

-- Per line from stdin: "remove" deletes this generation's files, anything else is a
-- snapshot. Either way the poke follows, bounded so a hung `noctalia msg` can't stall the queue.
local WRITER_SH = [[
umask 077
json=$1/$2.json
cmd=$1/$2.cmd
tmp=$1/$2.json.tmp
shift 2
while IFS= read -r line; do
	case $line in
	remove) rm -f "$json" "$cmd" "$tmp" ;;
	*) printf '%s\n' "$line" > "$tmp" && mv -f "$tmp" "$json" ;;
	esac
	timeout 3 "$@" >/dev/null 2>&1
done
rm -f "$tmp"
]]

local NULL = tern.json.null
local array = tern.json.array

local dir = nil -- runtime directory, once known
local base = nil -- "<pid>.<key>.<gen>"
local pid = nil
local pidStart = nil -- the window process's start time (field 22 of /proc/<pid>/stat)
local windowKey = nil
local writer = nil
local ready = false -- set up: this generation's files exist
local tail = nil
local offset = 0 -- bytes of the command file consumed as complete lines
local unloading = false
local seq = 0
local lastRaw = nil -- the untrimmed body of the last state written, skipped or refused
local lastWritten = nil -- the (possibly trimmed) body of the last snapshot handed to the writer
local refused = false -- that state could not be made to fit and was not written
local results = {}
local respawns = {} -- tern.now() of recent child restarts

-- First observation of each pane's agent state and running command (see invariants).
local agentSeen = {} -- pane -> { state, since }
local runningSeen = {} -- pane -> { line, since }
local firstBuild = true

local function nullable(v)
	if v == nil then
		return NULL
	end
	return v
end

-- Cut to at most n characters (code points), never inside one.
local function cut(s, n)
	if type(s) ~= "string" then
		return nil
	end
	local ok, len = pcall(utf8.len, s)
	if not ok or len == nil then
		return string.sub(s, 1, n)
	end
	if len <= n then
		return s
	end
	return string.sub(s, 1, utf8.offset(s, n + 1) - 1)
end

-- A string cut to n characters, or null.
local function text(s, n)
	if type(s) ~= "string" then
		return NULL
	end
	return cut(s, n)
end

local function isPrivateUse(cp)
	return (cp >= 0xE000 and cp <= 0xF8FF) or (cp >= 0xF0000 and cp <= 0x10FFFD)
end

-- Tern appends a private-use icon glyph to some model names; the reader wants the name.
local function cleanModel(m)
	if type(m) ~= "string" then
		return NULL
	end
	local ok = pcall(function()
		while #m > 0 do
			local last = utf8.offset(m, -1)
			local cp = utf8.codepoint(m, last)
			if isPrivateUse(cp) or cp == 0x20 or cp == 0x09 or cp == 0xA0 then
				m = string.sub(m, 1, last - 1)
			else
				break
			end
		end
	end)
	if not ok then
		m = (string.gsub(m, "%s+$", ""))
	end
	if m == "" then
		return NULL
	end
	return m
end

local function cleanMessage(s)
	if type(s) ~= "string" then
		return NULL
	end
	s = string.gsub(s, "%s+", " ")
	s = string.gsub(s, "^ ", "")
	s = string.gsub(s, " $", "")
	if s == "" then
		return NULL
	end
	return cut(s, MESSAGE_CHARS)
end

local function errorText(err)
	local s = tostring(err)
	-- Lua errors raised inside this file carry "window.luau:<n>: "; Tern's carry "runtime error: ".
	s = string.gsub(s, "^[^\n]-%.luau:%d+: ", "")
	s = string.gsub(s, "^runtime error: ", "")
	return (string.match(s, "^[^\n]*"))
end

local function safe(fn, ...)
	local ok, v = pcall(fn, ...)
	if ok then
		return v
	end
	tern.log.warn("noctalia-bridge:", errorText(v))
	return nil
end

local function respawnAllowed()
	local now = tern.now()
	local recent = {}
	for _, t in ipairs(respawns) do
		if now - t < RESPAWN_WINDOW_MS then
			table.insert(recent, t)
		end
	end
	respawns = recent
	if #recent >= RESPAWN_LIMIT then
		return false
	end
	table.insert(respawns, now)
	return true
end

local function buildBody(cx)
	local now = os.time()

	local hosts = array()
	for _, h in ipairs(safe(function()
		return cx.hosts:list()
	end) or {}) do
		table.insert(hosts, { id = h.id, name = text(h.name, NAME_CHARS), state = nullable(h.state), ["local"] = h.kind == "local" })
	end

	local sessions = array()
	local sessionIndex = {}
	for i, s in ipairs(safe(function()
		return cx.sessions:list()
	end) or {}) do
		sessionIndex[s.id] = i
		table.insert(sessions, {
			id = s.id,
			name = text(s.name, NAME_CHARS),
			host = nullable(s.host),
			current = s.current == true,
			locked = s.locked == true,
		})
	end

	local tabList = safe(function()
		return cx.session:tabs()
	end) or {}
	local tabOrder = {}
	for i, t in ipairs(tabList) do
		tabOrder[t.id] = { session = sessionIndex[t.session] or math.huge, position = t.position or i, index = i }
	end
	local function tabBefore(a, b)
		local x, y = tabOrder[a.id], tabOrder[b.id]
		if x.session ~= y.session then
			return x.session < y.session
		end
		if x.position ~= y.position then
			return x.position < y.position
		end
		return x.index < y.index
	end
	local sortedTabs = table.clone(tabList)
	table.sort(sortedTabs, tabBefore)
	local tabs = array()
	local tabRank = {}
	for i, t in ipairs(sortedTabs) do
		tabRank[t.id] = i
		table.insert(tabs, {
			id = t.id,
			session = nullable(t.session),
			position = nullable(t.position),
			title = text(t.title, TITLE_CHARS),
			name = text(t.name, NAME_CHARS),
		})
	end

	local agents = {}
	for _, a in ipairs(safe(function()
		return cx.agents:list()
	end) or {}) do
		agents[a.pane] = a
	end

	local paneList = safe(function()
		return cx.session:panes()
	end) or {}
	-- Tern's order: sessions, then tab position, then pane order; a parked pane goes after its
	-- session's tabs when its session is known (agents carry it), else last.
	local paneKey = {}
	for i, p in ipairs(paneList) do
		local rank, session
		if p.tab ~= nil and tabRank[p.tab] ~= nil then
			rank = tabRank[p.tab]
			session = tabOrder[p.tab].session
		else
			local a = agents[p.pane]
			session = a and sessionIndex[a.session] or math.huge
			rank = math.huge
		end
		paneKey[p.pane] = { session = session, rank = rank, index = i }
	end
	local sortedPanes = table.clone(paneList)
	table.sort(sortedPanes, function(a, b)
		local x, y = paneKey[a.pane], paneKey[b.pane]
		if x.session ~= y.session then
			return x.session < y.session
		end
		if x.rank ~= y.rank then
			return x.rank < y.rank
		end
		return x.index < y.index
	end)

	local present = {}
	local panes = array()
	for _, p in ipairs(sortedPanes) do
		present[p.pane] = true
		local entry = { pane = p.pane, tab = nullable(p.tab), kind = nullable(p.kind), title = text(p.title, TITLE_CHARS) }
		local a = agents[p.pane]
		if p.kind == "terminal" or p.kind == "agent" or a ~= nil then
			entry.cwd = text(p.cwd, CWD_CHARS)
			entry.program = text(p.program, PROGRAM_CHARS)
			entry.parked = p.parked == true
			entry.floating = p.floating == true
			entry.busy = p.busy == true
			entry.at_prompt = p.at_prompt == true
			entry.alert = p.alert == true
			entry.exited = nullable(p.exited)

			local run = p.running
			if type(run) == "table" and type(run.line) == "string" then
				local line = cut(run.line, LINE_CHARS)
				local seen = runningSeen[p.pane]
				if seen == nil or seen.line ~= line then
					local ms = tonumber(run.ms) or 0
					seen = { line = line, since = now - math.floor(ms / 1000) }
					runningSeen[p.pane] = seen
				end
				entry.running = { line = line, since = seen.since }
			else
				runningSeen[p.pane] = nil
				entry.running = NULL
			end

			local last = p.last
			if type(last) == "table" and type(last.line) == "string" then
				entry.last = { line = cut(last.line, LINE_CHARS), status = nullable(last.status), took_ms = nullable(last.took_ms) }
			else
				entry.last = NULL
			end

			if a ~= nil then
				local state = a.state
				local seen = agentSeen[p.pane]
				if seen == nil then
					seen = { state = state, since = firstBuild and NULL or now }
					agentSeen[p.pane] = seen
				elseif seen.state ~= state then
					seen.state = state
					seen.since = now
				end
				entry.agent = {
					state = nullable(state),
					since = seen.since,
					model = text(cleanModel(a.model), NAME_CHARS),
					command = text(a.command, COMMAND_CHARS),
					last_message = cleanMessage(a.last_message),
				}
			else
				agentSeen[p.pane] = nil
				entry.agent = NULL
			end
		end
		table.insert(panes, entry)
	end
	for pane in pairs(agentSeen) do
		if not present[pane] then
			agentSeen[pane] = nil
		end
	end
	for pane in pairs(runningSeen) do
		if not present[pane] then
			runningSeen[pane] = nil
		end
	end
	firstBuild = false

	local resultList = array()
	for _, r in ipairs(results) do
		table.insert(resultList, r)
	end

	return {
		v = 1,
		pid = pid,
		pid_start = pidStart,
		window_key = windowKey,
		focused = nullable(safe(function()
			return cx.session:focused()
		end)),
		hosts = hosts,
		sessions = sessions,
		tabs = tabs,
		panes = panes,
		results = resultList,
	}
end

local startWriter -- forward
local startTail -- forward
local publish -- forward

-- The body encoded so the snapshot file (prefix + body - "{" + newline) stays within
-- SNAPSHOT_LIMIT, and how many whole-body encodes that took; nil when it can't fit (then nothing
-- is written and the previous snapshot stays). `encoded` is the untrimmed encoding. In order:
-- without the agents' last messages; without the `lines` of `tail` results, oldest first (the
-- entry keeps the rest and gets "lines_dropped": true); with only the panes that can be rows and
-- "truncated": true. A step that changes nothing is skipped. Only the body's copies change,
-- never the kept results. Sizes come from encoding each changed piece once; the whole body is
-- encoded at most once per step, and once more only if the arithmetic was off.
local function fitSnapshot(body, prefixBytes, encoded)
	local encodes = 1
	local function over()
		return prefixBytes + #encoded - SNAPSHOT_LIMIT
	end
	local function reencode()
		encodes += 1
		encoded = tern.json.encode(body)
	end
	if over() <= 0 then
		return encoded, encodes
	end

	-- 1. Messages.
	local dropped = false
	for _, p in ipairs(body.panes) do
		if type(p.agent) == "table" and p.agent.last_message ~= NULL and p.agent.last_message ~= nil then
			p.agent.last_message = NULL
			dropped = true
		end
	end
	if dropped then
		reencode()
		if over() <= 0 then
			return encoded, encodes
		end
	end

	-- 2. Lines of tail results, oldest first, by exact arithmetic on each entry's encoding.
	local function dropLines(excess)
		local changed = false
		for i = 1, #body.results do
			if excess <= 0 then
				break
			end
			local r = body.results[i]
			if r.lines ~= nil then
				local copy = {}
				for k, v in pairs(r) do
					if k ~= "lines" then
						copy[k] = v
					end
				end
				copy.lines_dropped = true
				excess -= #tern.json.encode(r) - #tern.json.encode(copy)
				body.results[i] = copy
				changed = true
			end
		end
		return changed
	end
	if dropLines(over()) then
		reencode()
		if over() > 0 and dropLines(over()) then
			reencode() -- the arithmetic was off: one more pass
		end
		if over() <= 0 then
			return encoded, encodes
		end
	end

	-- 3. Only the panes that can be rows: an agent, a running command, a flag, an exit.
	local kept = array()
	for _, p in ipairs(body.panes) do
		if type(p.agent) == "table" or type(p.running) == "table" or p.alert == true or (p.exited ~= nil and p.exited ~= NULL) then
			table.insert(kept, p)
		end
	end
	body.panes = kept
	body.truncated = true
	reencode()
	if over() <= 0 then
		return encoded, encodes
	end
	return nil, encodes
end

-- The writer is gone (it exited, or writing to it raised): restart it and republish. Whichever
-- of the two notices first does it; the second finds `writer` no longer `child` and returns.
local function writerGone(child, cx, why)
	if writer ~= child or unloading then
		return
	end
	writer = nil
	tern.log.warn("noctalia-bridge: writer gone:", why)
	if not respawnAllowed() then
		tern.log.error("noctalia-bridge: writer keeps exiting; snapshots stopped")
		return
	end
	startWriter()
	if writer ~= nil and cx ~= nil then
		publish(cx, true)
	end
end

local function send(line, cx)
	local child = writer
	if child == nil then
		return false
	end
	local ok, err = pcall(function()
		child:write(line .. "\n")
	end)
	if not ok then
		writerGone(child, cx, errorText(err))
		return false
	end
	return true
end

-- force: write even when the body did not change (a new writer, a new owner).
function publish(cx, force)
	if not ready or unloading or cx == nil then
		return
	end
	-- A child that could not be started is retried here, under the respawn limit.
	if tail == nil and respawnAllowed() then
		startTail()
	end
	if writer == nil then
		if not respawnAllowed() then
			return
		end
		startWriter()
		if writer == nil then
			return
		end
		force = true
	end
	local body = buildBody(cx)
	-- The body is a non-empty object: seq and at are prepended instead of encoding a second
	-- time, so the file is the prefix, the body without its "{", and the writer's newline.
	-- One encode decides whether anything changed; an unchanged state (written, skipped or
	-- refused before) costs nothing more.
	local raw = tern.json.encode(body)
	if not force and raw == lastRaw then
		return
	end
	local prefix = string.format('{"seq":%d,"at":%d,', seq + 1, os.time())
	local encoded, encodes = fitSnapshot(body, #prefix, raw)
	if encoded == nil then
		lastRaw = raw
		if not refused then
			refused = true
			tern.log.warn("noctalia-bridge: snapshot over", SNAPSHOT_LIMIT, "bytes even with only the row panes; not written")
		end
		return -- the previous snapshot stays
	end
	refused = false
	-- Trimming can drop all that changed (a message or a result's lines): then the snapshot is
	-- the one the writer already has.
	if not force and encoded == lastWritten then
		lastRaw = raw
		return
	end
	seq += 1
	local line = prefix .. string.sub(encoded, 2)
	local child = writer
	if send(line, cx) then
		lastRaw = raw
		lastWritten = encoded
		if encodes > 1 then
			tern.log.info("noctalia-bridge: snapshot trimmed with", encodes, "body encodes")
		end
	elseif writer ~= nil and writer ~= child then
		-- writerGone started a new writer and published already.
		return
	end
end

function startWriter()
	if base == nil or unloading then
		return
	end
	local args = { "sh", "-c", WRITER_SH, "sh", dir, base }
	for _, a in ipairs(POKE) do
		table.insert(args, a)
	end
	local child
	child = safe(function()
		return tern.process.spawn(args, {
			exit = function(res, cx)
				writerGone(child, cx, "exited with " .. tostring(res.status) .. " " .. tostring(res.stderr))
			end,
		})
	end)
	writer = child
end

local function result(id, ok, err, extra)
	local r = { id = id, ok = ok }
	if not ok then
		r.error = err or "failed"
	end
	if extra then
		for k, v in pairs(extra) do
			r[k] = v
		end
	end
	table.insert(results, r)
	while #results > RESULTS_KEPT do
		table.remove(results, 1)
	end
end

local function needPane(msg)
	if type(msg.pane) ~= "number" then
		error("pane is missing", 0)
	end
	return msg.pane
end

local function isAgent(cx, pane)
	for _, a in ipairs(cx.agents:list()) do
		if a.pane == pane then
			return true
		end
	end
	return false
end

local commands = {}

function commands.sync() end

-- cx.layout:focus accepts an unknown pane silently; the reader must hear that it failed.
local function existingPane(cx, msg)
	local pane = needPane(msg)
	if cx.session:pane(pane) == nil then
		error("no pane " .. pane, 0)
	end
	return pane
end

local function agentPane(cx, msg)
	local pane = existingPane(cx, msg)
	if not isAgent(cx, pane) then
		error("pane " .. pane .. " is not an agent", 0)
	end
	return pane
end

function commands.focus(cx, msg)
	cx.layout:focus(existingPane(cx, msg))
end

function commands.switch(cx, msg)
	if msg.session == nil then
		error("session is missing", 0)
	end
	cx.sessions:switch(msg.session)
end

function commands.start(cx, msg)
	if type(msg.cwd) ~= "string" or msg.cwd == "" then
		error("cwd is missing", 0)
	end
	if msg.session ~= nil then
		cx.sessions:switch(msg.session)
	end
	local pane
	if type(msg.prompt) == "string" and string.match(msg.prompt, "%S") then
		pane = cx.agents:start({ cwd = msg.cwd, prompt = msg.prompt, how = "tab" })
	else
		-- agents:start refuses a blank prompt: open the default agent command in a tab instead.
		-- get() returns Tern's default ("omp") when settings.json lacks the key; describe()'s
		-- default covers a build that answers nil instead.
		local command = cx.settings:get("agent_command")
		if type(command) ~= "string" or command == "" then
			local described = cx.settings:describe("agent_command")
			command = type(described) == "table" and described.default or nil
		end
		if type(command) ~= "string" or command == "" then
			error("no agent command is set in Tern's settings", 0)
		end
		pane = cx.layout:new_tab({ cwd = msg.cwd, command = command })
	end
	return { pane = nullable(pane) }
end

function commands.interrupt(cx, msg)
	cx.agents:interrupt(agentPane(cx, msg))
end

function commands.stop(cx, msg)
	cx.agents:stop(agentPane(cx, msg))
end

function commands.close(cx, msg)
	local pane = existingPane(cx, msg)
	if isAgent(cx, pane) then
		error("pane " .. pane .. " is an agent; stop it instead", 0)
	end
	cx.layout:close(pane)
end

-- The pane's last visible lines as plain text, read once for this request: they travel only
-- in this command's results entry (and leave with it), never in the snapshot body.
function commands.tail(cx, msg)
	local pane = existingPane(cx, msg)
	local kind = cx.session:pane(pane).kind
	if kind ~= "terminal" and kind ~= "agent" then
		error("pane " .. pane .. " is a " .. tostring(kind) .. " block, not a terminal", 0)
	end
	local want = math.floor(tonumber(msg.lines) or TAIL_DEFAULT)
	want = math.clamp(want, 1, TAIL_MAX)
	local read = cx.session:read(pane, { scrollback = false, lines = want })
	if read == nil then
		error("no pane " .. pane, 0)
	end
	local raw = {}
	if type(read) == "string" then
		for line in string.gmatch(read .. "\n", "([^\n]*)\n") do
			table.insert(raw, line)
		end
	elseif type(read.lines) == "table" then
		for _, line in ipairs(read.lines) do
			if type(line) == "table" then
				line = line.text
			end
			if type(line) == "string" then
				table.insert(raw, line)
			end
		end
	end
	while #raw > 0 and string.match(raw[#raw], "^%s*$") do
		table.remove(raw)
	end
	local lines = array()
	for i = math.max(1, #raw - want + 1), #raw do
		table.insert(lines, cut(raw[i], LINE_CHARS))
	end
	return { lines = lines }
end

local function onCommandLine(line, cx)
	local ok, msg = pcall(tern.json.decode, line)
	if not ok or type(msg) ~= "table" then
		tern.log.warn("noctalia-bridge: ignored a command line that is not a JSON object")
		return
	end
	if type(msg.id) ~= "string" or msg.id == "" then
		tern.log.warn("noctalia-bridge: ignored a command without an id")
		return
	end
	local handler = commands[msg.cmd]
	if handler == nil then
		result(msg.id, false, "unknown command " .. tostring(msg.cmd))
	else
		local done, value = pcall(handler, cx, msg)
		if done then
			result(msg.id, true, nil, value)
		else
			result(msg.id, false, errorText(value))
		end
	end
end

local function cmdPath()
	return dir .. "/" .. base .. ".cmd"
end

function startTail()
	if base == nil or unloading then
		return
	end
	local buffer = "" -- the current line so far (empty while it is being discarded)
	local pending = 0 -- bytes of the current line seen so far, kept or discarded
	local discarding = false
	local child
	child = safe(function()
		-- From the first byte not yet consumed. --pid: the reader ends with the window even when
		-- the window dies without cleaning up.
		local argv = { "tail", "-c", "+" .. tostring(offset + 1), "-F", "--pid=" .. tostring(pid), cmdPath() }
		return tern.process.spawn(argv, {
			split = "chunks",
			-- Every complete line of a chunk runs, then the window publishes once (and after
			-- every BATCH_PUBLISH commands, so each result reaches a snapshot). A fragment waits
			-- for its newline (and is dropped if the reader ends); a line over COMMAND_LIMIT is
			-- skipped to its newline.
			stdout = function(data, cx)
				if tail ~= child then
					return
				end
				local ran = 0
				local pos = 1
				while pos <= #data do
					local nl = string.find(data, "\n", pos, true)
					local stop = nl and nl - 1 or #data
					local size = stop - pos + 1
					pending += size
					if not discarding then
						if #buffer + size > COMMAND_LIMIT then
							discarding = true
							buffer = ""
							tern.log.warn("noctalia-bridge: ignored a command line longer than", COMMAND_LIMIT, "bytes")
						elseif size > 0 then
							buffer ..= string.sub(data, pos, stop)
						end
					end
					if nl == nil then
						break
					end
					offset += pending + 1
					if not discarding then
						onCommandLine(buffer, cx)
						ran += 1
						if ran == BATCH_PUBLISH then
							publish(cx, false)
							ran = 0
						end
					end
					buffer, pending, discarding = "", 0, false
					pos = nl + 1
				end
				if ran > 0 then
					publish(cx, false)
				end
			end,
			exit = function(res)
				if tail ~= child or unloading then
					return
				end
				tail = nil
				tern.log.warn("noctalia-bridge: command reader exited with", res.status, res.stderr)
				if respawnAllowed() then
					startTail()
				end
			end,
		})
	end)
	tail = child
end

-- Start time of a process (field 22 of /proc/<pid>/stat, counted after the last ")"), or nil
-- when it is gone.
local function startTime(p)
	if not tern.fs.exists("/proc/" .. tostring(p)) then
		return nil
	end
	local stat = safe(tern.fs.read, "/proc/" .. tostring(p) .. "/stat", 4096)
	if type(stat) ~= "string" then
		return nil
	end
	local rest = string.match(stat, ".*%)%s+(.*)$")
	if rest == nil then
		return nil
	end
	return tonumber(string.split(rest, " ")[20])
end

-- Delete, by name only: files of processes that are gone or were replaced, and the older
-- generations of this window. Files of another live window are never touched.
local function removeStale(window, gen)
	local started = {}
	local function liveStart(p)
		if started[p] == nil then
			started[p] = startTime(p) or false
		end
		return started[p]
	end
	for _, name in ipairs(safe(tern.fs.list, dir) or {}) do
		local p, key, start, n = string.match(name, "^(%d+)%.([^.]+)%.(%d+)%-(%d+)%.")
		local stale = false
		if p ~= nil then
			local live = liveStart(p)
			if live == false or tostring(live) ~= start then
				stale = true
			elseif p .. "." .. key == window and start .. "-" .. n ~= gen then
				stale = true -- a predecessor in this window
			end
		else
			-- The layout before generations: <pid>.<key>.<json|cmd|pos|writer>.
			local lp, lkey = string.match(name, "^(%d+)%.([^.]+)%.%a+")
			if lp ~= nil then
				stale = liveStart(lp) == false or lp .. "." .. lkey == window
			end
		end
		if stale then
			safe(tern.fs.remove, dir .. "/" .. name)
		end
	end
end

local function setup(cx, ownPid)
	if unloading then
		return -- unloaded before the directory was ready: this generation never had files
	end
	pid = ownPid
	pidStart = startTime(pid)
	if pidStart == nil then
		tern.log.warn("noctalia-bridge: cannot read the start time of process", pid)
		return
	end
	windowKey = cx:window_key()
	local window = tostring(pid) .. "." .. (windowKey == "" and "main" or windowKey)
	-- n: microseconds since the first tern.now() in this process, plus 1, so every later load
	-- in the process has a larger n than an earlier one.
	local gen = string.format("%d-%d", pidStart, math.floor(tern.now() * 1000) + 1)
	base = window .. "." .. gen
	removeStale(window, gen)
	tern.fs.write(cmdPath(), "")
	offset = 0
	ready = true
	startWriter()
	startTail()
	publish(cx, true)
end

do
	local runtime = tern.getenv("XDG_RUNTIME_DIR")
	if type(runtime) ~= "string" or string.sub(runtime, 1, 1) ~= "/" then
		tern.log.warn("noctalia-bridge: XDG_RUNTIME_DIR is not set; not publishing")
	else
		dir = runtime .. "/tern-noctalia"
		-- $PPID of a run child is this window's process; the same child makes the directory.
		tern.process.run(
			{ "sh", "-c", 'umask 077 && mkdir -p "$1" && chmod 700 "$1" && echo "$PPID"', "sh", dir },
			nil,
			function(res, cx)
				local own = tonumber((string.gsub(res.stdout or "", "%s+", "")))
				if res.status ~= 0 or own == nil or cx == nil then
					tern.log.warn("noctalia-bridge: cannot prepare", dir, res.stderr)
					return
				end
				setup(cx, own)
			end
		)
	end
end

local EVENTS = {
	"focus",
	"pane_created",
	"pane_closed",
	"tab_created",
	"tab_closed",
	"command_started",
	"command_finished",
	"cwd",
	"title",
	"agent_state",
	"agent_finished",
	"session_ended",
}
for _, name in ipairs(EVENTS) do
	tern.on(name, function(ev, cx)
		if name == "command_started" and type(ev) == "table" and ev.pane ~= nil then
			runningSeen[ev.pane] = nil -- a new command, even with the same line
		end
		publish(cx, false)
	end)
end

tern.on("window_start", function(cx)
	publish(cx, false)
end)

tern.on("budget", function(ev)
	tern.log.warn("noctalia-bridge: hook", ev.hook, ev.state, ev.ms or "", ev.paused_ms or "")
end)

tern.on("unload", function()
	unloading = true
	if tail ~= nil then
		tail:kill()
		tail = nil
	end
	-- Through the writer, the remove lands after the snapshots it still has queued. Without
	-- one (never started, respawn budget spent) or when it no longer takes the line, nothing
	-- can write these files any more: remove them here.
	local queued = false
	if writer ~= nil then
		local child = writer
		writer = nil
		queued = pcall(function()
			child:write("remove\n")
		end)
		pcall(function()
			child:close_stdin()
		end)
	end
	if not queued and base ~= nil then
		for _, suffix in ipairs({ ".json", ".cmd", ".json.tmp" }) do
			pcall(tern.fs.remove, dir .. "/" .. base .. suffix)
		end
	end
end)

local function tick(cx)
	publish(cx, false)
	tern.timer(TIMER_MS, tick)
end
tern.timer(TIMER_MS, tick)
