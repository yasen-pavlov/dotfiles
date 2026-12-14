#!/bin/bash
# scenario.sh NAME: put the test instance into one of the states shot.sh captures.
#   Fixture-driven (a snapshot file owned by a live holder process; fake agents can't give a
#   model, a question or a second host): bar-quiet bar-working bar-waiting bar-unseen bar-mixed
#   bar-host-off panel-typical panel-27 panel-all-quiet panel-empty panel-ask-stop panel-form
#   panel-reallike panel-edge-open panel-edge-quiet (the largest list shown whole, one row more)
#   panel-long sheet-long (titles and commands longer than their rows)
#   sheet-two sheet-calm menu-chip launcher-empty launcher-name launcher-prompt
#   Live test Tern: bar-closed panel-degraded (window closed), panel-no-bridge (bridge
#   unlinked), bar-off panel-not-running (daemon stopped), panel-lines (real shell)
set -u
. "$(dirname "$0")/env.sh"
NAME=${1:?scenario name}
T=$B/bin/t

wait_for() { # wait_for <seconds> <command…>
	local n=$(( $1 * 10 ))
	shift
	until "$@" >/dev/null 2>&1; do
		n=$((n - 1))
		[ $n -le 0 ] && return 1
		sleep 0.1
	done
}
status_is() {
	rm -f "$SNAPDIR/noctalia-state.json"
	nmsg plugin "$NOC_ID:link" all dump >/dev/null 2>&1
	sleep 0.3
	[ "$(jq -r .status "$SNAPDIR/noctalia-state.json" 2>/dev/null)" = "$1" ]
}
window_pids() { hc -j clients 2>/dev/null | jq -r '.[]|select(.class=="so.stencil.tern")|.pid'; }
daemon_pid() { pgrep -f -- "tern daemon --socket $RUN/tern/daemon.sock"; }

holder() {
	local pid
	pid=$(pgrep -f -- "^$B/fixture-holder")
	if [ -z "$pid" ]; then
		setsid -f bash -c "exec -a '$B/fixture-holder' sleep 1000000" </dev/null >/dev/null 2>&1
		sleep 0.2
		pid=$(pgrep -f -- "^$B/fixture-holder")
	fi
	echo "$pid"
}
clear_fixture() { rm -f "$SNAPDIR"/"$(holder)".main.*; }
fixture() {
	local h start
	h=$(holder)
	start=$(python3 -c 'import sys; s=open(f"/proc/{sys.argv[1]}/stat").read(); print(s[s.rindex(")")+2:].split()[19])' "$h")
	mkdir -p "$SNAPDIR"
	# One generation of the holder's "window", named like the bridge names its files.
	rm -f "$SNAPDIR/$h.main."*
	python3 "$DEV/fixture.py" "$1" "$h" "$start" > "$SNAPDIR/$h.main.$start-1.json.tmp" \
		&& mv "$SNAPDIR/$h.main.$start-1.json.tmp" "$SNAPDIR/$h.main.$start-1.json"
	: > "$SNAPDIR/$h.main.$start-1.cmd"
	nmsg plugin "$NOC_ID:link" all changed >/dev/null 2>&1
}
window_up() {
	if [ -z "$(window_pids)" ]; then
		rm -f "$B/ctl.sock"
		setsid -f "$T" >> "$B/logs/tern-window.log" 2>&1 < /dev/null
		wait_for 30 test -S "$B/ctl.sock"
		wait_attached 30 "scenario $NAME" || exit 1
		ctl "key Escape" >/dev/null
	fi
}
window_down() {
	if [ -n "$(window_pids)" ]; then
		timeout 5 "$T" ctl --control "$B/ctl.sock" quit >/dev/null 2>&1
		wait_for 10 sh -c "! hc -j clients | jq -e '.[]|select(.class==\"so.stencil.tern\")'"
	fi
	rm -f "$B/ctl.sock"
}
bridge() { # bridge link|unlink
	if [ "$1" = link ]; then
		timeout 30 "$T" plugin link "$BRIDGE_DIR" >/dev/null 2>&1
	else
		timeout 30 "$T" plugin unlink noctalia-bridge >/dev/null 2>&1
	fi
}
daemon_down() {
	window_down
	local d
	d=$(daemon_pid)
	[ -n "$d" ] && kill "$d"
	wait_for 10 sh -c "! pgrep -f -- 'tern daemon --socket $RUN/tern/daemon.sock'"
}
# Fake agents named like the boards, for the states that read the real daemon.
board_agents() {
	local p
	window_up
	for spec in "harbor|$(printf '\uf02d') HARBOR: Draft the 0.9 changelog|w" \
		"harbor|$(printf '\U000F0322') FORGE: Rebuild the release pipeline|i" \
		"atlas|$(printf '\uf12e') ATLAS: Migrate tile cache to zstd|w"; do
		IFS='|' read -r session title code <<< "$spec"
		if timeout 5 "$T" ls 2>/dev/null | grep -q "^$session"; then
			p=$(timeout 10 "$T" new tab "$session" --cwd "$B/work" --json -- "$DEV/fake-agent.sh" 2>/dev/null | jq .block)
		else
			p=$(timeout 10 "$T" new session "$session" --cwd "$B/work" --json -- "$DEV/fake-agent.sh" 2>/dev/null | jq .block)
		fi
		sleep 0.5
		timeout 5 "$T" send "$p" text "t $title" >/dev/null 2>&1
		timeout 5 "$T" send "$p" keys Enter >/dev/null 2>&1
		timeout 5 "$T" send "$p" text "$code" >/dev/null 2>&1
		timeout 5 "$T" send "$p" keys Enter >/dev/null 2>&1
	done
}

case $NAME in
bar-quiet | panel-all-quiet) window_down; bridge link; fixture quiet; want=live ;;
bar-working | sheet-calm) window_down; bridge link; fixture working; want=live ;;
bar-waiting) window_down; bridge link; fixture waiting; want=live ;;
bar-unseen) window_down; bridge link; fixture unseen; want=live ;;
bar-mixed | panel-typical | panel-ask-stop | panel-form | sheet-two | menu-chip | launcher-empty | launcher-name | launcher-prompt)
	window_down; bridge link; fixture typical; want=live ;;
bar-host-off) window_down; bridge link; fixture hostoff; want=live ;;
panel-27) window_down; bridge link; fixture crowded; want=live ;;
panel-reallike) window_down; bridge link; fixture reallike; want=live ;;
panel-edge-open) window_down; bridge link; fixture edge-open; want=live ;;
panel-edge-quiet) window_down; bridge link; fixture edge-quiet; want=live ;;
panel-long | sheet-long) window_down; bridge link; fixture long; want=live ;;
panel-empty) window_down; bridge link; fixture empty; want=live ;;
bar-closed | panel-degraded)
	clear_fixture; bridge link
	timeout 5 "$T" ls 2>/dev/null | grep -q '^atlas' || board_agents
	window_down; want=no_window ;;
panel-no-bridge) clear_fixture; window_up; bridge unlink; want=no_bridge ;;
bar-off | panel-not-running) clear_fixture; daemon_down; want=not_running ;;
panel-lines)
	clear_fixture; bridge link; window_up
	printf '%s\n' "printf 'test ws::reconnect_backoff ... ok\\ntest ws::reconnect_after_close ... ok\\ntest ws::reconnect_under_load ... running\\n'" 'exec sleep 300' > "$B/work/cargo-test"
	# Only this scenario's shell runs something.
	for p in $(jq -r '.panes[]|select(.running!=null)|.pane' "$(python3 "$DEV/snap.py" "$SNAPDIR" main)" 2>/dev/null); do
		timeout 5 "$T" close "$p" >/dev/null 2>&1
	done
	# A fresh shell tab, given time to draw its prompt before the command is typed.
	shell=$(timeout 10 "$T" new tab --cwd "$B/work" --json 2>/dev/null | jq .block)
	sleep 2.5
	timeout 5 "$T" run "$shell" "sh cargo-test" >/dev/null 2>&1
	sleep 6 # a shell is a row once its command has run for 5 s
	want=live ;;
*) echo "scenario: unknown $NAME" >&2; exit 2 ;;
esac
wait_for 15 status_is "$want" || { echo "scenario $NAME: status is not $want" >&2; exit 1; }
echo "scenario $NAME: $want"
