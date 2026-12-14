-- See https://wiki.hypr.land/Configuring/Basics/Monitors/

-- Exactly one of the two outputs is on. ~/Workbench/Scripts/monitor-toggle flips it by
-- rewriting the next line and reloading, so keep the line's shape.
local active = "DP-1"

local function monitor(rule)
	if rule.output ~= active then
		rule = { output = rule.output, disabled = true }
	end
	hl.monitor(rule)
end

-- MSI, desk
monitor({
	output = "DP-1",
	mode = "3840x2160@240.00",
	position = "0x0",
	scale = "1",
	vrr = 2,
	cm = "srgb",
	bitdepth = 10,
	sdrbrightness = 1.20,
})

-- Samsung G9, sim rig
monitor({
	output = "DP-2",
	mode = "5120x1440@239.76",
	position = "0x0",
	scale = "1",
	vrr = 2,
	bitdepth = 10,
})

-- The Samsung gets powered off; the MSI is home. If the Samsung is the active output and
-- is not there (at login, or when it goes away), go back to the MSI rather than leave
-- the desktop on no screen. The script only acts in exactly that case.
local fallback = os.getenv("HOME") .. "/Workbench/Scripts/monitor-toggle msi-if-samsung-gone"
hl.on("hyprland.start", function()
	hl.exec_cmd(fallback)
end)
hl.on("monitor.removed", function(m)
	if m and m.name == "DP-2" then
		hl.exec_cmd(fallback)
	end
end)
