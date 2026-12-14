#!/bin/bash
# The test Noctalia: inside the hidden Hyprland, on a private session bus, with its own
# config/state/cache/data directories, loading muty/tern from this checkout. It shares $B/run
# with the test Tern, so the bridge's unmodified poke (`noctalia msg plugin muty/tern:link all
# changed`) reaches this instance and never the desktop's.
# The system bus points at nothing, so it never registers agents with NetworkManager or
# BlueZ next to the desktop's Noctalia.
. "$(dirname "$0")/env.sh"
N=$B/noctalia
mkdir -p "$N/config/noctalia" "$N/state" "$N/cache" "$N/data"
mkdir -p "$N/config/noctalia/palettes"
cp "$DEV/palette-material-dark.json" "$N/config/noctalia/palettes/Material-Dark.json"
# The look of the user's bar and panels (ui scale 1.2, bar scale 1.2, 37 px bar, 50 % capsules,
# SF Pro Display, Material-Dark), so screenshots measure what the real bar will show.
cat > "$N/config/noctalia/config.toml" <<TOML
[accessibility]
ui_scale = 1.2

[shell]
font_family = "SF Pro Display"
setup_wizard_enabled = false
polkit_agent = false
telemetry_enabled = false

[shell.panel]
control_center_placement = "floating"

[theme]
mode = "dark"
source = "custom"
custom_palette = "Material-Dark"

[bar.main]
position = "top"
thickness = 37
scale = 1.2
background_opacity = 0.0
margin_edge = 4
margin_ends = 4
concave_edge_corners = false
radius = 12
widget_spacing = 6
capsule = true
capsule_opacity = 0.5
start = ["clock"]
center = []
end = ["notifications", "$NOC_ID:bar", "volume"]

[plugins]
auto_update = "none"
enabled = ["$NOC_ID"]

[[plugins.source]]
name = "dev"
kind = "path"
location = "$(dirname "$PLUGIN_DIR")"
enabled = true

[plugin_settings."$NOC_ID"]
command = "$B/bin/t"
TOML
# Started through a link in $B so the process's command line names the test directory.
ln -sfn "$(command -v noctalia)" "$B/noctalia-test"
exec env -u DISPLAY -u DBUS_SESSION_BUS_ADDRESS -u TERN_ACP -u TERN_BLOB_DIR -u TERN_COMPLETE -u TERN_EXE \
	-u TERN_IDENTITY -u TERN_LENSES -u TERN_PANE -u TERN_PANE_SOCKET -u TERN_WINDOW_KEY -u TERN_WINDOW_SOCKET \
	XDG_RUNTIME_DIR="$RUN" WAYLAND_DISPLAY="$(nested_wayland)" HYPRLAND_INSTANCE_SIGNATURE="$(hypr_sig)" \
	DBUS_SYSTEM_BUS_ADDRESS="unix:path=$RUN/no-system-bus" \
	XDG_CONFIG_HOME="$N/config" XDG_STATE_HOME="$N/state" XDG_CACHE_HOME="$N/cache" XDG_DATA_HOME="$N/data" \
	TERN_CONFIG_DIR="$B/cfg" TERN_DAEMON_SOCKET="$RUN/tern/daemon.sock" \
	dbus-run-session --config-file="$B/bin/session-bus.conf" -- "$B/noctalia-test"
