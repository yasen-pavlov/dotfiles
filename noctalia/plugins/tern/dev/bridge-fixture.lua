-- In-memory fixture for the bridge's publish path (tern/plugins/noctalia-bridge/window.luau):
-- the size limit, trimming and the dedupe around it, with a fake `tern` API and a fake window.
-- No Tern, no files, no processes. Lua 5.4 runs the Luau source after rewriting its compound
-- assignments (`a += b`, `a ..= b`).
--
--   lua5.4 bridge-fixture.lua <path to window.luau>
--
-- One PASS/FAIL line per case; exit status 1 when any case fails.

local path = assert(arg[1], "usage: bridge-fixture.lua <window.luau>")
local source = assert(io.open(path)):read("a")
source = source:gsub("([%w_%.]+)%s*([%+%-]=)%s*([^\n]+)", function(lhs, op, rhs)
	return lhs .. " = " .. lhs .. " " .. op:sub(1, 1) .. " (" .. rhs .. ")"
end)
source = source:gsub("([%w_%.]+)%s*%.%.=%s*([^\n]+)", "%1 = %1 .. (%2)")

-- ── JSON (deterministic: object keys sorted) ──────────────────────────────────────────
local NULL = setmetatable({}, { __name = "null" })
local ARRAY = {}
local function encode(v)
	local t = type(v)
	if v == NULL or v == nil then
		return "null"
	elseif t == "boolean" then
		return tostring(v)
	elseif t == "number" then
		return math.type(v) == "integer" and tostring(v) or string.format("%.14g", v)
	elseif t == "string" then
		return '"' .. v:gsub('[%c"\\]', function(c)
			return string.format("\\u%04x", c:byte())
		end) .. '"'
	end
	local out = {}
	if getmetatable(v) == ARRAY or (#v > 0 and next(v, #v) == nil) then
		for _, x in ipairs(v) do
			out[#out + 1] = encode(x)
		end
		return "[" .. table.concat(out, ",") .. "]"
	end
	local keys = {}
	for k in pairs(v) do
		keys[#keys + 1] = k
	end
	table.sort(keys)
	for _, k in ipairs(keys) do
		out[#out + 1] = encode(k) .. ":" .. encode(v[k])
	end
	return "{" .. table.concat(out, ",") .. "}"
end

-- ── the fake Tern ─────────────────────────────────────────────────────────────────────
local now = 1000
local handlers, timers, runs = {}, {}, {}
local warns, infos = {}, {}
local writers = {} -- every writer child spawned, in order
local failWrites = 0 -- the next n writes to a writer raise
local encodes = 0 -- calls of tern.json.encode

local function spawn(argv, opts)
	local child = { argv = argv, opts = opts, lines = {} }
	function child:write(data)
		if failWrites > 0 then
			failWrites = failWrites - 1
			error("broken pipe")
		end
		table.insert(self.lines, data)
	end
	function child:close_stdin() end
	function child:kill() end
	if argv[1] == "sh" then
		table.insert(writers, child)
	end
	return child
end

local tern = {
	json = {
		null = NULL,
		array = function()
			return setmetatable({}, ARRAY)
		end,
		encode = function(v)
			encodes = encodes + 1
			return encode(v)
		end,
	},
	log = {
		warn = function(...)
			table.insert(warns, table.concat({ ... }, " "))
		end,
		info = function(...)
			table.insert(infos, table.concat({ ... }, " "))
		end,
		error = function(...)
			table.insert(warns, "ERROR " .. table.concat({ ... }, " "))
		end,
	},
	now = function()
		return now
	end,
	getenv = function(k)
		return k == "XDG_RUNTIME_DIR" and "/run/fixture" or nil
	end,
	on = function(name, fn)
		handlers[name] = fn
	end,
	timer = function(ms, fn)
		table.insert(timers, fn)
	end,
	fs = {
		exists = function()
			return true
		end,
		read = function()
			-- Field 22 (the 20th after the ")") is the start time.
			return "4242 (tern) S " .. string.rep("0 ", 18) .. "777 0"
		end,
		list = function()
			return {}
		end,
		write = function() end,
		remove = function() end,
	},
	process = {
		spawn = spawn,
		run = function(argv, input, cb)
			table.insert(runs, cb)
		end,
	},
}

-- ── the fake window: agents with messages, a session, a tab ───────────────────────────
local agents, panes = {}, {}
local function setPanes(n, message, title)
	agents, panes = {}, {}
	for i = 1, n do
		table.insert(panes, { pane = i, tab = 1, kind = "agent", title = title or ("agent " .. i), cwd = "/w" })
		table.insert(agents, { pane = i, session = 1, state = "waiting_input", model = "m", command = "omp", last_message = message(i) })
	end
end
local cx = {
	hosts = { list = function() return { { id = 1, name = "local", kind = "local" } } end },
	sessions = { list = function() return { { id = 1, name = "s", current = true } } end },
	session = {
		tabs = function() return { { id = 1, session = 1, position = 1, title = "t", name = "t" } } end,
		panes = function() return panes end,
		focused = function() return 1 end,
	},
	agents = { list = function() return agents end },
	window_key = function() return "" end,
}
for _, ns in ipairs({ cx.hosts, cx.sessions, cx.session, cx.agents }) do
	for k, fn in pairs(ns) do
		ns[k] = function(_, ...) return fn(...) end
	end
end
local cxWindowKey = cx.window_key
cx.window_key = function() return cxWindowKey() end

local env = setmetatable({ tern = tern }, { __index = _G })
env.string = setmetatable({
	split = function(s, sep)
		local out = {}
		for part in (s .. sep):gmatch("(.-)" .. sep:gsub("%p", "%%%0")) do
			table.insert(out, part)
		end
		return out
	end,
}, { __index = string })
env.table = setmetatable({
	clone = function(t)
		local c = {}
		for k, v in pairs(t) do
			c[k] = v
		end
		return setmetatable(c, getmetatable(t))
	end,
}, { __index = table })

assert(load(source, "window.luau", "t", env))()

local FAILS = 0
local function check(name, ok, detail)
	print((ok and "PASS " or "FAIL ") .. name .. (ok and "" or ("  " .. tostring(detail))))
	if not ok then
		FAILS = FAILS + 1
	end
end
local function writes()
	local n = 0
	for _, w in ipairs(writers) do
		n = n + #w.lines
	end
	return n
end
local function event()
	handlers.agent_state({ pane = 1 }, cx)
end
local function countWarns(pattern)
	local n = 0
	for _, w in ipairs(warns) do
		if w:find(pattern, 1, true) then
			n = n + 1
		end
	end
	return n
end

-- 500 agents with 280-character messages: about 300 KB, over the 256 KiB limit until the
-- messages are dropped.
local function msg(tagged)
	return function(i)
		return string.rep(string.char(97 + i % 26), 270) .. string.format("%010d", tagged and tagged[i] or 0)
	end
end
setPanes(500, msg())
runs[1]({ status = 0, stdout = "4242\n" }, cx) -- setup: writer, reader, first (forced) publish
check("oversized first publish writes, trimmed", writes() == 1 and #infos == 1, "writes " .. writes() .. ", trimmed logs " .. #infos)
local last = writers[1].lines[1]
check("oversized snapshot is within the limit and has no messages",
	#last <= 256 * 1024 and not last:find('"last_message":"', 1, true), "bytes " .. #last)

-- Only a message changes: it is dropped by the trimming, so the published content is the same.
setPanes(500, msg({ [5] = 1 }))
event()
check("oversized, only dropped content changes: no second write", writes() == 1, "writes " .. writes())
-- The same state again: the raw fast path, one encode (the untrimmed body), no trimming.
encodes = 0
event()
check("that state again: raw fast path, one encode", writes() == 1 and encodes == 1, "writes " .. writes() .. ", encodes " .. encodes)

-- Something kept changes (a pane title): exactly one write.
setPanes(500, msg({ [5] = 1 }), "renamed")
event()
check("oversized, kept content changes: one write", writes() == 2, "writes " .. writes())

-- The writer exits: the new writer gets the current state although nothing changed (forced).
local w1 = writers[1]
w1.opts.exit({ status = 1, stderr = "killed" }, cx)
check("writer exit: the new writer gets the unchanged state", #writers == 2 and #writers[2].lines == 1, "writers " .. #writers)

-- A write that raises: the writer is replaced and the state written to the new one; the
-- failed write is not remembered as written.
setPanes(500, msg({ [5] = 2 }), "again")
failWrites = 1
event()
check("failed write: the replacement writer gets the state", #writers == 3 and #writers[3].lines == 1,
	"writers " .. #writers .. ", lines " .. (writers[3] and #writers[3].lines or 0))

-- A failed write with no respawn left: nothing is remembered, and once a writer is allowed
-- again the same state is written.
setPanes(500, msg({ [5] = 3 }), "lost")
now = now + 120000 -- earlier respawns leave the 60 s window
local before = writes()
failWrites = 6
event()
local spawnedDuring = #writers
failWrites = 0
now = now + 120000
event()
check("failed writes without respawn: the next publish writes the same state",
	writes() == before + 1 and #writers > spawnedDuring, "writes " .. before .. "→" .. writes() .. ", writers " .. spawnedDuring .. "→" .. #writers)

-- Over the limit even with only row panes: refused, one warning on the transition only.
local function huge(i)
	return msg()(i)
end
before = writes()
setPanes(500, huge, string.rep("T", 300))
event()
setPanes(500, huge, string.rep("U", 300))
event()
check("refused: nothing written, one warning for two refused states",
	writes() == before and countWarns("even with only the row panes") == 1, "writes " .. before .. "→" .. writes() .. ", warns " .. countWarns("even with only the row panes"))
-- Back to the state on disk: nothing to write (it is what the writer has); then refused again
-- warns again.
setPanes(500, msg({ [5] = 3 }), "lost")
event()
check("refused, then the written state again: no write", writes() == before, "writes " .. before .. "→" .. writes())
setPanes(500, huge, string.rep("V", 300))
event()
check("refused again after a fitting state: a second warning", countWarns("even with only the row panes") == 2,
	"warns " .. countWarns("even with only the row panes"))

os.exit(FAILS == 0 and 0 or 1)
