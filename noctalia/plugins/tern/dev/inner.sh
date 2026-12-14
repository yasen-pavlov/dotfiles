#!/bin/bash
# The nested Hyprland inside the hidden KWin (see outer.sh).
. "$(dirname "$0")/env.sh"
exec env -u XDG_CONFIG_HOME -u XDG_CACHE_HOME -u XDG_DATA_HOME -u DBUS_SESSION_BUS_ADDRESS \
	-u HYPRLAND_INSTANCE_SIGNATURE -u DISPLAY -u LD_LIBRARY_PATH \
	Hyprland --config "$B/bin/hyprland.lua"
