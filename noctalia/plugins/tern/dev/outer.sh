#!/bin/bash
# Hidden compositor: headless KWin on a private session bus, hosting a nested Hyprland
# (inner.sh). Its runtime directory is $B/run, so neither compositor can be reached from
# the desktop's /run/user/<uid> and nothing reaches the screen.
. "$(dirname "$0")/env.sh"
X=$B/kwin-xdg
mkdir -p "$X"
exec env -u WAYLAND_DISPLAY -u DISPLAY -u HYPRLAND_INSTANCE_SIGNATURE -u DBUS_SESSION_BUS_ADDRESS \
	XDG_RUNTIME_DIR="$RUN" XDG_CONFIG_HOME="$X/config" XDG_CACHE_HOME="$X/cache" XDG_DATA_HOME="$X/data" \
	dbus-run-session --config-file="$B/bin/session-bus.conf" -- kwin_wayland --virtual --width 1920 --height 1200 --socket wayland-outer \
	--no-lockscreen --no-global-shortcuts --exit-with-session "$B/bin/inner.sh"
