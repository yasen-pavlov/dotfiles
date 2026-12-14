--!nonstrict
-- Where the bridge's files live and which Tern binary to run.

local model = require("./model.luau")

local M = {}

local DEFAULT_COMMAND = "~/.local/opt/tern/tern"

-- $XDG_RUNTIME_DIR/tern-noctalia, or nil when the runtime directory is unknown.
function M.runtimeDir()
  local xdg = noctalia.getenv("XDG_RUNTIME_DIR")
  if type(xdg) ~= "string" or string.sub(xdg, 1, 1) ~= "/" then
    return nil
  end
  return xdg .. "/tern-noctalia"
end

-- The service's state as JSON, written on `noctalia msg plugin muty/tern:link all dump`.
-- Its name starts with a letter, so the bridge's clean-up of dead windows' files skips it.
function M.dumpPath()
  local dir = M.runtimeDir()
  return dir and (dir .. "/noctalia-state.json") or nil
end

-- The `command` setting as written (for showing), DEFAULT_COMMAND when unset.
local function commandText()
  local value = noctalia.getConfig("command")
  value = type(value) == "string" and noctalia.string.trim(value) or ""
  return value ~= "" and value or DEFAULT_COMMAND
end

-- The bridge's directory: the plugin lives in <dotfiles>/noctalia/plugins/tern and the bridge
-- in <dotfiles>/tern/plugins/noctalia-bridge.
function M.bridgeDir()
  local dir = noctalia.pluginDir()
  if type(dir) ~= "string" then
    return nil
  end
  for _ = 1, 3 do
    dir = string.match(dir, "^(.*)/[^/]+/?$")
    if dir == nil then
      return nil
    end
  end
  return dir .. "/tern/plugins/noctalia-bridge"
end

-- The command that loads the bridge into Tern, with the configured Tern command, when the
-- bridge sits where the dotfiles put it; nil otherwise.
function M.bridgeLinkCommand()
  local dir = M.bridgeDir()
  local info = dir and noctalia.fileInfo(dir) or nil
  if info == nil or not info.isDir then
    return nil
  end
  return commandText() .. " plugin link " .. model.tildePath(dir)
end

-- How to load the bridge, as one line: the exact command, or the generic sentence.
function M.bridgeLinkHint()
  return M.bridgeLinkCommand() or noctalia.tr("panel.no_bridge_generic", { command = commandText() })
end

-- The `command` setting, expanded: runs `inspect --json` and starts Tern.
function M.command()
  return noctalia.expandPath(commandText())
end

return M
