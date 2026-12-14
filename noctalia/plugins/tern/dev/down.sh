#!/bin/bash
# Tear the dev harness down and show that the real side is untouched. Stops only processes
# whose command line contains $B, plus helpers that inherited the test runtime directory
# ($B/run) in their environment, which no process outside the harness can have.
set -u
. "$(dirname "$0")/env.sh"

if [ -S "$B/ctl.sock" ]; then
	timeout 5 "$B/bin/t" ctl --control "$B/ctl.sock" quit > /dev/null 2>&1
fi
if [ -n "$(hypr_sig)" ]; then
	hc dispatch 'hl.dsp.exit()' > /dev/null 2>&1
fi
sleep 1

# This script and the shells that started it may mention $B in their command lines.
ancestors=" "
a=$$
while [ "$a" -gt 1 ] 2>/dev/null; do
	ancestors="$ancestors$a "
	a=$(awk '{print $4}' "/proc/$a/stat" 2>/dev/null || echo 0)
done

test_pids() {
	local p pid
	for p in /proc/[0-9]*; do
		pid=${p#/proc/}
		case $ancestors in *" $pid "*) continue ;; esac
		[ "$pid" = "$BASHPID" ] && continue
		if tr '\0' ' ' 2>/dev/null < "$p/cmdline" | grep -qF -- "$B/" \
			|| grep -qaF -- "XDG_RUNTIME_DIR=$RUN" "$p/environ" 2>/dev/null; then
			echo "$pid"
		fi
	done
}
for sig in TERM KILL; do
	pids=$(test_pids)
	[ -z "$pids" ] && break
	kill -s "$sig" $pids 2>/dev/null
	sleep 1
done

left=$(test_pids)
echo "down: test processes left: ${left:-none}"
if [ -f "$MARKER" ]; then
	rm -rf "$B"
elif [ -e "$B" ]; then
	echo "down: $B has no harness marker; left in place"
fi
echo "down: real side"
echo "  ~/.config/tern/plugins: $(ls -A ~/.config/tern/plugins 2>/dev/null | tr '\n' ' ')(end)"
echo "  real tern daemons: $(pgrep -fc -- 'tern daemon --socket /run/user/'"$(id -u)"'/tern/daemon.sock')"
echo "  noctalia settings.toml: $(sha256sum ~/.local/state/noctalia/settings.toml | cut -d' ' -f1)"
