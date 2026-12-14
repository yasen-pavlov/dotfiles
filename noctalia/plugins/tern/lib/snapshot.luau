--!nonstrict
-- Reading the bridge's snapshot files. In-process only (no child processes), so the service
-- can call it on every poke and every 2 s check.
--
-- Every Tern window process writes its own files, and each window has sessions of its own (a
-- second window can't even switch to the first one's sessions), so a reader merges every live
-- window instead of picking one. Per window, every load of the bridge is a generation with its
-- own <pid>.<key>.<pid_start>-<n>.json and .cmd; the reader uses the highest generation.

local paths = require("./paths.luau")

local M = {}

M.VERSION = 1

local function pidAlive(pid)
  return noctalia.fileInfo("/proc/" .. tostring(pid)) ~= nil
end
M.pidAlive = pidAlive

-- Start time of a live process (field 22 of /proc/<pid>/stat, counted after the last ")"),
-- or nil. A snapshot counts only when its `pid_start` matches, so a reused pid never brings a
-- dead window's snapshot back.
function M.startTime(pid)
  local stat = noctalia.readFile("/proc/" .. tostring(pid) .. "/stat")
  if type(stat) ~= "string" then
    return nil
  end
  local rest = string.match(stat, ".*%)%s+(.*)$")
  if rest == nil then
    return nil
  end
  return tonumber(string.split(rest, " ")[20])
end

-- Snapshot files whose name carries the start time of the live process with that pid, sorted
-- so the first window ("main") of the oldest process comes first, then by generation:
-- { pid, key, window, gen, path, cmd, mtime, size, start }. A window can have several
-- generations here for a moment (a reload); see M.newer.
function M.scan()
  local dir = paths.runtimeDir()
  if dir == nil then
    return {}
  end
  local names = noctalia.listDir(dir)
  if type(names) ~= "table" then
    return {}
  end
  local out = {}
  local started = {}
  for _, name in ipairs(names) do
    local pid, key, start, n = string.match(name, "^(%d+)%.([^.]+)%.(%d+)%-(%d+)%.json$")
    if pid ~= nil then
      if started[pid] == nil then
        started[pid] = M.startTime(pid) or false
      end
      local live = started[pid]
      if live ~= false and tostring(live) == start then
        local path = dir .. "/" .. name
        local info = noctalia.fileInfo(path)
        if info ~= nil and not info.isDir then
          local base = pid .. "." .. key .. "." .. start .. "-" .. n
          table.insert(out, {
            pid = tonumber(pid),
            key = key,
            window = pid .. "." .. key,
            gen = tonumber(n),
            path = path,
            cmd = dir .. "/" .. base .. ".cmd",
            mtime = info.mtime,
            size = info.size,
            start = live,
          })
        end
      end
    end
  end
  table.sort(out, function(a, b)
    if a.pid ~= b.pid then
      return a.pid < b.pid
    end
    if a.key ~= b.key then
      if (a.key == "main") ~= (b.key == "main") then
        return a.key == "main"
      end
      return a.key < b.key
    end
    return a.gen < b.gen
  end)
  return out
end

-- Whether `entry` is a later generation than `otherEntry` (same window, both named with the
-- live process's start time). The generation alone decides: an old generation's writer may
-- still be draining, and `at` is wall-clock time that can step backwards.
function M.newer(entry, otherEntry)
  return entry.gen > otherEntry.gen
end

-- The decoded snapshot, or nil and why. The writer renames whole files into place, so a read
-- never sees half a snapshot.
function M.read(entry)
  local text, err = noctalia.readFile(entry.path)
  if text == nil then
    return nil, err or "unreadable"
  end
  local value, derr = noctalia.json.decode(text)
  if type(value) ~= "table" then
    return nil, derr or "not a JSON object"
  end
  return value
end

-- Whether a file changed since `known` (an entry from an earlier scan).
function M.changed(known, entry)
  return known == nil or known.mtime ~= entry.mtime or known.size ~= entry.size
end

-- Whether a decoded v1 snapshot was written by the live process of `entry` (see startTime).
function M.ownedBy(snap, entry)
  return type(snap.pid_start) == "number" and snap.pid_start == entry.start
end

return M
