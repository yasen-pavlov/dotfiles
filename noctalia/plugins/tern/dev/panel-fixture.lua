-- In-memory checks of the panel's fold levels (lib/panelmodel.luau): which of open / quiet /
-- crowded a list gets, that nothing but the rows decides it, and that the user's folds stick.
-- The lists are dev/fixture.py's snapshots turned into rows by lib/model.luau; Noctalia is a stub.
-- Lua 5.4 runs the Luau sources after rewriting their compound assignments.
--
--   lua5.4 panel-fixture.lua <plugin dir>
--
-- One PASS/FAIL line per case; exit status 1 when any case fails.

local root = assert(arg[1], "usage: panel-fixture.lua <plugin dir>")

local function luau(source)
	source = source:gsub("([%w_%.]+)%s*([%+%-]=)%s*([^\n]+)", function(lhs, op, rhs)
		return lhs .. " = " .. lhs .. " " .. op:sub(1, 1) .. " (" .. rhs .. ")"
	end)
	return (source:gsub("([%w_%.]+)%s*%.%.=%s*([^\n]+)", "%1 = %1 .. (%2)"))
end

local noctalia = {
	tr = function(key)
		return key
	end,
	getenv = function()
		return nil
	end,
	getConfig = function()
		return nil
	end,
	pluginDir = function()
		return "/nowhere/noctalia/plugins/tern"
	end,
	fileInfo = function()
		return nil
	end,
	expandPath = function(p)
		return p
	end,
	string = {
		trim = function(s)
			return (s:gsub("^%s+", ""):gsub("%s+$", ""))
		end,
	},
	state = {
		get = function()
			return nil
		end,
	},
}
local env = setmetatable({ noctalia = noctalia }, { __index = _G })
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
		return c
	end,
}, { __index = table })
env.math = setmetatable({
	clamp = function(x, lo, hi)
		return math.max(lo, math.min(hi, x))
	end,
}, { __index = math })

local loaded = {}
function env.require(path)
	local name = assert(path:match("([%w_]+)%.luau$"), path)
	if loaded[name] == nil then
		local file = assert(io.open(root .. "/lib/" .. name .. ".luau"))
		loaded[name] = assert(load(luau(file:read("a")), name, "t", env))()
		file:close()
	end
	return loaded[name]
end
local model = env.require("./model.luau")
local pm = env.require("./panelmodel.luau")

-- A dev/fixture.py snapshot as a link, through a JSON -> Lua table literal converter.
local CONVERT = [[
import json, sys
def lua(v):
    if v is None: return "nil"
    if isinstance(v, bool): return "true" if v else "false"
    if isinstance(v, (int, float)): return repr(v)
    if isinstance(v, str): return '"' + "".join("\\u{%x}" % ord(c) for c in v) + '"'
    if isinstance(v, list): return "{" + ",".join(lua(x) for x in v) + "}"
    return "{" + ",".join("[%s]=%s" % (lua(k), lua(x)) for k, x in v.items()) + "}"
print("return " + lua(json.load(sys.stdin)))
]]
local converter = os.tmpname()
assert(io.open(converter, "w")):write(CONVERT):close()
local function snapshot(name)
	local cmd = string.format("python3 '%s' '%s' 1 1 | python3 '%s'", root .. "/dev/fixture.py", name, converter)
	local pipe = assert(io.popen(cmd))
	local text = pipe:read("a")
	pipe:close()
	return assert(load(text))()
end
local function link(name, edit)
	local snap = snapshot(name)
	if edit then
		edit(snap)
	end
	return { status = "live", windows = { snap }, rows = model.rows({ snap }, os.time()) }
end
local EDGE_OPEN = tonumber(assert(io.open(root .. "/dev/fixture.py")):read("a"):match("\nEDGE_OPEN = (%d+)"))

local FAILS = 0
local function check(name, ok, detail)
	print((ok and "PASS " or "FAIL ") .. name .. (ok and "" or ("  " .. tostring(detail))))
	if not ok then
		FAILS = FAILS + 1
	end
end
local function group(built, name)
	for _, e in ipairs(built.entries) do
		for _, g in ipairs(e.kind == "merged" and e.groups or { e.group }) do
			if g.name == name then
				return g, e
			end
		end
	end
end
local function sessionId(l, name)
	for _, s in ipairs(l.windows[1].sessions) do
		if s.name == name then
			return s.id
		end
	end
end
-- Rows the list shows (not the band): per session its shown rows plus its quiet ones if shown.
local function listedRows(built)
	local n = 0
	for _, e in ipairs(built.entries) do
		if e.kind == "session" then
			n = n + #e.group.shown + (e.group.showQuiet and #e.group.quiet or 0)
		end
	end
	return n
end

local budget = pm.listHeight()
local openL, overL = link("edge-open"), link("edge-quiet")
local crowdedL = link("crowded")

-- (a) The largest list that fits: open, every quiet row listed.
local b = pm.build(openL)
check("edge-open fits: level open, every row listed (" .. EDGE_OPEN .. " quiet)",
	b.level == "open" and listedRows(b) == #openL.rows - #b.band and group(b, "drift").showQuiet,
	"level " .. b.level .. ", listed " .. listedRows(b) .. " of " .. (#openL.rows - #b.band))
check("edge-open is the boundary: open fits, one row more does not",
	pm.contentHeight(openL, "open") <= budget and pm.contentHeight(overL, "open") > budget,
	"open " .. pm.contentHeight(openL, "open") .. ", +1 " .. pm.contentHeight(overL, "open") .. ", budget " .. budget)

-- (b) One row more: quiet, the idle agents folded into "N quiet".
b = pm.build(overL)
local drift = group(b, "drift")
check("edge-quiet (one row more): level quiet, drift folded",
	b.level == "quiet" and drift ~= nil and not drift.showQuiet and #drift.quiet == EDGE_OPEN + 1,
	"level " .. b.level)

-- A short scroll beats collapsing: quiet may overflow the list area by QUIET_SCROLL of it.
local limit = budget * (1 + pm.QUIET_SCROLL)
local typicalL = link("typical")
check("typical: quiet (folded, a short scroll) rather than crowded",
	pm.build(typicalL).level == "quiet" and pm.contentHeight(typicalL, "quiet") > budget,
	"level " .. pm.build(typicalL).level .. ", quiet content " .. pm.contentHeight(typicalL, "quiet") .. ", budget " .. budget)
check("crowded (27 agents): past the tolerance, crowded",
	pm.build(crowdedL).level == "crowded" and pm.contentHeight(crowdedL, "quiet") > limit,
	"level " .. pm.build(crowdedL).level .. ", quiet content " .. pm.contentHeight(crowdedL, "quiet") .. ", limit " .. limit)
-- edge-quiet plus k working agents in drift (a working row stays at the quiet level): the
-- largest k still within the tolerance is quiet, one more is crowded.
local function withWorking(k)
	return link("edge-quiet", function(snap)
		local tab = snap.tabs[#snap.tabs]
		for i = 1, k do
			table.insert(snap.panes, { pane = 800000 + i, tab = tab.id, kind = "agent", title = "busy " .. i, agent = { state = "working", model = "Opus" } })
		end
	end)
end
local k = 0
while pm.contentHeight(withWorking(k + 1), "quiet") <= limit do
	k = k + 1
end
local under, over = withWorking(k), withWorking(k + 1)
check("just within the tolerance: quiet; one row over: crowded",
	pm.contentHeight(under, "quiet") > budget and pm.build(under).level == "quiet" and pm.build(over).level == "crowded",
	"k " .. k .. ": " .. pm.contentHeight(under, "quiet") .. " → " .. pm.build(under).level .. ", +1: "
		.. pm.contentHeight(over, "quiet") .. " → " .. pm.build(over).level .. " (budget " .. budget .. ", limit " .. limit .. ")")

-- Question lines against what Noctalia draws (counted in the harness shots: panel-edge-open's
-- question takes 2 lines, panel-typical's FORGE question 3), and three words too wide to share
-- a line (Pango draws 3 lines; a character count says 2).
local theme = env.require("./theme.luau")
local function qlines(text)
	return theme.wrapLines(text, theme.size.question, pm.QUESTION_W, theme.size.questionLines)
end
local Q_EDGE = "Should I drop the arm64 musl target, or keep building it on the slow runner for now?"
local Q_FORGE = "Should I drop the arm64 musl target, or keep building it on the slow runner? The last three runs "
	.. "took 41 minutes each, and nobody has downloaded the musl build since 0.7."
local WIDE = string.rep("W", 24) .. " " .. string.rep("W", 24) .. " " .. string.rep("W", 24)
check("question lines match the screenshots: 2 and 3", qlines(Q_EDGE) == 2 and qlines(Q_FORGE) == 3,
	"edge " .. qlines(Q_EDGE) .. ", forge " .. qlines(Q_FORGE))
check("three wide words that each fill most of a line: 3 lines", qlines(WIDE) == 3, "got " .. qlines(WIDE))
local present = env.require("./present.luau")
local oneLine = present.oneLine
local function all(text)
	return theme.wrapLines(text, theme.size.question, pm.QUESTION_W)
end
-- The question is drawn and estimated as present.oneLine of it.
local NBSP, LSEP, PSEP = "\194\160", "\226\128\168", "\226\128\169"
local cases = {
	{ "Ready?\nUse option A?\nOr option B?", "Ready? Use option A? Or option B?" },
	{ "Ready?\r\nUse option A?\r\n\r\nOr option B?", "Ready? Use option A? Or option B?" },
	{ "a\t\tb \t c", "a b c" },
	{ "a" .. string.rep(" ", 50) .. "b", "a b" },
	{ "one" .. LSEP .. "two" .. PSEP .. "three", "one two three" },
	{ "no" .. NBSP .. "break", "no break" },
	{ " \t\n lead and trail \v\f\r ", "lead and trail" },
	{ nil, "" }, { true, "" }, { {}, "" },
}
local bad = ""
for _, c in ipairs(cases) do
	if oneLine(c[1]) ~= c[2] then
		bad = bad .. string.format("%q→%q; ", tostring(c[1]), oneLine(c[1]))
	end
end
check("oneLine: whitespace runs to one space, trimmed, non-strings empty", bad == "", bad)
check("flattened questions estimate the flattened text: 1 line each",
	qlines(oneLine("Ready?\nUse option A?\nOr option B?")) == 1 and qlines(oneLine("Proceed?" .. string.rep(" ", 200))) == 1,
	qlines(oneLine("Ready?\nUse option A?\nOr option B?")) .. ", " .. qlines(oneLine("Proceed?" .. string.rep(" ", 200))))
check("22 emoji take 2 lines", all(string.rep("🙂", 22)) == 2, "got " .. all(string.rep("🙂", 22)))
local okBad, badLines = pcall(all, "\255\254 broken \195 text \226\130")
local okNil, nilWidth = pcall(theme.textWidthMax, nil, 14)
check("invalid UTF-8 and non-strings do not error", okBad and type(badLines) == "number" and badLines >= 1 and okNil and nilWidth == 0,
	tostring(badLines) .. ", " .. tostring(nilWidth))
-- Cost: the estimate stops once the card's lines are full, whatever the length.
local function timed(text)
	local t0 = os.clock()
	local n = qlines(oneLine(text))
	return n, (os.clock() - t0) * 1000
end
local nSpaces, msSpaces = timed(string.rep(" ", 100000))
local nWord, msWord = timed(string.rep("x", 100000))
local nRaw = os.clock()
local rawLines = qlines(string.rep(" ", 100000))
local msRaw = (os.clock() - nRaw) * 1000
check("100k spaces / one 100k-character word: estimated within 50 ms",
	msSpaces < 50 and msWord < 50 and msRaw < 50 and nSpaces == 1 and nWord == 3 and rawLines == 3,
	string.format("spaces %d lines %.1f ms, word %d lines %.1f ms, raw spaces %d lines %.1f ms", nSpaces, msSpaces, nWord, msWord, rawLines, msRaw))
-- Width limits use the typical estimate, as before the upper bound existed: a row title next to
-- tag FORGE keeps 465 - 43 - 17 - (38.28 + 4) - 24 - 120 = 218.72 px.
local forge = theme.textWidth("FORGE", theme.size.tag)
check("title limit next to tag FORGE is back at 218.72 px", math.abs(forge - 38.28) < 1e-9,
	"tag estimate " .. forge .. " px, limit " .. (257 - forge))

-- A crowded expansion survives a fold in another level: expand drift while crowded (its
-- working rows show), shrink to open and fold it by its header, grow back: still expanded.
do
	local folds, expanded = {}, {}
	local big = withWorking(k + 1)
	local function drift(l)
		return group(pm.build(l, { folds = folds, expanded = expanded }), "drift")
	end
	local d0 = drift(big)
	local hidden = #d0.shown
	pm.toggle(d0, true, folds, expanded)
	local d1 = drift(big)
	pm.toggle(drift(openL), false, folds, expanded)
	local folded = not drift(openL).showQuiet
	local d2 = drift(big)
	check("crowded expansion kept across a fold in open",
		hidden == 0 and #d1.shown == k + 1 and folded and #d2.shown == k + 1 and not d2.collapsed,
		"collapsed shows " .. hidden .. ", expanded " .. #d1.shown .. ", folded in open " .. tostring(folded)
			.. ", back in crowded shows " .. #d2.shown)
end

-- (c) Too much even folded: crowded, all-quiet neighbours merged as before.
b = pm.build(crowdedL)
local merged = nil
for _, e in ipairs(b.entries) do
	if e.kind == "merged" then
		merged = e
	end
end
check("crowded fixture: level crowded with a merged line of all-quiet sessions",
	b.level == "crowded" and b.crowded and merged ~= nil and #merged.groups >= 2,
	"level " .. b.level .. ", merged " .. tostring(merged and #merged.groups))

-- (d) Only the rows decide: the level is the same whatever the filter, folds and expansions.
local same = true
local detail = ""
for _, name in ipairs({ "edge-open", "edge-quiet", "crowded", "typical", "reallike", "quiet" }) do
	local l = link(name)
	local want = pm.build(l).level
	local all = {}
	for _, s in ipairs(l.windows[1].sessions) do
		all[s.id] = true
	end
	all[pm.PARKED] = true
	local shownAll, foldedAll = {}, {}
	for id in pairs(all) do
		shownAll[id] = "shown"
		foldedAll[id] = "folded"
	end
	for _, opts in ipairs({
		{ filter = "zzz" }, { filter = "drift" }, { filter = "" },
		{ folds = shownAll }, { folds = foldedAll }, { expanded = all },
		{ filter = "a", folds = shownAll, expanded = all },
	}) do
		local got = pm.build(l, opts).level
		if got ~= want then
			same = false
			detail = detail .. name .. " " .. want .. "→" .. got .. "; "
		end
	end
end
check("the level ignores filter, folds and expansions", same, detail)

-- (e) The user's choice sticks across a level change.
local DRIFT = sessionId(openL, "drift")
b = pm.build(openL, { folds = { [DRIFT] = "folded" } })
local d = group(b, "drift")
check("folded by hand in open: stays folded there and shows its count",
	b.level == "open" and not d.showQuiet and d.choice == "folded", "showQuiet " .. tostring(d.showQuiet))
b = pm.build(overL, { folds = { [DRIFT] = "folded" } })
check("folded by hand, then the list grows to quiet: still folded", b.level == "quiet" and not group(b, "drift").showQuiet)
b = pm.build(overL, { folds = { [DRIFT] = "shown" } })
d = group(b, "drift")
check("unfolded by hand in quiet: shown, marked as the user's choice",
	b.level == "quiet" and d.showQuiet and d.choice == "shown", "showQuiet " .. tostring(d.showQuiet))
local grown = link("edge-quiet", function(snap)
	-- Twenty more idle agents in other sessions push the list past quiet.
	for i = 1, 20 do
		local sid = 900000 + i
		table.insert(snap.sessions, { id = sid, name = "more" .. i, host = 0, current = false, locked = false })
		table.insert(snap.tabs, { id = sid, session = sid, position = 1, title = "t" })
		table.insert(snap.panes, { pane = sid, tab = sid, kind = "agent", title = "idle", agent = { state = "idle", model = "Opus" } })
	end
end)
b = pm.build(grown, { folds = { [DRIFT] = "shown" } })
d = group(b, "drift")
check("unfolded by hand, then the list grows to crowded: still shown, not merged",
	b.level == "crowded" and d ~= nil and d.showQuiet and d.choice == "shown", "level " .. b.level)
b = pm.build(openL, { folds = { [DRIFT] = "shown" } })
check("unfolded by hand, then the list shrinks to open: still shown", b.level == "open" and group(b, "drift").showQuiet)

-- (f) A 3-line question in the band takes room: edge-open fits whole with its 2-line question,
-- the same list with a 3-line one does not.
local longQ = link("edge-open", function(snap)
	for _, p in ipairs(snap.panes) do
		if p.agent and p.agent.state == "waiting_input" then
			p.agent.last_message = "Should I drop the arm64 musl target, or keep building it on the slow runner? "
				.. "The last three runs took 41 minutes each, and nobody has downloaded the musl build since 0.7."
		end
	end
end)
check("a 3-line question makes the same list fold",
	pm.build(openL).level == "open" and pm.build(longQ).level == "quiet"
		and pm.cardHeight(longQ.rows[1], false) > pm.cardHeight(openL.rows[1], false),
	"2-line " .. pm.build(openL).level .. ", 3-line " .. pm.build(longQ).level)

for _, name in ipairs({ "typical", "reallike", "quiet" }) do
	print("INFO " .. name .. ": level " .. pm.build(link(name)).level)
end

os.remove(converter)
os.exit(FAILS == 0 and 0 or 1)
