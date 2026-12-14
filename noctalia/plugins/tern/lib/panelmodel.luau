--!nonstrict
-- The panel's structure (boards 3 and 4), independent of how it is drawn: the "Needs you"
-- band, then sessions in Tern's order with their rows. How much folds depends on what fits the
-- list area (M.level):
--   open     every session with every row, idle agents already seen included
--   quiet    idle agents already seen fold into their session's "N quiet"
--   crowded  sessions collapse to shape counts, neighbouring all-quiet sessions merge into one
--            line, cards show one line of their question, the filter field stays open
-- "open" must fit whole; "quiet" may scroll by up to QUIET_SCROLL of the list area before the
-- panel turns "crowded".
-- The level depends only on the rows and the panel's size, never on the filter, the user's
-- folds, a question or the selection. A fold the user chose for a session sticks across levels.

local model = require("./model.luau")
local barmodel = require("./barmodel.luau")
local present = require("./present.luau")
local paths = require("./paths.luau")
local theme = require("./theme.luau")

local M = {}

local S = theme.size
local P = theme.panel

-- How far the quiet level may overflow the list area, as a share of it: a short scroll beats
-- collapsing sessions into counts.
M.QUIET_SCROLL = 0.25

-- The group id of panes without a session (parked panes).
M.PARKED = "parked"

-- The id of the group a row is listed in: its session, or M.PARKED without one.
function M.groupId(row)
  if row.session ~= nil then
    return row.session
  end
  return M.PARKED
end

-- An idle agent the user has seen: folded into its session's "N quiet" unless shown.
function M.isQuiet(row)
  return row.class == "agent" and row.state == "idle" and not row.unseen
end

-- Kept in a collapsed session (crowded): unseen, failed or exited items.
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

-- The note above the list in a degraded status: { glyph, title, body?, mono? }, or nil.
function M.note(status)
  if status == "no_bridge" then
    -- The exact command when the bridge is where the dotfiles put it, else the generic sentence.
    local fix = paths.bridgeLinkCommand()
    return {
      glyph = "plug-connected-x",
      title = noctalia.tr("panel.no_bridge_title"),
      body = fix and noctalia.tr("panel.no_bridge_body") or paths.bridgeLinkHint(),
      mono = fix,
    }
  elseif status == "no_window" then
    return { glyph = "app-window", title = noctalia.tr("panel.closed_note") }
  end
  return nil
end

-- The band, the session groups in Tern's order with their rows, and counts; rows not matching
-- `filter` are left out (a waiting row still marks its session).
local function collect(link, filter)
  local rows = link.rows or {}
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
  return band, order, agents, live
end

local function listed(g)
  return #g.rows > 0 or #g.quiet > 0 or g.waiting
end

-- The width a card's question wraps at, final pixels (panel.luau draws it at this width).
M.QUESTION_W = P.contentW - 2 * S.cardPadH

-- Height of a waiting card (final pixels): head, the question (S.questionLines, 1 when
-- compact), and unless compact the meta line with its buttons.
function M.cardHeight(row, compact)
  local h = 2 * S.cardPadV + P.cardHeadH
  if row.lastMessage ~= nil then
    local lines = theme.wrapLines(present.oneLine(row.lastMessage), S.question, M.QUESTION_W, compact and 1 or S.questionLines)
    h += P.cardGap + lines * theme.lineHeight(S.question)
  end
  if not compact then
    h += P.cardGap + S.control
  end
  return h
end

-- Height of a degraded status's note (final pixels), 0 without one.
function M.noteHeight(note)
  if note == nil then
    return 0
  end
  local h = 2 * P.notePad + theme.wrapLines(note.title, S.noteTitle, P.contentW - P.noteTitleInset) * theme.lineHeight(S.noteTitle)
  if note.body ~= nil then
    h += P.noteGap + theme.wrapLines(note.body, S.noteBody, P.contentW - 2 * P.notePad) * theme.lineHeight(S.noteBody)
  end
  if note.mono ~= nil then
    h += P.noteGap + theme.wrapLines(note.mono, S.noteMono, P.contentW - 2 * P.notePad, nil, true) * theme.lineHeight(S.noteMono)
  end
  return h
end

-- Height of the list area (final pixels): the panel minus Noctalia's frame, the header, the
-- separator, the footer and the gaps between them.
function M.listHeight()
  return P.height - P.frameTop - P.frameBottom - P.headerH - 3 * P.gap - P.separatorH - P.footerH
end

-- Estimated height of the list's content at level "open" or "quiet", without a filter or any
-- fold the user chose, with the filter field's room always counted.
function M.contentHeight(link, level)
  local band, order, _, live = collect(link, nil)
  local h, n = 0, 0
  local function add(x)
    h += x
    n += 1
  end
  add(P.filterH)
  local note = M.note(link.status)
  if note ~= nil then
    add(M.noteHeight(note))
  end
  if #(link.rows or {}) > 0 and #band == 0 and live == 0 then
    add(theme.lineHeight(S.allQuiet)) -- "All N agents are quiet."
  end
  if #band > 0 then
    add(P.bandH)
    for _, r in ipairs(band) do
      add(M.cardHeight(r, false))
    end
  end
  for _, g in ipairs(order) do
    if listed(g) then
      add(S.sessionH)
      for _ in ipairs(g.rows) do
        add(S.rowH)
      end
      if level == "open" then
        for _ in ipairs(g.quiet) do
          add(S.rowH)
        end
      end
    end
  end
  return h + P.listGap * math.max(0, n - 1)
end

-- "open" when everything fits the list area; else "quiet" when the folded list overflows it by
-- at most QUIET_SCROLL of its height; else "crowded".
function M.level(link)
  local budget = M.listHeight()
  if M.contentHeight(link, "open") <= budget then
    return "open"
  elseif M.contentHeight(link, "quiet") <= budget * (1 + M.QUIET_SCROLL) then
    return "quiet"
  end
  return "crowded"
end

-- Space, or a click on a session's header or its "N quiet", on group g of the last build:
-- fold what is shown, else show what is folded, as the user's choice in folds (it sticks
-- across levels). Only in crowded does it also open or close the session (expanded), so a fold
-- in another level never undoes a crowded expansion.
function M.toggle(g, crowded, folds, expanded)
  local open = g.showQuiet or (crowded and not g.collapsed)
  folds[g.id] = open and "folded" or "shown"
  if crowded then
    expanded[g.id] = (not open) or nil
  end
end

-- opts: { filter, folds = { [groupId] = "shown" | "folded" } (the user's explicit choices),
--         expanded = { [groupId] = true } (crowded sessions the user opened) }
-- Returns {
--   level     M.level(link); crowded = level == "crowded"
--   band      waiting rows, longest first
--   entries   in Tern's order: { kind = "session", group } | { kind = "merged", groups, quiet }
--             group = { id, name, host?, rows, quiet, shown, showQuiet, choice, waiting,
--             collapsed, counts = {working, unseen, failed, quiet} }; showQuiet: its quiet agents
--             are listed (the user's choice, else the level: open shows them)
--   empty, allQuiet, agents, sessions (counts for the header), quiet
-- }
function M.build(link, opts)
  opts = opts or {}
  local rows = link.rows or {}
  local filter = opts.filter
  local folds = opts.folds or {}
  local expanded = opts.expanded or {}
  local level = M.level(link)
  local crowded = level == "crowded"
  local band, order, agents, live = collect(link, filter)

  local entries = {}
  local quietTotal = 0
  for _, g in ipairs(order) do
    quietTotal += #g.quiet
    if listed(g) then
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
      g.choice = folds[g.id]
      g.showQuiet = g.choice == "shown" or (g.choice == nil and level == "open")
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
    if listed(g) then
      sessions += 1
    end
  end

  return {
    level = level,
    crowded = crowded,
    band = band,
    entries = entries,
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
