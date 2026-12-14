-- Minimal nested Hyprland for the dev harness: no animations, no decoration, two workspaces.
hl.monitor({ output = "", mode = "1920x1200", position = "0x0", scale = "1" })
hl.config({
  general = { gaps_in = 0, gaps_out = 0, border_size = 0 },
  decoration = { rounding = 0, shadow = { enabled = false }, blur = { enabled = false } },
  animations = { enabled = false },
  misc = { disable_hyprland_logo = true, disable_splash_rendering = true, disable_watchdog_warning = true },
  xwayland = { enabled = false },
})
