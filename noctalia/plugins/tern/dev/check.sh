#!/bin/bash
# Acceptance checks of the contract and the review rounds against a fresh dev harness (down.sh, then up.sh), one
# "PASS|FAIL <n> <name>" line each; exit status 1 when any check fails. The harness stays up
# afterwards for inspection: tear it down with down.sh.
#
# Commands reach the bridge two ways: through the plugin's lib/commands.luau (`nmsg … send`,
# which also raises the window after focus/switch/start) and, where a check needs the window
# to stay on its hidden workspace, appended straight to the command file.
set -u
. "$(dirname "$0")/env.sh"

FAILS=0
pass() { echo "PASS $1 $2"; }
fail() {
	echo "FAIL $1 $2: $3"
	FAILS=$((FAILS + 1))
}
now_ms() { echo $(( ${EPOCHREALTIME/./} / 1000 )); }

bash "$DEV/down.sh" > "$B.down.log" 2>&1
rm -f "$B.down.log"
if ! bash "$DEV/up.sh" > /tmp/tern-noc-dev-up.log 2>&1; then
	cat /tmp/tern-noc-dev-up.log
	echo "FAIL 0 harness: up.sh failed"
	exit 1
fi
rm -f /tmp/tern-noc-dev-up.log
T=$B/bin/t
NOC_PID=$(pgrep -f -- "^$B/noctalia-test")

# The main window's current snapshot, as the reader picks it (the newest generation).
snapfile() { python3 "$DEV/snap.py" "$SNAPDIR" main; }
pstart() { python3 -c 'import sys; s=open(f"/proc/{sys.argv[1]}/stat").read(); print(s[s.rindex(")")+2:].split()[19])' "$1"; }
S() { jq -c "$@" "$(snapfile)" 2>/dev/null; }
cmdfile() { local s; s=$(snapfile); echo "${s%.json}.cmd"; }
tern_pid() { S .pid; }

# wait_until <seconds> <command…>: poll every 50 ms.
wait_until() {
	local deadline=$(( $(now_ms) + $1 * 1000 ))
	shift
	until "$@" >/dev/null 2>&1; do
		[ "$(now_ms)" -ge "$deadline" ] && return 1
		sleep 0.05
	done
}

drive() { # drive <pane> <fake agent code>
	timeout 5 "$T" send "$1" text "$2" >/dev/null 2>&1
	timeout 5 "$T" send "$1" keys Enter >/dev/null 2>&1
}
state_of() { S --argjson p "$1" '.panes[]|select(.pane==$p)|.agent.state' | tr -d '"'; }
state_is() { [ "$(state_of "$1")" = "$2" ]; }
has_pane() { [ -n "$(S --argjson p "$1" '.panes[]|select(.pane==$p)|.pane')" ]; }
no_pane() { ! has_pane "$1"; }

# The service's state, written by its `dump` IPC hook.
DUMP=$SNAPDIR/noctalia-state.json
dump() {
	rm -f "$DUMP"
	nmsg plugin "$NOC_ID:link" all dump >/dev/null 2>&1
	wait_until 3 test -s "$DUMP" && cat "$DUMP"
}
D() { dump | jq -c "$@"; }
status_is() { [ "$(D -r .status)" = "$1" ]; }

# send <tag> <json>: through lib/commands.luau; prints the outcome once Tern answered.
send() {
	local payload
	payload=$(jq -c --arg tag "$1" '. + {tag: $tag}' <<< "$2")
	nmsg plugin "$NOC_ID:link" all send "$payload" >/dev/null 2>&1
	local deadline=$(( $(now_ms) + 16000 )) out
	while [ "$(now_ms)" -lt "$deadline" ]; do
		out=$(D --arg t "$1" '[.sent[]|select(.tag==$t)][-1].outcome // empty')
		if [ -n "$out" ]; then
			echo "$out"
			return 0
		fi
		sleep 0.2
	done
	return 1
}
# raw <id> <json>: appended to the command file (no raise); prints the result entry.
raw() {
	jq -c --arg id "$1" '. + {id: $id}' <<< "$2" >> "$(cmdfile)"
	wait_until 5 sh -c "jq -e --arg id '$1' '.results[]|select(.id==\$id)' '$(snapfile)'" || return 1
	S --arg id "$1" '.results[]|select(.id==$id)'
}

hidden() { [ "$(hc -j activeworkspace | jq .windows)" = 0 ]; }
hide() {
	hc dispatch "hl.dsp.window.move({ workspace = '2', follow = false, window = 'class:so.stencil.tern' })" >/dev/null
	hc dispatch "hl.dsp.focus({ workspace = '1' })" >/dev/null
	wait_until 3 hidden
}
show() {
	hc dispatch "hl.dsp.window.move({ workspace = '1', follow = true, window = 'class:so.stencil.tern' })" >/dev/null
	wait_until 3 sh -c '[ "$(. '"$DEV"'/env.sh; hc -j activeworkspace | jq .windows)" -ge 1 ]'
}

new_block() { # new_block <session> [command…] -> pane id
	local session=$1
	shift
	if [ $# -gt 0 ]; then
		timeout 10 "$T" new tab "$session" --cwd "$B/work" --json -- "$@" 2>/dev/null | jq .block
	else
		timeout 10 "$T" new tab "$session" --cwd "$B/work" --json 2>/dev/null | jq .block
	fi
}
FAKE=$B/bin/fake-agent.sh

# ── 1 ── schema with 3 fake agents in 2 sessions and 2 shells
SHELL1=$(S '.panes[0].pane')
A1=$(new_block Default "$FAKE")
OUT=$(timeout 10 "$T" new session Second --cwd "$B/work" --json -- "$FAKE" 2>/dev/null)
A2=$(jq .block <<< "$OUT")
SECOND=$(jq .session <<< "$OUT")
A3=$(new_block Second "$FAKE")
SHELL2=$(new_block Second)
DEFAULT=$(S '.sessions[]|select(.name=="Default")|.id')
sleep 1
O=$(send c1-sync '{"cmd":"sync"}')
problems=$(python3 "$DEV/validate.py" "$(snapfile)" 2>&1)
agents=$(S '[.panes[]|select(.agent!=null)]|length')
shells=$(S '[.panes[]|select(.kind=="terminal" and .agent==null)]|length')
sessions=$(S '.sessions|length')
if [ "$(jq -r .ok <<< "$O")" = true ] && [ -z "$problems" ] && [ "$agents" = 3 ] && [ "$shells" = 2 ] && [ "$sessions" = 2 ]; then
	pass 1 schema-v1
else
	fail 1 schema-v1 "sync=$O agents=$agents shells=$shells sessions=$sessions ${problems//$'\n'/; }"
fi

# ── 2 ── agent states in a non-shown session: snapshot and poke within 1 s, visible and hidden
# Upstream, since Tern 0.9.55: 1-3 % of a non-shown agent's state changes reach plugins only at
# the pane's next activity (shown: ~1.8 s late; hidden: only then). Drop the re-drive once fixed.
# A step not on disk within the limit is re-driven once (new activity on that pane) and timed
# from there, with the same 1000 ms limit; at most one re-driven step per mode. The PASS line
# names every re-drive ("tern-late: <mode>/<state>").
C2_ERRS=""
C2_LATE=""
c2() { # c2 <mode> <pane> <other fake agent, nudged when an exit is late>
	local mode=$1 pane=$2 other=$3 code state t0 seq t_disk poke_at redriven=""
	for step in w:working p:waiting_input i:idle x3:exited; do
		code=${step%%:*}
		state=${step#*:}
		# t0 before the key is sent: the transition happens inside drive, never before t0.
		t0=$(now_ms)
		drive "$pane" "$code"
		if ! wait_until 1 state_is "$pane" "$state"; then
			if [ -n "$redriven" ]; then
				C2_ERRS="$C2_ERRS $mode/$state:late-second-step(after-$redriven)"
				wait_until 3 state_is "$pane" "$state"
				continue
			fi
			redriven=$state
			C2_LATE="${C2_LATE:+$C2_LATE, }$mode/$state"
			t0=$(now_ms)
			if [ "$code" = x3 ]; then
				# An exited agent reads no more input: other activity in the window instead.
				drive "$other" "t nudge $mode $t0"
			else
				drive "$pane" "$code"
			fi
			if ! wait_until 1 state_is "$pane" "$state"; then
				wait_until 3 state_is "$pane" "$state" && C2_ERRS="$C2_ERRS $mode/$state:late-after-redrive" \
					|| C2_ERRS="$C2_ERRS $mode/$state:no-snapshot"
				continue
			fi
		fi
		t_disk=$(now_ms)
		seq=$(S .seq)
		# The first poke that saw this snapshot (or a later one).
		poke_at=$(D --argjson s "$seq" --arg k "$(tern_pid).main" '[.pokes[]|select(.seqs[$k] >= $s)][0].at // empty')
		if [ -z "$poke_at" ]; then
			C2_ERRS="$C2_ERRS $mode/$state:no-poke"
		elif [ $(( t_disk - t0 )) -gt 1000 ] || [ $(( poke_at - t0 )) -gt 1000 ]; then
			C2_ERRS="$C2_ERRS $mode/$state:file=$(( t_disk - t0 ))ms,poke=$(( poke_at - t0 ))ms"
		fi
	done
}
show
sleep 1
c2 visible "$A2" "$A3"
hide
sleep 1
c2 hidden "$A3" "$A1"
current=$(S '.sessions[]|select(.current)|.name' | tr -d '"')
LATE_NOTE=${C2_LATE:+ (tern-late: $C2_LATE)}
if [ -z "$C2_ERRS" ] && [ "$current" = Default ]; then
	pass 2 "states-and-pokes-within-1s$LATE_NOTE"
else
	fail 2 states-and-pokes-within-1s "${C2_ERRS} shown=$current$LATE_NOTE"
fi

# ── 3 ── hidden 30 s without events: no publish, no process spawned on either side
# The two paths that spawn processes (the writer's poke, the service's `tern inspect`) are
# counted exactly (last poke, inspect count); sampling the process trees every 0.1 s is a
# second net for anything else. ptrace is not available to count forks directly.
descendants() { # every descendant pid of $1
	local c
	for c in $(pgrep -P "$1"); do
		echo "$c"
		descendants "$c"
	done
}
hide
sleep 3
seq0=$(S .seq)
mtime0=$(stat -c %Y "$(snapfile)")
D0=$(dump)
pokes0=$(jq '.pokes|length' <<< "$D0")
lastpoke0=$(jq '.pokes[-1].at // 0' <<< "$D0")
inspects0=$(jq .inspects <<< "$D0")
TP=$(tern_pid)
base=$( (descendants "$TP"; descendants "$NOC_PID") | sort -u)
count0=$(wc -w <<< "$base")
spawned=""
end=$(( $(now_ms) + 30000 ))
while [ "$(now_ms)" -lt "$end" ]; do
	for p in $( (descendants "$TP"; descendants "$NOC_PID") | sort -u); do
		grep -qx "$p" <<< "$base" || spawned="$spawned $p:$(tr '\0' ' ' 2>/dev/null < "/proc/$p/cmdline" | cut -c1-60)"
	done
	sleep 0.1
done
seq1=$(S .seq)
mtime1=$(stat -c %Y "$(snapfile)")
D1=$(dump)
count1=$( (descendants "$TP"; descendants "$NOC_PID") | sort -u | wc -w)
if hidden && [ "$seq0" = "$seq1" ] && [ "$mtime0" = "$mtime1" ] \
	&& [ "$(jq '.pokes[-1].at // 0' <<< "$D1")" = "$lastpoke0" ] && [ "$(jq .inspects <<< "$D1")" = "$inspects0" ] \
	&& [ "$count0" = "$count1" ] && [ -z "$spawned" ]; then
	pass 3 hidden-30s-quiet
else
	fail 3 hidden-30s-quiet "seq $seq0→$seq1 mtime $mtime0→$mtime1 pokes $pokes0→$(jq '.pokes|length' <<< "$D1") inspects $inspects0→$(jq .inspects <<< "$D1") procs $count0→$count1 spawned:${spawned:-none}"
fi

# ── 4 ── identical consecutive events publish once; a burst of 20 lands in order, batched
# (a publish per chunk read and per 8 commands, never one per command), every result reaching
# the service
show
sleep 2.5
seq0=$(S .seq)
drive "$A1" "t Same title"
wait_until 3 sh -c "[ \"\$(jq -r --argjson p $A1 '.panes[]|select(.pane==\$p)|.title' '$(snapfile)')\" = 'Same title' ]"
sleep 2.5
seq1=$(S .seq)
drive "$A1" "t Same title"
sleep 2.5
seq2=$(S .seq)
burst=""
for i in $(seq 1 20); do
	burst="$burst{\"id\":\"b$i\",\"cmd\":\"sync\"}"$'\n'
done
printf '%s' "$burst" >> "$(cmdfile)"
maxseq=$seq2
end=$(( $(now_ms) + 10000 ))
while [ "$(now_ms)" -lt "$end" ]; do
	cur=$(S .seq)
	[ -n "$cur" ] && [ "$cur" -gt "$maxseq" ] && maxseq=$cur
	[ "$(S -r '.results[-1].id')" = b20 ] && break
	sleep 0.02
done
sleep 1
seq3=$(S .seq)
last=$(S -r '.results[-1].id')
valid=$(jq -e . "$(snapfile)" >/dev/null 2>&1 && echo yes)
tmp=$(ls "$SNAPDIR" | grep -c '\.tmp$')
ids=$(S '[.results[-20:][].id]|join(",")')
seen=$(D '[range(1;21) as $i|"b\($i)"] - (.results|keys)|length')
if [ $((seq1 - seq0)) = 1 ] && [ "$seq2" = "$seq1" ] && [ $((seq3 - seq2)) -ge 1 ] && [ $((seq3 - seq2)) -le 6 ] && [ "$seq3" -ge "$maxseq" ] && [ "$seen" = 0 ] \
	&& [ "$last" = b20 ] && [ "$valid" = yes ] && [ "$tmp" = 0 ] && [ "$ids" = '"b1,b2,b3,b4,b5,b6,b7,b8,b9,b10,b11,b12,b13,b14,b15,b16,b17,b18,b19,b20"' ]; then
	pass 4 dedupe-and-burst
else
	fail 4 dedupe-and-burst "title seq $seq0→$seq1→$seq2 burst →$seq3 (max seen $maxseq) last=$last valid=$valid tmp=$tmp results=$ids missing-in-service=$seen"
fi

# ── 5 ── every command works while the window is hidden and reports in results
hide
errs=""
# `start` runs Tern's agent_command: it must be the fake agent, never a real model.
if [ "$(jq -r .agent_command "$B/cfg/settings.json")" != "$FAKE" ]; then
	echo "FAIL 5 commands-while-hidden: agent_command is not the fake agent; refusing to start agents"
	exit 1
fi
expect_ok() { # expect_ok <name> <result json>
	[ "$(jq -r .ok <<< "$2" 2>/dev/null)" = true ] || errs="$errs $1:$2"
}
O=$(send c5-sync '{"cmd":"sync"}')
expect_ok sync "$O"
O=$(raw c5-focus "{\"cmd\":\"focus\",\"pane\":$SHELL2}")
expect_ok focus "$O"
wait_until 3 sh -c "jq -e '.focused==$SHELL2 and ([.sessions[]|select(.current)][0].id==$SECOND)' '$(snapfile)'" \
	|| errs="$errs focus:not-shown"
O=$(raw c5-switch "{\"cmd\":\"switch\",\"session\":$DEFAULT}")
expect_ok switch "$O"
wait_until 3 sh -c "jq -e '[.sessions[]|select(.current)][0].id==$DEFAULT' '$(snapfile)'" || errs="$errs switch:not-shown"
O=$(raw c5-start "{\"cmd\":\"start\",\"cwd\":\"$B/work\"}")
expect_ok start "$O"
P=$(jq .pane <<< "$O")
wait_until 3 sh -c "jq -e '.panes[]|select(.pane==$P)|.agent.state' '$(snapfile)'" || errs="$errs start:no-agent"
O=$(raw c5-start-prompt "{\"cmd\":\"start\",\"cwd\":\"$B/work\",\"prompt\":\"w\",\"session\":$SECOND}")
expect_ok start-prompt "$O"
Q=$(jq .pane <<< "$O")
wait_until 5 state_is "$Q" working || errs="$errs start-prompt:not-submitted"
hidden || errs="$errs window-came-to-front"
O=$(send c5-interrupt "{\"cmd\":\"interrupt\",\"pane\":$P}")
expect_ok interrupt "$O"
wait_until 3 state_is "$P" exited || errs="$errs interrupt:still-$(state_of "$P")"
O=$(send c5-stop "{\"cmd\":\"stop\",\"pane\":$Q}")
expect_ok stop "$O"
wait_until 3 no_pane "$Q" || errs="$errs stop:pane-left"
timeout 5 "$T" run "$SHELL1" "printf 'a\\nb\\nc\\n'" >/dev/null 2>&1
sleep 1
O=$(send c5-tail "{\"cmd\":\"tail\",\"pane\":$SHELL1,\"lines\":8}")
expect_ok tail "$O"
jq -e '.lines|join("\n")|test("(^|\n)a\nb\nc(\n|$)")' <<< "$O" >/dev/null || errs="$errs tail:lines=$(jq -c .lines <<< "$O")"
O=$(send c5-close "{\"cmd\":\"close\",\"pane\":$SHELL2}")
expect_ok close "$O"
wait_until 3 no_pane "$SHELL2" || errs="$errs close:pane-left"
hidden || errs="$errs window-came-to-front"
# Failures carry Tern's (or the bridge's) message.
expect_error() { # expect_error <name> <result json> <regex>
	jq -e --arg re "$3" '.ok==false and (.error|test($re))' <<< "$2" >/dev/null 2>&1 || errs="$errs $1:$2"
}
expect_error bad-focus "$(send c5-bad-focus '{"cmd":"focus","pane":424242}')" '^no pane 424242$'
expect_error bad-switch "$(send c5-bad-switch '{"cmd":"switch","session":424242}')" '^Unknown session 424242'
expect_error close-agent "$(send c5-close-agent "{\"cmd\":\"close\",\"pane\":$A1}")" "^pane $A1 is an agent; stop it instead$"
expect_error bad-tail "$(send c5-bad-tail '{"cmd":"tail","pane":424242}')" '^no pane 424242$'
expect_error stop-shell "$(send c5-stop-shell "{\"cmd\":\"stop\",\"pane\":$SHELL1}")" "^pane $SHELL1 is not an agent$"
echo "notes" > "$B/work/notes.txt"
timeout 10 "$T" open --tab "$B/work/notes.txt" >/dev/null 2>&1
send c5-sync-file '{"cmd":"sync"}' >/dev/null
FILEP=$(S '[.panes[]|select(.kind!="terminal" and .kind!="agent")][0].pane // empty')
if [ -n "$FILEP" ]; then
	expect_error tail-file "$(send c5-tail-file "{\"cmd\":\"tail\",\"pane\":$FILEP}")" "^pane $FILEP is a .* block, not a terminal$"
	timeout 5 "$T" close "$FILEP" >/dev/null 2>&1
else
	errs="$errs tail-file:no-file-block"
fi
# Through the lib, focus raises the window (hyprctl dispatch by pid).
O=$(send c5-raise "{\"cmd\":\"focus\",\"pane\":$A1}")
expect_ok focus-raise "$O"
wait_until 3 sh -c "[ \"\$(. '$DEV/env.sh'; hc -j activewindow | jq .pid)\" = $(tern_pid) ]" || errs="$errs raise:not-raised"
if [ -z "$errs" ]; then
	pass 5 commands-while-hidden
else
	fail 5 commands-while-hidden "$errs"
fi

# ── 6 ── window killed: no_window within 5 s, degraded rows; Start brings it back live
OLD=$(tern_pid)
kill "$OLD"
t0=$(now_ms)
if wait_until 5 status_is no_window; then
	took=$(( $(now_ms) - t0 ))
	rows=$(D --arg w "$B/work" '[.rows[]|select(.degraded and (.title|type=="string") and (.working|type=="boolean") and .cwd==$w)]|length')
	all=$(D '.rows|length')
	errs=""
	[ "$rows" -gt 0 ] && [ "$rows" = "$all" ] || errs="degraded rows $rows/$all"
	rm -f "$B/ctl.sock"
	nmsg plugin "$NOC_ID:link" all start-tern c6 >/dev/null 2>&1
	# S2: a command appended the moment the new window's command file appears is executed.
	NEWCMD=""
	end=$(( $(now_ms) + 30000 ))
	while [ -z "$NEWCMD" ] && [ "$(now_ms)" -lt "$end" ]; do
		for f in "$SNAPDIR"/*.main.*.cmd; do
			case $f in "$SNAPDIR/$OLD."*) ;; *) [ -e "$f" ] && NEWCMD=$f ;; esac
		done
		[ -z "$NEWCMD" ] && sleep 0.01
	done
	[ -n "$NEWCMD" ] && echo '{"id":"c11-first","cmd":"sync"}' >> "$NEWCMD"
	if wait_until 30 status_is live && [ "$(D '.windows[0].pid')" != "$OLD" ] && [ "$(pgrep -f -- "^$B/noctalia-test")" = "$NOC_PID" ]; then
		[ -z "$errs" ] && pass 6 window-gone-and-back || fail 6 window-gone-and-back "$errs"
	else
		fail 6 window-gone-and-back "not live again after start-tern: $(D -c '{status,windows}') $errs"
	fi
else
	fail 6 window-gone-and-back "status $(D -r .status) 5 s after the window died"
fi
wait_until 30 test -S "$B/ctl.sock"
# The daemon kept running, so the new window attaches at once; the checks below use its ids.
if ! wait_attached 30 "check 6"; then
	echo "FAIL 0 harness: the window restarted in check 6 did not attach to its daemon"
	exit 1
fi
if [ -n "$NEWCMD" ] && wait_until 10 sh -c "jq -e '.results[]|select(.id==\"c11-first\")' '${NEWCMD%.cmd}.json'"; then
	pass 11 first-command-after-load
else
	fail 11 first-command-after-load "cmd file ${NEWCMD:-never appeared}; results: $(jq -c '[.results[].id]' "${NEWCMD%.cmd}.json" 2>/dev/null)"
fi
show

# ── 7 ── bridge unlinked while Tern runs: no_bridge
timeout 30 "$T" plugin unlink noctalia-bridge >/dev/null 2>&1
if wait_until 5 status_is no_bridge; then
	timeout 30 "$T" plugin link "$BRIDGE_DIR" >/dev/null 2>&1
	if wait_until 10 status_is live; then
		# Reloads replace the bridge's VM while the old writer may still delete the old files.
		for _ in 1 2 3; do
			timeout 30 "$T" plugin reload noctalia-bridge >/dev/null 2>&1
		done
		sleep 2
		O=$(send c7-after-reload '{"cmd":"sync"}')
		if [ "$(jq -r .ok <<< "$O")" = true ] && status_is live && [ -f "$(cmdfile)" ]; then
			pass 7 no-bridge
		else
			fail 7 no-bridge "after reloads: sync=$O status=$(D -r .status)"
		fi
	else
		fail 7 no-bridge "not live again after relinking: $(D -r .status)"
	fi
else
	fail 7 no-bridge "status $(D -r .status) after unlinking"
	timeout 30 "$T" plugin link "$BRIDGE_DIR" >/dev/null 2>&1
fi

# ── 8 ── a snapshot with v: 2 shows "update the plugin" and nothing else
# Named after a live process of this run, so the reader takes it for a live window.
sleep 60 &
HOLDER=$!
V2=$SNAPDIR/$HOLDER.check.$(pstart "$HOLDER")-1.json
echo '{"v":2,"panes":[{"pane":1,"agent":{"state":"waiting_input"}}]}' > "$V2"
nmsg plugin "$NOC_ID:link" all changed >/dev/null 2>&1
if wait_until 3 status_is update; then
	R=$(D -c '{rows:(.rows|length),text:.statusText,need:.counts.need}')
	rm -f "$V2"
	nmsg plugin "$NOC_ID:link" all changed >/dev/null 2>&1
	if [ "$R" = '{"rows":0,"text":"Update the plugin","need":0}' ] && wait_until 3 status_is live; then
		pass 8 schema-version-mismatch
	else
		fail 8 schema-version-mismatch "$R, then $(D -r .status)"
	fi
else
	rm -f "$V2"
	fail 8 schema-version-mismatch "status $(D -r .status)"
fi
kill "$HOLDER" 2>/dev/null

# ── 9 ── counts and rows for a scripted mix
# Clean slate: only session Default with its first shell, shown.
O=$(send c9-switch "{\"cmd\":\"switch\",\"session\":$DEFAULT}")
for s in $(S '.sessions[]|select(.name!="Default")|.name' | tr -d '"'); do
	timeout 10 "$T" kill session "$s" >/dev/null 2>&1
done
FIRST=$(S --argjson d "$DEFAULT" '[.tabs[]|select(.session==$d)][0].id')
for p in $(S --argjson t "$FIRST" '.panes[]|select(.tab!=$t)|.pane'); do
	timeout 5 "$T" close "$p" >/dev/null 2>&1
done
OUT=$(timeout 10 "$T" new session Mix --cwd "$B/work" --json -- "$FAKE" 2>/dev/null)
W1=$(jq .block <<< "$OUT")
W2=$(new_block Mix "$FAKE")
WK=$(new_block Mix "$FAKE")
UN=$(new_block Mix "$FAKE")
LONG=$(new_block Mix)
LS=$(new_block Mix)
send c9-show-default "{\"cmd\":\"switch\",\"session\":$DEFAULT}" >/dev/null
sleep 1
drive "$W1" p
sleep 1.2
drive "$W2" p
drive "$WK" w
drive "$UN" w
sleep 0.5
drive "$UN" i
drive "$UN" b
timeout 5 "$T" run "$LONG" "sleep 300" >/dev/null 2>&1
timeout 5 "$T" run "$LS" "ls" >/dev/null 2>&1
sleep 10
send c9-sync '{"cmd":"sync"}' >/dev/null
sleep 2.2 # one 2 s service check: the long shell is a row by time, not by event
DM=$(dump)
counts=$(jq -c '.counts|{need,working,unseen,rows}' <<< "$DM")
classes=$(jq -c '[.rows[]|"\(.pane):\(.class):\(.state)"]' <<< "$DM")
expected=$(jq -cn --arg a "$W1:agent:waiting_input" --arg b "$W2:agent:waiting_input" --arg c "$WK:agent:working" \
	--arg d "$UN:agent:idle" --arg e "$LONG:shell:running" '[$a,$b,$c,$d,$e]')
longest=$(jq .longest <<< "$DM")
unseen=$(jq -c --argjson p "$UN" '.rows[]|select(.pane==$p)|.unseen' <<< "$DM")
# The bar's derived model for the same mix: the chip names the longest waiter in its first
# loudness step (under 5 min), +1 for the other, the counts, no failed item.
bm=$(jq -c '.barModel|{pane:.chip.pane,step:.chip.step,plus,working,unseen,failed,look}' <<< "$DM")
bm_want=$(jq -cn --argjson p "$W1" '{pane:$p,step:"outline",plus:1,working:1,unseen:1,failed:false,look:"live"}')
if [ "$counts" = '{"need":2,"working":1,"unseen":1,"rows":5}' ] && [ "$classes" = "$expected" ] && [ "$longest" = "$W1" ] \
	&& [ "$unseen" = true ] && [ "$bm" = "$bm_want" ]; then
	pass 9 counts-and-rows
else
	fail 9 counts-and-rows "counts=$counts rows=$classes expected=$expected longest=$longest(want $W1) bar=$bm want $bm_want"
fi

# ── 10 ── a reload while the old generation's writer is slow (every poke hangs its full 3 s
# while the test Noctalia is stopped): the old generation never writes to the new one's files,
# the new snapshot and command file stay, a command to the new file runs, and the old pair is
# gone once the old writer drained
OLDF=$(snapfile)
OLDSEQ=$(S .seq)
kill -STOP "$NOC_PID"
burst=""
for i in $(seq 1 6); do
	burst="$burst{\"id\":\"r$i\",\"cmd\":\"sync\"}"$'\n'
done
printf '%s' "$burst" >> "$(cmdfile)"
sleep 0.5
timeout 60 "$T" plugin reload noctalia-bridge >/dev/null 2>&1
errs=""
wait_until 10 sh -c "f=\$(python3 '$DEV/snap.py' '$SNAPDIR' main); [ -n \"\$f\" ] && [ \"\$f\" != '$OLDF' ]" || errs="$errs no-new-generation"
NEWF=$(snapfile)
echo '{"id":"r-after","cmd":"sync"}' >> "${NEWF%.json}.cmd"
# Until the old pair is gone: the new files exist, and every snapshot in the new file comes
# from the new generation (its seq counts from 1, the old one's was past $OLDSEQ).
end=$(( $(now_ms) + 40000 ))
seqs=""
while [ "$(now_ms)" -lt "$end" ]; do
	[ -e "$NEWF" ] && [ -e "${NEWF%.json}.cmd" ] || errs="$errs new-pair-missing"
	q=$(jq .seq "$NEWF" 2>/dev/null)
	[ -n "$q" ] && [ "$q" -ge "$OLDSEQ" ] && errs="$errs old-seq-$q-in-new-file"
	seqs="$seqs $q"
	if [ ! -e "$OLDF" ] && [ ! -e "${OLDF%.json}.cmd" ] && [ "$(ls "$SNAPDIR" | grep -c "^$(basename "${OLDF%.json}")")" = 0 ]; then
		# the old writer may still re-create its snapshot while it drains: gone means gone
		# after its last poke
		pgrep -f -- " $(basename "${OLDF%.json}") noctalia msg" >/dev/null || break
	fi
	sleep 0.1
done
kill -CONT "$NOC_PID"
[ ! -e "$OLDF" ] && [ ! -e "${OLDF%.json}.cmd" ] || errs="$errs old-pair-left"
pgrep -f -- " $(basename "${OLDF%.json}") noctalia msg" >/dev/null && errs="$errs old-writer-still-running"
wait_until 10 sh -c "jq -e '.results[]|select(.id==\"r-after\")' '$NEWF'" || errs="$errs r-after:not-run"
[ "$(snapfile)" = "$NEWF" ] || errs="$errs snapfile=$(snapfile)"
jq -e . "$NEWF" >/dev/null 2>&1 || errs="$errs invalid-json"
[ "$(ls "$SNAPDIR" | grep -c '\.tmp$')" = 0 ] || errs="$errs tmp-left"
# Exactly one generation of the main window is left.
[ "$(ls "$SNAPDIR" | grep -c "^$(tern_pid)\.main\..*\.json$")" = 1 ] || errs="$errs generations=$(ls "$SNAPDIR" | tr '\n' ' ')"
BASEF=${NEWF%.json}
if [ -z "$errs" ]; then
	pass 10 reload-with-slow-old-writer
else
	fail 10 reload-with-slow-old-writer "$(tr ' ' '\n' <<< "$errs" | sort -u | tr '\n' ' ') seqs:$seqs"
fi
wait_until 10 status_is live

# ── 12 ── the writer child dies: the next event brings a fresh snapshot within 2 s (S3)
errs=""
writer_of() { pgrep -f -- " $(basename "$1") noctalia msg"; }
OWNER=$(writer_of "$BASEF")
[ -n "$OWNER" ] || errs="$errs no-writer"
kill -9 "$OWNER"
sleep 0.5
drive "$W2" "t Writer test"
t0=$(now_ms)
wait_until 2 sh -c "[ \"\$(jq -r --argjson p $W2 '.panes[]|select(.pane==\$p)|.title' '$(snapfile)')\" = 'Writer test' ]" \
	|| errs="$errs event:no-snapshot-in-2s"
OWNER2=$(writer_of "$BASEF")
[ "$OWNER2" != "$OWNER" ] || errs="$errs writer-not-replaced"
# The other path: a command right after the writer died (the write itself may fail first).
kill -9 "$OWNER2"
echo '{"id":"c12-after-kill","cmd":"sync"}' >> "$(cmdfile)"
wait_until 2 sh -c "jq -e '.results[]|select(.id==\"c12-after-kill\")' '$(snapfile)'" || errs="$errs command:no-snapshot-in-2s"
if [ -z "$errs" ]; then
	pass 12 writer-restarts
else
	fail 12 writer-restarts "$errs"
fi

# Fixture windows: snapshot files owned by a live process of this run that reads no commands.
sleep 600 &
HOLDER=$!
HOLDER_START=$(python3 -c 'import sys; s=open(f"/proc/{sys.argv[1]}/stat").read(); print(s[s.rindex(")")+2:].split()[19])' "$HOLDER")
fixture() { # fixture <key> <pid_start>
	jq -cn --argjson pid "$HOLDER" --argjson start "$2" --arg key "$1" '{v:1, seq:1, at:0, pid:$pid, pid_start:$start,
		window_key:$key, focused:null, hosts:[{id:0,name:"fixture",state:"connected",local:true}],
		sessions:[{id:990000,name:"fixture",host:0,current:true,locked:false}],
		tabs:[{id:990010,session:990000,position:1,title:"fixture",name:null}],
		panes:[{pane:990001,tab:990010,kind:"terminal",title:"fixture",cwd:"/tmp",program:"zsh",parked:false,
			floating:false,busy:false,at_prompt:true,alert:false,exited:null,running:null,last:null,agent:null}],
		results:[]}' > "$SNAPDIR/$HOLDER.$1.$2-1.json"
	: > "$SNAPDIR/$HOLDER.$1.$2-1.cmd"
	nmsg plugin "$NOC_ID:link" all changed >/dev/null 2>&1
}

# ── 13 ── a command nobody answers gets its timeout result with no other state change (S4);
# after a stall far past the deadline (the test Noctalia stopped, like a suspend) the first
# tick still beats the heartbeat other entries wait on, then clears the deadline
fixture deaf "$HOLDER_START"
if wait_until 5 sh -c "[ \"\$(. '$DEV/env.sh'; nmsg plugin $NOC_ID:link all dump >/dev/null; sleep 0.3; jq '.windows|length' '$DUMP')\" = 2 ]"; then
	at0=$(D .at)
	O=$(send c13-deaf '{"cmd":"focus","pane":990001}')
	at1=$(D .at)
	errs=""
	jq -e '.ok==false and .error=="Tern did not answer"' <<< "$O" >/dev/null 2>&1 && [ "$at0" = "$at1" ] \
		|| errs="outcome=$O publish $at0→$at1"
	nmsg plugin "$NOC_ID:link" all send '{"cmd":"focus","pane":990001,"tag":"c13-late"}' >/dev/null 2>&1
	sleep 0.5
	deadline=$(D '.heartbeat.deadline')
	kill -STOP "$NOC_PID"
	sleep 16 # 10 s timeout, then more than 4 s overdue
	kill -CONT "$NOC_PID"
	wait_until 6 sh -c "[ \"\$(. '$DEV/env.sh'; nmsg plugin $NOC_ID:link all dump >/dev/null; sleep 0.3; jq '.heartbeat.deadline' '$DUMP')\" = null ]" \
		|| errs="$errs deadline-not-cleared"
	tick=$(D '.heartbeat.tick')
	[ "$deadline" != null ] && [ -n "$tick" ] && [ "$tick" != null ] && [ "$tick" -gt "$deadline" ] || errs="$errs late-tick=$tick deadline=$deadline"
	late=$(D -c '[.sent[]|select(.tag=="c13-late")][-1].outcome')
	jq -e '.ok==false and .error=="Tern did not answer"' <<< "$late" >/dev/null 2>&1 || errs="$errs late-outcome=$late"
	if [ -z "$errs" ]; then
		pass 13 unanswered-command-times-out
	else
		fail 13 unanswered-command-times-out "$errs"
	fi
else
	fail 13 unanswered-command-times-out "fixture window not live: $(D -c '.windows')"
fi
rm -f "$SNAPDIR/$HOLDER.deaf."*

# ── 14 ── a snapshot whose pid now belongs to another process is not a live window (S6)
fixture stale 1
sleep 1
D1=$(dump)
if [ "$(jq --arg k stale '[.windows[]|select(.key==$k)]|length' <<< "$D1")" = 0 ] && [ "$(jq -r .status <<< "$D1")" = live ]; then
	pass 14 reused-pid-not-live
else
	fail 14 reused-pid-not-live "$(jq -c '{status,windows}' <<< "$D1")"
fi
rm -f "$SNAPDIR/$HOLDER.stale."*
nmsg plugin "$NOC_ID:link" all changed >/dev/null 2>&1

# ── 17 ── an older generation's pair of the main window, left by a load that never cleaned
# up, is ignored by the reader even though its `at` is an hour ahead of the current one (a
# wall clock that stepped back), and deleted by the next load
TP=$(tern_pid)
TSTART=$(pstart "$TP")
OLDGEN=$SNAPDIR/$TP.main.$TSTART-0
jq -cn --argjson pid "$TP" --argjson start "$TSTART" --argjson at "$(( $(date +%s) + 3600 ))" '{v:1, seq:1, at:$at, pid:$pid, pid_start:$start, window_key:"",
	focused:null, hosts:[{id:0,name:"old",state:"connected",local:true}],
	sessions:[{id:992000,name:"old-generation",host:0,current:true,locked:false}],
	tabs:[{id:992010,session:992000,position:1,title:"old",name:null}],
	panes:[{pane:992001,tab:992010,kind:"agent",title:"old",cwd:"/tmp",program:"omp",parked:false,floating:false,
		busy:false,at_prompt:true,alert:false,exited:null,running:null,last:null,
		agent:{state:"waiting_input",since:1,model:null,command:"omp",last_message:"stale"}}],
	results:[]}' > "$OLDGEN.json"
: > "$OLDGEN.cmd"
nmsg plugin "$NOC_ID:link" all changed >/dev/null 2>&1
sleep 1
errs=""
D1=$(dump)
[ "$(jq '[.rows[]|select(.pane==992001)]|length' <<< "$D1")" = 0 ] || errs="$errs old-generation-row-shown"
[ "$(jq --argjson p "$TP" '[.windows[]|select(.pid==$p and .key=="main")]|length' <<< "$D1")" = 1 ] || errs="$errs windows=$(jq -c .windows <<< "$D1")"
timeout 60 "$T" plugin reload noctalia-bridge >/dev/null 2>&1
wait_until 10 sh -c "[ ! -e '$OLDGEN.json' ] && [ ! -e '$OLDGEN.cmd' ]" || errs="$errs old-generation-not-deleted"
if [ -z "$errs" ]; then
	pass 17 old-generation-ignored-and-deleted
else
	fail 17 old-generation-ignored-and-deleted "$errs"
fi
wait_until 10 status_is live

# ── 18 ── a command line without its newline is not run until the newline arrives; an
# over-long line is skipped; a dense batch publishes a few times, not once per command
errs=""
CMDF=$(cmdfile)
printf '%s' '{"id":"c18-partial","cmd":"sync"}' >> "$CMDF"
sleep 1.5
S -e '.results[]|select(.id=="c18-partial")' >/dev/null && errs="$errs ran-without-newline"
printf '\n' >> "$CMDF"
wait_until 3 sh -c "jq -e '.results[]|select(.id==\"c18-partial\")' \"\$(python3 '$DEV/snap.py' '$SNAPDIR' main)\"" || errs="$errs not-run-after-newline"
# A 100 KiB line, its newline coming later, is skipped without a budget trip; the command after
# it runs.
budget0=$(cat "$B"/logs/tern/*.log 2>/dev/null | grep -c 'budget')
head -c 102400 /dev/zero | tr '\0' a >> "$CMDF"
sleep 0.5
printf '\n%s\n' '{"id":"c18-after-long","cmd":"sync"}' >> "$CMDF"
wait_until 3 sh -c "jq -e '.results[]|select(.id==\"c18-after-long\")' \"\$(python3 '$DEV/snap.py' '$SNAPDIR' main)\"" || errs="$errs long-line:next-command-not-run"
[ "$(cat "$B"/logs/tern/*.log 2>/dev/null | grep -c 'budget')" = "$budget0" ] || errs="$errs long-line:budget-warning"
cat "$B"/logs/tern/*.log 2>/dev/null | grep -q 'ignored a command line longer than' || errs="$errs long-line:not-reported"
# 30 commands in one write: a handful of publishes, not 30.
sleep 2
q0=$(S .seq)
burst=""
for i in $(seq 1 30); do
	burst="$burst{\"id\":\"d$i\",\"cmd\":\"sync\"}"$'\n'
done
printf '%s' "$burst" >> "$CMDF"
wait_until 5 sh -c "[ \"\$(jq -r '.results[-1].id' \"\$(python3 '$DEV/snap.py' '$SNAPDIR' main)\")\" = d30 ]" || errs="$errs burst30:not-done"
sleep 1
q1=$(S .seq)
[ $((q1 - q0)) -le 6 ] || errs="$errs burst30:publishes=$((q1 - q0))"
if [ -z "$errs" ]; then
	pass 18 partial-line-waits-for-newline
else
	fail 18 partial-line-waits-for-newline "$errs"
fi

# ── 15 ── the bar model's loudness steps and failed flag, from waits of known age
# (Mix goes first: after check 10's reload its waits predate the bridge and would tie.)
timeout 10 "$T" kill session Mix >/dev/null 2>&1
sleep 1
u0=$(D '.barModel.unseen')
f0=$(D '.barModel.failedCount')
NOW=$(date +%s)
jq -cn --argjson pid "$HOLDER" --argjson start "$HOLDER_START" --argjson now "$NOW" '
	def agent($pane; $tag; $age): {pane:$pane, tab:991010, kind:"agent", title:("\uf02d " + $tag + ": waits"),
		cwd:"/tmp", program:"omp", parked:false, floating:false, busy:false, at_prompt:true, alert:false,
		exited:null, running:null, last:null,
		agent:{state:"waiting_input", since:(if $age == null then null else $now - $age end), model:"Opus 5.5",
			command:"omp", last_message:"?"}};
	{v:1, seq:1, at:$now, pid:$pid, pid_start:$start, window_key:"loud", focused:null,
	 hosts:[{id:0,name:"fixture",state:"connected",local:true}],
	 sessions:[{id:991000,name:"loud",host:0,current:true,locked:false}],
	 tabs:[{id:991010,session:991000,position:1,title:"loud",name:null}],
	 panes:[agent(991001; "THREE"; 180), agent(991002; "NINE"; 540), agent(991003; "TWENTY"; 1200),
		agent(991004; "UNKNOWN"; null),
		{pane:991006, tab:991010, kind:"agent", title:"\uf02d SEEN: finished", cwd:"/tmp", program:"omp",
		 parked:false, floating:false, busy:false, at_prompt:true, alert:true, exited:null, running:null, last:null,
		 agent:{state:"idle", since:($now - 60), model:"Opus 5.5", command:"omp", last_message:"done"}},
		{pane:991005, tab:991010, kind:"terminal", title:"rsync", cwd:"/tmp", program:"zsh", parked:false,
		 floating:false, busy:false, at_prompt:true, alert:true, exited:null, running:null,
		 last:{line:"rsync", status:23, took_ms:100}, agent:null}],
	 results:[]}' > "$SNAPDIR/$HOLDER.loud.$HOLDER_START-1.json"
: > "$SNAPDIR/$HOLDER.loud.$HOLDER_START-1.cmd"
nmsg plugin "$NOC_ID:link" all changed >/dev/null 2>&1
sleep 1
steps=$(D -c '[.barModel.waiters[]|select(.pane>=991001 and .pane<=991004)|"\(.tag):\(.step):\(.age)"]')
want='["UNKNOWN:tint:","TWENTY:solid:20m","NINE:tint:9m","THREE:outline:3m"]'
chip=$(D -r '.barModel.chip.tag')
failed=$(D -r '.barModel.failed')
# One failed and one finished unseen item more than before: both counted, the failure shown.
u1=$(D '.barModel.unseen')
f1=$(D '.barModel.failedCount')
if [ "$steps" = "$want" ] && [ "$chip" = UNKNOWN ] && [ "$failed" = true ] && [ "$u1" = $((u0 + 2)) ] && [ "$f1" = $((f0 + 1)) ]; then
	pass 15 bar-loudness-and-failed
else
	fail 15 bar-loudness-and-failed "steps=$steps want $want chip=$chip failed=$failed unseen $u0→$u1 failedCount $f0→$f1"
fi
rm -f "$SNAPDIR/$HOLDER.loud."*
nmsg plugin "$NOC_ID:link" all changed >/dev/null 2>&1
kill "$HOLDER" 2>/dev/null

# ── 16 ── nobody waits and nothing changes for 30 s: the bar does not render again
nmsg plugin "$NOC_ID:link" all changed >/dev/null 2>&1
sleep 4
r0=$(D '.bar.renders')
need0=$(D '.counts.need')
sleep 30
r1=$(D '.bar.renders')
if [ "$need0" = 0 ] && [ -n "$r0" ] && [ "$r0" != null ] && [ "$r0" = "$r1" ]; then
	pass 16 bar-quiet-30s
else
	fail 16 bar-quiet-30s "need=$need0 renders $r0→$r1"
fi

# ── 19 ── unloading with no writer (it kept dying until the respawn budget was spent) still
# removes this generation's snapshot and command file
errs=""
BASEF=$(snapfile)
BASEF=${BASEF%.json}
for _ in $(seq 1 12); do
	w=$(pgrep -f -- " $(basename "$BASEF") noctalia msg")
	[ -z "$w" ] && sleep 0.5 && w=$(pgrep -f -- " $(basename "$BASEF") noctalia msg")
	[ -z "$w" ] && break
	kill -9 $w
	sleep 0.3
done
pgrep -f -- " $(basename "$BASEF") noctalia msg" >/dev/null && errs="$errs writer-still-respawning"
timeout 30 "$T" plugin unlink noctalia-bridge >/dev/null 2>&1
wait_until 5 sh -c "[ ! -e '$BASEF.json' ] && [ ! -e '$BASEF.cmd' ]" || errs="$errs files-left:$(ls "$SNAPDIR" | tr '\n' ' ')"
timeout 30 "$T" plugin link "$BRIDGE_DIR" >/dev/null 2>&1
wait_until 10 status_is live || errs="$errs not-live-after-relink"
if [ -z "$errs" ]; then
	pass 19 unload-without-writer-removes-files
else
	fail 19 unload-without-writer-removes-files "$errs"
fi

# ── 20 ── a parked pane (no tab, so no session) is listed under "Parked"; no row and no
# group has an empty session name
sleep 600 &
HOLDER=$!
HOLDER_START=$(pstart "$HOLDER")
python3 "$DEV/fixture.py" typical "$HOLDER" "$HOLDER_START" > "$SNAPDIR/$HOLDER.fix.$HOLDER_START-1.json"
: > "$SNAPDIR/$HOLDER.fix.$HOLDER_START-1.cmd"
nmsg plugin "$NOC_ID:link" all changed >/dev/null 2>&1
sleep 1
D1=$(dump)
errs=""
[ "$(jq '[.rows[]|select((.sessionName // "") == "")]|length' <<< "$D1")" = 0 ] || errs="$errs rows-without-session-name:$(jq -c '[.rows[]|select((.sessionName // "") == "")|.pane]' <<< "$D1")"
[ "$(jq '[.panelGroups[]|select((.name // "") == "")]|length' <<< "$D1")" = 0 ] || errs="$errs groups-without-name:$(jq -c .panelGroups <<< "$D1")"
[ "$(jq -r '[.panelGroups[]|select(.parked)][0].name' <<< "$D1")" = Parked ] || errs="$errs no-parked-group:$(jq -c .panelGroups <<< "$D1")"
[ "$(jq -r '[.rows[]|select(.title|test("SPIKE"))][0].sessionName' <<< "$D1")" = parked ] || errs="$errs parked-row-label"
[ "$(jq -r '.panelGroups[-1].name' <<< "$D1")" = Parked ] || errs="$errs parked-not-last"
# Live: a parked agent of the test Tern is a row under "Parked", and jumping to it works
# (Tern's focus deals the parked pane back into a tab).
PK=$(new_block Default "$FAKE")
sleep 1
# The park takes effect at once, but the Carly tool call can block for minutes afterwards:
# bounded, and the snapshot is what tells.
timeout 10 "$B/bin/t" ctl --control "$B/ctl.sock" carly tool lua "{\"code\":\"return cx.layout:park($PK)\"}" >/dev/null 2>&1
wait_until 3 sh -c "jq -e --argjson p $PK '.panes[]|select(.pane==\$p and .tab==null and .parked)' \"\$(python3 '$DEV/snap.py' '$SNAPDIR' main)\"" || errs="$errs not-parked"
sleep 0.5
[ "$(D -r --argjson p "$PK" '[.rows[]|select(.pane==$p)][0].sessionName')" = parked ] || errs="$errs live-parked-label"
O=$(send c20-focus-parked "{\"cmd\":\"focus\",\"pane\":$PK}")
[ "$(jq -r .ok <<< "$O")" = true ] || errs="$errs focus:$O"
wait_until 3 sh -c "jq -e --argjson p $PK '.focused==\$p and (.panes[]|select(.pane==\$p)|.tab!=null)' \"\$(python3 '$DEV/snap.py' '$SNAPDIR' main)\"" || errs="$errs focus:not-shown"
if [ -z "$errs" ]; then
	pass 20 parked-pane-labelled
else
	fail 20 parked-pane-labelled "$errs"
fi
rm -f "$SNAPDIR/$HOLDER.fix."*
kill "$HOLDER" 2>/dev/null
nmsg plugin "$NOC_ID:link" all changed >/dev/null 2>&1

# ── 21 ── 32 `tail` results of a pane full of 200-character multi-byte lines: every snapshot
# written stays within 256 KiB and is valid JSON, older results lose their lines
# ("lines_dropped"), the newest keeps them. Each line is 50 cells of a letter and three
# four-byte combining marks (U+1D167), so 20 whole lines of 200 characters (650 bytes) fit on
# the test window's screen; 32 such results are about 350 KiB.
errs=""
BIG=$(new_block Default)
sleep 2.5
timeout 5 "$T" run "$BIG" "clear; python3 -c '[print((chr(0x41 + i % 26) + chr(0x1D167) * 3) * 50) for i in range(30)]'" >/dev/null 2>&1
sleep 1.5
SNAP=$(snapfile)
python3 - "$SNAP" 15 > "$B/c21.watch" <<'PY' &
import json, sys, time
path, secs = sys.argv[1], float(sys.argv[2])
end = time.time() + secs
last, biggest, bad, seen = None, 0, 0, 0
while time.time() < end:
    try:
        data = open(path, "rb").read()
    except OSError:
        time.sleep(0.005)
        continue
    if data != last:
        last = data
        seen += 1
        biggest = max(biggest, len(data))
        try:
            json.loads(data)
        except ValueError:
            bad += 1
    time.sleep(0.005)
print(json.dumps({"seen": seen, "biggest": biggest, "bad": bad}))
PY
WATCH=$!
sleep 0.5
burst=""
for i in $(seq 1 32); do
	burst="$burst{\"id\":\"t$i\",\"cmd\":\"tail\",\"pane\":$BIG,\"lines\":20}"$'\n'
done
printf '%s' "$burst" >> "$(cmdfile)"
wait "$WATCH"
W=$(cat "$B/c21.watch")
[ "$(jq .bad <<< "$W")" = 0 ] || errs="$errs invalid-json:$W"
[ "$(jq .biggest <<< "$W")" -le 262144 ] || errs="$errs too-big:$W"
[ "$(jq .seen <<< "$W")" -ge 2 ] || errs="$errs no-snapshots-seen:$W"
[ "$(S -r '.results[-1].id')" = t32 ] || errs="$errs last=$(S -r '.results[-1].id')"
[ "$(S '.results[-1].lines|length')" -gt 0 ] || errs="$errs newest-without-lines"
[ "$(S '[.results[]|select(.lines_dropped)]|length')" -gt 0 ] || errs="$errs nothing-dropped(size limit never reached?)"
problems=$(python3 "$DEV/validate.py" "$(snapfile)" 2>&1) || errs="$errs validate:$problems"
# The bridge logs how many whole-body encodes a trimmed publish took: at most 3.
encodes=$(cat "$B"/logs/tern/*.log 2>/dev/null | grep -oE 'snapshot trimmed with[[:space:]]+[0-9]+' | grep -oE '[0-9]+$' | sort -n | tail -1)
[ -n "$encodes" ] && [ "$encodes" -le 3 ] || errs="$errs body-encodes=${encodes:-none-logged}"
# The publish path in memory (dev/bridge-fixture.lua, fake tern API): an oversized state whose
# only change is trimmed away writes nothing, a forced or restarted writer still gets the state,
# a refused state warns once per transition.
fixture=$(lua5.4 "$DEV/bridge-fixture.lua" "$BRIDGE_DIR/window.luau" 2>&1) \
	|| errs="$errs bridge-fixture:$(grep -v '^PASS' <<< "$fixture" | tr '\n' ';')"
# An unchanged state is not trimmed again: with the window shown its 2 s timer publishes, and
# with nothing changed that is one encode, no trimming, no write.
show
sleep 3
trims0=$(cat "$B"/logs/tern/*.log 2>/dev/null | grep -c 'snapshot trimmed with')
seqA=$(S .seq)
mtimeA=$(stat -c %Y.%N "$(snapfile)" 2>/dev/null)
sleep 6
trims1=$(cat "$B"/logs/tern/*.log 2>/dev/null | grep -c 'snapshot trimmed with')
[ "$trims1" = "$trims0" ] && [ "$(S .seq)" = "$seqA" ] && [ "$(stat -c %Y.%N "$(snapfile)" 2>/dev/null)" = "$mtimeA" ] \
	|| errs="$errs unchanged-state-retrimmed:trims $trims0→$trims1 seq $seqA→$(S .seq)"
timeout 5 "$T" close "$BIG" >/dev/null 2>&1
# 40 panes whose titles are 4 KiB each (set by OSC 2 before a long command): titles are cut
# to 300 characters and no snapshot on disk ever exceeds 256 KiB.
python3 - "$(snapfile)" 40 > "$B/c21b.watch" <<'PY' &
import json, sys, time
path, secs = sys.argv[1], float(sys.argv[2])
end = time.time() + secs
last, biggest, bad, seen = None, 0, 0, 0
while time.time() < end:
    try:
        data = open(path, "rb").read()
    except OSError:
        time.sleep(0.005)
        continue
    if data != last:
        last = data
        seen += 1
        biggest = max(biggest, len(data))
        try:
            json.loads(data)
        except ValueError:
            bad += 1
    time.sleep(0.005)
print(json.dumps({"seen": seen, "biggest": biggest, "bad": bad}))
PY
WATCH=$!
LONG=()
for i in $(seq 1 40); do
	LONG+=("$(new_block Default)")
done
# One of them in a real folder whose path is over 400 characters: it must arrive whole.
DEEP=$B/work
for i in $(seq 1 9); do
	DEEP=$DEEP/folder-with-a-rather-long-name-to-make-a-deep-path-$i
done
mkdir -p "$DEEP"
DEEPP=$(timeout 10 "$T" new tab Default --cwd "$DEEP" --json 2>/dev/null | jq .block)
LONG+=("$DEEPP")
sleep 2.5
for p in "${LONG[@]}"; do
	timeout 5 "$T" run "$p" "printf '\\033]2;%s\\007' \"\$(python3 -c 'print(\"T\" * 4096)')\"; sleep 600" >/dev/null 2>&1
done
wait "$WATCH"
W=$(cat "$B/c21b.watch")
[ "$(jq .bad <<< "$W")" = 0 ] && [ "$(jq .biggest <<< "$W")" -le 262144 ] || errs="$errs long-titles:$W"
[ "$(S '[.panes[]|select((.title|length) == 300)]|length')" -ge 40 ] || errs="$errs long-titles-not-cut-or-not-set:$(S '[.panes[]|.title|length]|max')"
[ "$(S -r --argjson p "$DEEPP" '.panes[]|select(.pane==$p)|.cwd')" = "$DEEP" ] && [ "${#DEEP}" -gt 400 ] \
	|| errs="$errs deep-cwd:${#DEEP}-chars-got-$(S -r --argjson p "$DEEPP" '.panes[]|select(.pane==$p)|.cwd|length')"
problems=$(python3 "$DEV/validate.py" "$(snapfile)" 2>&1) || errs="$errs validate-long-titles:$problems"
for p in "${LONG[@]}"; do
	timeout 5 "$T" close "$p" >/dev/null 2>&1
done
if [ -z "$errs" ]; then
	pass 21 snapshot-size-limit
else
	fail 21 snapshot-size-limit "$errs"
fi

# ── 22 ── the panel's fold levels in memory (dev/panel-fixture.lua: lib/panelmodel.luau on
# dev/fixture.py's lists): everything shown while it fits, idle agents folded one row later,
# crowded past that; the level ignores the filter and the user's folds, which stick.
if out=$(lua5.4 "$DEV/panel-fixture.lua" "$(dirname "$DEV")" 2>&1); then
	pass 22 panel-fold-levels
else
	fail 22 panel-fold-levels "$(grep -v -e '^PASS' -e '^INFO' <<< "$out" | tr '\n' ';')"
fi

# ── Noctalia log: no warning or error from this plugin, its UI tree or its colour roles
problems=$(noc_log_problems)
if [ -z "$problems" ]; then
	pass log noctalia-log-clean
else
	fail log noctalia-log-clean "$(sort <<< "$problems" | sed 's/^[0-9: .-]*//' | uniq -c | head -5 | tr '\n' ';')"
fi

# ── Tern log: no handler failure or budget trip anywhere in the run; bridge ready
LOG_HITS=$(grep -hE 'plugin handler failed|exceeded its budget|window entry failed to load' "$B"/logs/tern/*.log 2>/dev/null | wc -l)
LIST=$(timeout 20 "$T" plugin list 2>/dev/null | grep '^noctalia-bridge ')
if [ "$LOG_HITS" = 0 ] && [[ "$LIST" == *"window  ready" ]]; then
	pass log bridge-ready-and-log-clean
else
	fail log bridge-ready-and-log-clean "hits=$LOG_HITS list=$LIST"
fi

[ "$FAILS" = 0 ]
