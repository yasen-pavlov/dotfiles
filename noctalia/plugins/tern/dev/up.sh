#!/bin/bash
# Bring the dev harness up: hidden compositor, isolated Tern (bridge linked from this checkout,
# fake agents as its agent command) and a second Noctalia loading muty/tern from this checkout,
# all inside $B (default /tmp/tern-noc-dev). Tear down with down.sh.
set -u
. "$(dirname "$0")/env.sh"

wait_for() { # wait_for <seconds> <description> <test command…>
	local n=$(( $1 * 10 )) what=$2
	shift 2
	while ! "$@" >/dev/null 2>&1; do
		n=$((n - 1))
		if [ $n -le 0 ]; then
			echo "up: timed out waiting for $what" >&2
			exit 1
		fi
		sleep 0.1
	done
}

if [ -d "$B" ] && pgrep -f -- "$B/" >/dev/null; then
	echo "up: test processes already run under $B; run down.sh first" >&2
	exit 1
fi
if [ -e "$B" ] && [ ! -f "$MARKER" ]; then
	echo "up: $B exists but was not made by this harness; not touching it" >&2
	exit 1
fi
[ -f "$MARKER" ] && rm -rf "$B"
mkdir -p "$B/logs" "$RUN" "$B/cfg/omp" "$B/work"
echo "made by noctalia/plugins/tern/dev/up.sh; down.sh deletes this directory" > "$MARKER"
chmod 700 "$RUN"
ln -sfn "$DEV" "$B/bin"
# Every agent the test Tern starts is the fake agent, in every window it ever opens.
printf '{"agent_command":"%s"}\n' "$B/bin/fake-agent.sh" > "$B/cfg/settings.json"
# Answered already: no "Let Tern keep omp up to date?" dialog on first start.
printf '{"managed":false,"checked":0,"no_build":false,"offered":true}\n' > "$B/cfg/omp/state.json"

setsid -f "$B/bin/outer.sh" > "$B/logs/compositor.log" 2>&1 < /dev/null
has_hyprland() { [ -n "$(hypr_sig)" ] && [ -n "$(nested_wayland)" ]; }
noctalia_ipc() { [ -S "$RUN/noctalia-$(nested_wayland).sock" ]; }
wait_for 20 "the nested Hyprland" has_hyprland
wait_for 20 "the nested Hyprland's IPC" hc -j monitors

"$B/bin/t" plugin link "$BRIDGE_DIR" > "$B/logs/link.log" 2>&1
setsid -f "$B/bin/t" > "$B/logs/tern-window.log" 2>&1 < /dev/null
wait_for 30 "the Tern window's control socket" test -S "$B/ctl.sock"
# Not before the window is attached and the bridge publishes the daemon's ids (env.sh).
wait_attached 30 up || exit 1
# Tern's first-run "Sign in to Stencil" card covers the window in screenshots.
ctl "key Escape" > /dev/null

setsid -f "$B/bin/noctalia.sh" > "$B/logs/noctalia.log" 2>&1 < /dev/null
wait_for 30 "the test Noctalia's IPC socket" noctalia_ipc
wait_for 30 "the muty/tern service" grep -q "started service '$NOC_ID:link'" "$B/logs/noctalia.log"

echo "up: harness in $B"
echo "  Hyprland  $(hypr_sig) ($RUN/$(nested_wayland))"
echo "  Tern      $(hc -j clients | jq -r '[.[]|select(.class=="so.stencil.tern")|.pid]|join(" ")')  (CLI: $B/bin/t …)"
echo "  Noctalia  $(pgrep -f -- "^$B/noctalia-test")  (IPC: . $DEV/env.sh; nmsg …)"
