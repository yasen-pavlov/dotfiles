#!/bin/bash
# keys.sh: every key of the panel and sheet maps, sent as real key events to the nested
# compositor (wtype with its runtime directory, never the desktop's), and jumps from the chip
# (a real pointer click through vpointer.py), the panel and the sheet. One PASS/FAIL line per
# key; exit status 1 on any FAIL. Needs the harness up (up.sh); uses the live test Tern.
set -u
. "$(dirname "$0")/env.sh"
T=$B/bin/t
FAILS=0
pass() { echo "PASS $1"; }
fail() {
	echo "FAIL $1: $2"
	FAILS=$((FAILS + 1))
}
now_ms() { echo $(( ${EPOCHREALTIME/./} / 1000 )); }
wait_until() {
	local deadline=$(( $(now_ms) + $1 * 1000 ))
	shift
	until "$@" >/dev/null 2>&1; do
		[ "$(now_ms)" -ge "$deadline" ] && return 1
		sleep 0.1
	done
}
K() { env XDG_RUNTIME_DIR="$RUN" WAYLAND_DISPLAY="$(nested_wayland)" wtype "$@"; sleep 0.25; }
P() { env XDG_RUNTIME_DIR="$RUN" WAYLAND_DISPLAY="$(nested_wayland)" python3 "$DEV/vpointer.py" "$@"; }
snapfile() { python3 "$DEV/snap.py" "$SNAPDIR" main; }
S() { jq -c "$@" "$(snapfile)" 2>/dev/null; }
# "Nothing was sent" is asserted on the command file itself, not on the newest result: a result
# still in flight (the sync every panel opening sends) must not look like a sent command.
cmdfile() { local s; s=$(snapfile); echo "${s%.json}.cmd"; }
# sent <regex>: how many commands whose `cmd` matches have been appended to the command file.
sent() { jq -c --arg re "$1" 'select(.cmd|test($re))' "$(cmdfile)" 2>/dev/null | wc -l; }
DESTRUCTIVE='^(interrupt|stop|close|start)$'
ANY='.'
# settle: wait until the last command appended has its result in the snapshot (at most 5 s).
settle() {
	local id
	id=$(tail -n 1 "$(cmdfile)" 2>/dev/null | jq -r '.id // empty' 2>/dev/null)
	[ -z "$id" ] && return 0
	wait_until 5 sh -c "jq -e --arg id '$id' '.results[]|select(.id==\$id)' \"\$(python3 '$DEV/snap.py' '$SNAPDIR' main)\""
}
DUMP=$SNAPDIR/noctalia-state.json
D() {
	rm -f "$DUMP"
	nmsg plugin "$NOC_ID:link" all dump >/dev/null 2>&1
	wait_until 3 test -s "$DUMP"
	jq -c "$@" "$DUMP"
}
view() { D ".panelView.$1"; }
sview() { D ".sheetView.$1"; }
is() { [ "$($1 "$2")" = "$3" ]; } # is view|sview <field> <json value>
state_of() { S --argjson p "$1" '.panes[]|select(.pane==$p)|.agent.state' | tr -d '"'; }
drive() {
	timeout 5 "$T" send "$1" text "$2" >/dev/null 2>&1
	timeout 5 "$T" send "$1" keys Enter >/dev/null 2>&1
}
new_block() {
	timeout 10 "$T" new tab "$1" --cwd "$B/work" --json ${2:+-- "$2"} 2>/dev/null | jq .block
}
tern_pid() { S .pid; }
hide() {
	hc dispatch "hl.dsp.window.move({ workspace = '2', follow = false, window = 'class:so.stencil.tern' })" >/dev/null
	hc dispatch "hl.dsp.focus({ workspace = '1' })" >/dev/null
	sleep 0.3
}
raised() { [ "$(hc -j activewindow | jq .pid)" = "$(tern_pid)" ]; }
focused_is() { [ "$(S .focused)" = "$1" ]; }
close_panels() {
	nmsg panel-close >/dev/null 2>&1
	sleep 0.3
}

# ── setup: a session of fake agents in every state the maps act on ─────────────────────
FAKE=$DEV/fake-agent.sh
rm -f "$SNAPDIR"/*.json.tmp
for f in "$SNAPDIR"/[0-9]*.json; do
	pid=${f##*/}
	pid=${pid%%.*}
	[ "$pid" != "$(hc -j clients | jq -r '.[]|select(.class=="so.stencil.tern")|.pid' | head -1)" ] && rm -f "$f" "${f%.json}.cmd"
done
for s in $(S '.sessions[]|select(.name!="Default")|.name' | tr -d '"'); do
	timeout 10 "$T" kill session "$s" >/dev/null 2>&1
done
OUT=$(timeout 10 "$T" new session Keys --cwd "$B/work" --json -- "$FAKE" 2>/dev/null)
KEYS=$(jq .session <<< "$OUT")
W1=$(jq .block <<< "$OUT")
W2=$(new_block Keys "$FAKE")
WK=$(new_block Keys "$FAKE")
UN=$(new_block Keys "$FAKE")
QU=$(new_block Keys "$FAKE")
SH=$(new_block Keys)
# A parked agent: no tab, listed under "Parked".
PK=$(new_block Keys "$FAKE")
sleep 0.5
# The park takes effect at once, but the Carly tool call can block for minutes afterwards:
# bounded, and the snapshot is what tells.
timeout 10 "$B/bin/t" ctl --control "$B/ctl.sock" carly tool lua "{\"code\":\"return cx.layout:park($PK)\"}" >/dev/null 2>&1
wait_until 5 sh -c "jq -e --argjson p $PK '.panes[]|select(.pane==\$p and .tab==null)' \"\$(python3 '$DEV/snap.py' '$SNAPDIR' main)\""
DEFAULT=$(S '.sessions[]|select(.name=="Default")|.id')
nmsg plugin "$NOC_ID:link" all send "{\"cmd\":\"switch\",\"session\":$DEFAULT}" >/dev/null
sleep 2
drive "$W1" p
sleep 1.2
drive "$W2" p
drive "$WK" w
drive "$UN" w
sleep 0.4
drive "$UN" i
drive "$UN" b
timeout 5 "$T" run "$SH" "sleep 600" >/dev/null 2>&1
sleep 6.5
nmsg plugin "$NOC_ID:link" all send '{"cmd":"sync"}' >/dev/null
sleep 2.5 # the service's 2 s check makes the long-running shell a row
if [ "$(D '.counts|{need,working,unseen}')" != '{"need":2,"working":1,"unseen":1}' ]; then
	echo "FAIL setup: $(D -c '.counts')"
	exit 1
fi

# ── panel ───────────────────────────────────────────────────────────────────────────
close_panels
# The first key right after the IPC open reaches the panel.
nmsg panel-open "$NOC_ID:panel" >/dev/null
K -k Down
wait_until 3 is view open true
is view selected "\"card:$W2\"" && pass "panel first key right after opening" || fail "panel first key" "$(view selected)"
close_panels
# x pressed while another key (Down) is held: releasing Down does not make the question
# confirmable; only the release of x does. Enter then cancels and nothing reaches Tern.
nmsg panel-open "$NOC_ID:panel" >/dev/null
wait_until 3 is view open true
settle
d0=$(sent "$DESTRUCTIVE")
K -P Down -s 300 -P x -s 300 -p Down -s 2500 -p x &
HOLD=$!
sleep 2
mid=$(D -c '.panelView.ask|{kind,pane,ready}')
wait "$HOLD"
sleep 0.3
after=$(D -c '.panelView.ask|{ready}')
K -k Return
sleep 1
[ "$mid" = "{\"kind\":\"interrupt\",\"pane\":$W2,\"ready\":false}" ] && [ "$after" = '{"ready":true}' ] \
	&& [ "$(D -r '.panelView.ask')" = null ] && [ "$(sent "$DESTRUCTIVE")" = "$d0" ] && [ "$(state_of "$W2")" = waiting_input ] \
	&& pass "panel x asked while Down is held: releasing Down does not arm the confirm" \
	|| fail "panel other key released" "while held $mid, after x released $after, ask $(view ask), destructive sent $d0→$(sent "$DESTRUCTIVE"), state $(state_of "$W2")"
close_panels
nmsg panel-open "$NOC_ID:panel" >/dev/null
wait_until 3 is view open true
is view selected "\"card:$W1\"" && pass "panel opens on the longest waiter" || fail "panel open" "$(view selected)"
K -k Down
is view selected "\"card:$W2\"" && pass "panel Down" || fail "panel Down" "$(view selected)"
K -k Up
is view selected "\"card:$W1\"" && pass "panel Up" || fail "panel Up" "$(view selected)"
K j
is view selected "\"card:$W2\"" && pass "panel j" || fail "panel j" "$(view selected)"
K k
is view selected "\"card:$W1\"" && pass "panel k" || fail "panel k" "$(view selected)"
K й
is view selected "\"card:$W2\"" && pass "panel й (j on the Bulgarian phonetic layout)" || fail "panel й" "$(view selected)"
K к
is view selected "\"card:$W1\"" && pass "panel к (k)" || fail "panel к" "$(view selected)"
K -k Tab
is view selected "\"card:$W2\"" && pass "panel Tab (next waiting)" || fail "panel Tab" "$(view selected)"
K -k Tab
is view selected "\"row:$UN\"" && pass "panel Tab (then unseen)" || fail "panel Tab unseen" "$(view selected)"
K -M shift -k Tab -m shift
is view selected "\"card:$W2\"" && pass "panel Shift+Tab" || fail "panel Shift+Tab" "$(view selected)"
# Space on a row folds or shows its session's quiet agent (QU). Everything fits here (level
# open), so it starts shown: one Space folds it (the user's choice), a second shows it again.
# listed_in <field> <session>: the session is listed under .panelView.<field>.
listed_in() { [ "$(D --argjson s "$2" ".panelView.$1|any(.[]?; . == \$s)")" = true ]; }
K -k Tab
lvl=$(view level)
listed_in quietShown "$KEYS" && before=shown || before=folded
K -k space
listed_in quietFolded "$KEYS" && listed_in folds.folded "$KEYS" && after1=folded || after1=shown
K -k space
listed_in quietShown "$KEYS" && listed_in folds.shown "$KEYS" && after2=shown || after2=folded
[ "$lvl" = '"open"' ] && [ "$before" = shown ] && [ "$after1" = folded ] \
	&& pass "panel Space folds a shown session (level open)" \
	|| fail "panel Space fold" "level $lvl, before $before, after one Space $after1"
[ "$after2" = shown ] && pass "panel Space shows it again" || fail "panel Space again" "after two Spaces $after2"
# l on the running shell.
for _ in 1 2 3 4 5 6 7 8; do
	is view selected "\"row:$SH\"" && break
	K -k Down
done
K l
wait_until 5 sh -c "[ \"\$(. '$DEV/env.sh'; nmsg plugin $NOC_ID:link all dump >/dev/null; sleep 0.3; jq -r '.panelView.lines.count // 0' '$DUMP')\" -gt 0 ]" \
	&& pass "panel l (last lines)" || fail "panel l" "$(view lines)"
K -M shift l -m shift
wait_until 5 sh -c "[ \"\$(. '$DEV/env.sh'; nmsg plugin $NOC_ID:link all dump >/dev/null; sleep 0.3; jq -r '.panelView.lines.count // 0' '$DUMP')\" -gt 0 ]" \
	&& pass "panel Shift+L (read the lines again)" || fail "panel Shift+L" "$(view lines)"
K l
[ "$(D -r '.panelView.lines')" = null ] && pass "panel l again folds the lines" || fail "panel l again" "$(view lines)"
# x on the working agent: asks, x again interrupts.
for _ in 1 2 3 4 5 6 7 8; do
	is view selected "\"row:$WK\"" && break
	K -k Up
done
K x
[ "$(D -r '.panelView.ask.kind')" = interrupt ] && pass "panel x asks" || fail "panel x" "$(view ask)"
# Enter cancels the question and nothing reaches Tern.
d0=$(sent "$DESTRUCTIVE")
K -k Return
sleep 1.5
[ "$(D -r '.panelView.ask')" = null ] && [ "$(sent "$DESTRUCTIVE")" = "$d0" ] && [ "$(state_of "$WK")" = working ] \
	&& pass "panel Enter cancels a question, no command sent" \
	|| fail "panel Enter cancel" "ask $(view ask) destructive sent $d0→$(sent "$DESTRUCTIVE") state $(state_of "$WK")"
# A held x (the compositor's auto-repeat) asks once and never confirms.
K -P x -s 1500 -p x
sleep 0.5
[ "$(D -r '.panelView.ask.kind')" = interrupt ] && [ "$(D -r '.panelView.ask.sent')" = false ] && [ "$(state_of "$WK")" = working ] \
	&& pass "panel held x does not confirm" || fail "panel held x" "ask $(view ask) state $(state_of "$WK")"
K x
wait_until 5 sh -c "[ \"\$(jq -r --argjson p $WK '.panes[]|select(.pane==\$p)|.agent.state' \"\$(python3 $DEV/snap.py $SNAPDIR main)\")\" = exited ]" \
	&& pass "panel x again interrupts" || fail "panel x again" "state $(state_of "$WK")"
# Shift+X on the unseen agent: asks, again stops it.
for _ in 1 2 3 4 5 6 7 8; do
	is view selected "\"row:$UN\"" && break
	K -k Down
done
K -M shift x -m shift
[ "$(D -r '.panelView.ask.kind')" = stop ] && pass "panel Shift+X asks" || fail "panel Shift+X" "$(view ask)"
K -M shift x -m shift
wait_until 5 sh -c "! jq -e --argjson p $UN '.panes[]|select(.pane==\$p)' \"\$(python3 $DEV/snap.py $SNAPDIR main)\"" \
	&& pass "panel Shift+X again stops" || fail "panel Shift+X again" "pane $UN still there"
# Shift+R: a fresh snapshot (a sync is sent and answered).
s0=$(sent '^sync$')
K -M shift r -m shift
wait_until 5 sh -c "[ \"\$(. '$DEV/env.sh'; s=\$(python3 '$DEV/snap.py' '$SNAPDIR' main); jq -c 'select(.cmd==\"sync\")' \"\${s%.json}.cmd\" | wc -l)\" -gt $s0 ]" && settle \
	&& pass "panel Shift+R (sync)" || fail "panel Shift+R" "no sync sent ($s0→$(sent '^sync$'))"
# Shift+R with Shift released before R (R's release then arrives as plain r), then Shift+R
# twice the usual way: the plugin syncs for every press it gets. Noctalia 5.7.0 itself keeps
# the chord marked down until a release arrives as that same chord, and swallows its presses
# until then: here the second press. Expected: two syncs (first and third press).
settle
s0=$(sent '^sync$')
K -M shift -P r -m shift -p r
K -M shift r -m shift
K -M shift r -m shift
sleep 1
new=$(( $(sent '^sync$') - s0 ))
settle
[ "$new" = 2 ] && pass "panel Shift+R after a Shift-first release keeps working (two syncs)" || fail "panel Shift+R after Shift-first release" "$new syncs sent"
# / opens the filter, typing filters.
K -k slash
K zz
[ "$(D -r '.panelView.filter')" = zz ] && pass "panel / filter" || fail "panel /" "$(view filter)"
close_panels
# Text keys typed into the filter only type: no question, no move, no fold, nothing sent.
hide
nmsg panel-open "$NOC_ID:panel" >/dev/null
wait_until 3 is view open true
sleep 0.5
fold0=$(D -c '.panelView|{folds,level}')
settle
n0=$(sent "$ANY")
K -k slash
K x
# Filtering itself moves the selection to the first match; j and k must not move it further.
selx=$(D -r '.panelView.selected')
K jkln
K ьйклн
sleep 1
got=$(D -c '.panelView|{filter,ask,lines,mode,folds,level}')
want=$(jq -cn --argjson u "$fold0" '{filter:"xjklnьйклн",ask:null,lines:null,mode:"list",folds:$u.folds,level:$u.level}')
sel=$(D -r '.panelView.selected')
first=$(D -r '.panelView.first')
{ [ "$sel" = "$first" ] || { [ "$first" = null ] && [ "$sel" = "$selx" ]; }; } && [ "$got" = "$want" ] && [ "$(sent "$ANY")" = "$n0" ] \
	&& pass "panel filter: typed xjkln ьйклн only types" \
	|| fail "panel filter typing" "$got want $want, selected $sel (first $first, after x $selx), commands sent $n0→$(sent "$ANY")"
close_panels
# The same in the new-agent form's prompt: x, n and l type, nothing starts or leaves the form.
nmsg panel-open "$NOC_ID:panel" >/dev/null
wait_until 3 is view open true
sleep 0.8
K n
sleep 0.5
settle
n0=$(sent "$ANY")
K "fix x then n and l ьнл"
sleep 1
got=$(D -c '.panelView|{mode,prompt,ask}')
[ "$got" = '{"mode":"form","prompt":"fix x then n and l ьнл","ask":null}' ] && [ "$(sent "$ANY")" = "$n0" ] \
	&& pass "panel form prompt: typed x n l (and ь н л) only type" || fail "panel form typing" "$got, commands sent $n0→$(sent "$ANY")"
close_panels
# n: the form; Shift+Tab goes back to the list; Ctrl+Enter starts and stays without raising
# Tern. (Hide Tern first: moving it takes the keyboard from an open panel.)
hide
nmsg panel-open "$NOC_ID:panel" >/dev/null
wait_until 3 is view open true
K n
[ "$(D -r '.panelView.mode')" = form ] && pass "panel n (new agent form)" || fail "panel n" "$(view mode)"
K -M shift -k Tab -m shift
[ "$(D -r '.panelView.mode')" = list ] && pass "panel form Shift+Tab back to the list" || fail "panel form Shift+Tab" "$(view mode)"
K n
agents() { S '[.panes[]|select(.agent!=null)|.pane]|sort'; }
new_agent() { # new_agent <agents before> -> the pane that is new since
	jq -n --argjson a "$1" --argjson b "$(agents)" '($b - $a)[0] // empty'
}
before=$(agents)
K w
K -M ctrl -k Return -m ctrl
wait_until 6 sh -c "[ -n \"\$(. '$DEV/env.sh'; jq -n --argjson a '$before' --argjson b \"\$(jq -c '[.panes[]|select(.agent!=null)|.pane]|sort' \"\$(python3 $DEV/snap.py $SNAPDIR main)\")\" '(\$b - \$a)[0] // empty')\" ]"
NEW1=$(new_agent "$before")
sleep 1
[ -n "$NEW1" ] && [ "$(D -r '.panelView.mode')" = list ] && is view open true && ! raised \
	&& pass "panel form Ctrl+Enter (start and stay, Tern not raised)" \
	|| fail "panel form Ctrl+Enter" "new $NEW1 mode $(view mode) open $(view open) active $(hc -j activewindow | jq .pid)"
wait_until 5 sh -c "[ \"\$(jq -r --argjson p $NEW1 '.panes[]|select(.pane==\$p)|.agent.state' \"\$(python3 $DEV/snap.py $SNAPDIR main)\")\" = working ]" \
	&& pass "panel form prompt submitted" || fail "panel form prompt" "state $(state_of "$NEW1")"
# Enter in the form: start and jump. (Hide Tern first: moving it takes the keyboard from an
# open panel.)
close_panels
hide
nmsg panel-open "$NOC_ID:panel" >/dev/null
wait_until 3 is view open true
K n
before=$(agents)
K -k Return
wait_until 6 sh -c "[ -n \"\$(jq -n --argjson a '$before' --argjson b \"\$(jq -c '[.panes[]|select(.agent!=null)|.pane]|sort' \"\$(python3 $DEV/snap.py $SNAPDIR main)\")\" '(\$b - \$a)[0] // empty')\" ]"
NEW2=$(new_agent "$before")
wait_until 5 focused_is "$NEW2" && wait_until 3 raised && is view open false \
	&& pass "panel form Enter (start and jump)" || fail "panel form Enter" "focused $(S .focused) want $NEW2"
# Esc closes.
nmsg panel-open "$NOC_ID:panel" >/dev/null
wait_until 3 is view open true
K -k Escape
wait_until 3 is view open false && pass "panel Esc closes" || fail "panel Esc" "still open"
# Enter jumps to the selected (longest) waiter and raises Tern.
hide
nmsg panel-open "$NOC_ID:panel" >/dev/null
wait_until 3 is view open true
K -k Return
wait_until 5 focused_is "$W1" && wait_until 3 raised && pass "panel Enter jumps and raises" \
	|| fail "panel Enter" "focused $(S .focused) want $W1, active $(hc -j activewindow | jq .pid)"

# ── Space on the Parked group (level open: its agent starts shown) ─────────────────────
# Header Space folds it, header Space shows it again, Space on the parked row folds it.
close_panels
nmsg panel-open "$NOC_ID:panel" >/dev/null
wait_until 3 is view open true
for _ in $(seq 1 20); do
	is view selected '"session:parked"' && break
	K -k Down
done
listed_in quietShown '"parked"' && p0=shown || p0=folded
K -k space
listed_in quietFolded '"parked"' && p1=folded || p1=shown
K -k space
listed_in quietShown '"parked"' && p2=shown || p2=folded
K -k Down
onrow=$(view selected)
K -k space
listed_in quietFolded '"parked"' && p3=folded || p3=shown
[ "$p0" = shown ] && [ "$p1" = folded ] && [ "$p2" = shown ] && [ "$onrow" = "\"row:$PK\"" ] && [ "$p3" = folded ] \
	&& pass "panel Space on the Parked header folds and shows it, on its row folds it" \
	|| fail "panel Space parked" "start $p0, header Space $p1, again $p2, then on $onrow (want row:$PK), row Space $p3"
close_panels

# ── pointer over a row: the row's hover arrives (it shows the row's action buttons) ───────
close_panels
nmsg panel-open "$NOC_ID:panel" >/dev/null
wait_until 3 is view open true
sleep 0.5
# Step down the middle of the panel until a row reports the hover, then check that the pane
# it names is a listed row.
read -r PX PY PH <<< "$(hc -j layers | jq -r '[..|objects|select(.namespace?=="noctalia-panel")][0]|"\(.x + (.w/2|floor)) \(.y) \(.h)"')"
hovered=null
for f in 3 4 5 6; do
	P move "$PX" $(( PY + PH * f / 16 ))
	sleep 0.2
	P move $(( PX + 2 )) $(( PY + PH * f / 16 + 2 ))
	sleep 0.4
	hovered=$(D -r '.panelView.hoverPane')
	[ "$hovered" != null ] && break
done
[ "$hovered" != null ] && D -e --argjson p "$hovered" '[.rows[]|select(.pane==$p)]|length==1' >/dev/null \
	&& pass "panel row hover arrives (pointer over a row)" || fail "panel row hover" "hoverPane $hovered"
# Onto the panel's header: the row's hover-leave clears its highlight and buttons.
P move "$PX" $(( PY + 20 ))
sleep 0.4
[ "$(D -r '.panelView.hoverPane')" = null ] && pass "panel row hover-leave clears the row" \
	|| fail "panel row hover-leave" "hoverPane $(D -r '.panelView.hoverPane')"
P move 5 1190
close_panels

# ── sheet ───────────────────────────────────────────────────────────────────────────
close_panels
nmsg panel-toggle "$NOC_ID:sheet" >/dev/null
K -k Tab
wait_until 3 is sview open true
is sview pane "$W2" && pass "sheet first key right after opening" || fail "sheet first key" "$(sview pane)"
close_panels
nmsg panel-toggle "$NOC_ID:sheet" >/dev/null
wait_until 3 is sview open true
is sview pane "$W1" && pass "sheet opens on the longest waiter" || fail "sheet open" "$(sview pane)"
K -k Tab
is sview pane "$W2" && pass "sheet Tab" || fail "sheet Tab" "$(sview pane)"
K -M shift -k Tab -m shift
is sview pane "$W1" && pass "sheet Shift+Tab" || fail "sheet Shift+Tab" "$(sview pane)"
K j
is sview pane "$W2" && pass "sheet j" || fail "sheet j" "$(sview pane)"
K k
is sview pane "$W1" && pass "sheet k" || fail "sheet k" "$(sview pane)"
K -k Down
is sview pane "$W2" && pass "sheet Down" || fail "sheet Down" "$(sview pane)"
K -k Up
is sview pane "$W1" && pass "sheet Up" || fail "sheet Up" "$(sview pane)"
K -k Escape
wait_until 3 is sview open false && pass "sheet Esc closes" || fail "sheet Esc" "still open"
hide
nmsg panel-toggle "$NOC_ID:sheet" >/dev/null
wait_until 3 is sview open true
K -k Tab
K -k Return
wait_until 5 focused_is "$W2" && wait_until 3 raised && pass "sheet Enter jumps and raises" \
	|| fail "sheet Enter" "focused $(S .focused) want $W2"
# Tern was just raised: hide it again. With a Tern window active under the sheet, the key
# after a key held for 1.5 s does not reach the sheet in the nested compositor.
hide
nmsg panel-toggle "$NOC_ID:sheet" >/dev/null
wait_until 3 is sview open true
K -k Tab
# x held (the compositor's auto-repeat): asks once and never confirms; x again confirms.
K -P x -s 1500 -p x
sleep 0.5
[ "$(D -r '.sheetView.ask.pane')" = "$W2" ] && [ "$(D -r '.sheetView.ask.sent')" = false ] && [ "$(state_of "$W2")" = waiting_input ] \
	&& pass "sheet x asks; held, it does not confirm" || fail "sheet held x" "ask $(sview ask) state $(state_of "$W2")"
K x
wait_until 5 sh -c "[ \"\$(jq -r --argjson p $W2 '.panes[]|select(.pane==\$p)|.agent.state' \"\$(python3 $DEV/snap.py $SNAPDIR main)\")\" = exited ]" \
	&& pass "sheet x again interrupts" || fail "sheet x again" "state $(state_of "$W2")"
close_panels

# ── the Bulgarian phonetic keysyms of the other letter keys ─────────────────────────────
# NEW1 still works (its prompt "w" made it working); л ь Shift+ь н Shift+р are l x Shift+X n
# Shift+R there.
nmsg panel-open "$NOC_ID:panel" >/dev/null
wait_until 3 is view open true
for _ in $(seq 1 12); do
	is view selected "\"row:$NEW1\"" && break
	K -k Down
done
K л
wait_until 5 sh -c "[ \"\$(. '$DEV/env.sh'; nmsg plugin $NOC_ID:link all dump >/dev/null; sleep 0.3; jq -r '.panelView.lines.pane // 0' '$DUMP')\" = '$NEW1' ]" \
	&& pass "panel л (l)" || fail "panel л" "$(view lines)"
K ь
[ "$(D -r '.panelView.ask.kind')" = interrupt ] && pass "panel ь (x)" || fail "panel ь" "$(view ask)"
d0=$(sent "$DESTRUCTIVE")
K -k Return
sleep 1
[ "$(D -r '.panelView.ask')" = null ] && [ "$(sent "$DESTRUCTIVE")" = "$d0" ] && [ "$(state_of "$NEW1")" = working ] \
	&& pass "panel Enter cancels a row question (ь), no command sent" || fail "panel Enter cancel ь" "$(view ask) destructive sent $d0→$(sent "$DESTRUCTIVE") state $(state_of "$NEW1")"
K -M shift ь -m shift
[ "$(D -r '.panelView.ask.kind')" = stop ] && pass "panel Shift+ь (Shift+X)" || fail "panel Shift+ь" "$(view ask)"
K -k Return
s0=$(sent '^sync$')
K -M shift р -m shift
wait_until 5 sh -c "[ \"\$(. '$DEV/env.sh'; s=\$(python3 '$DEV/snap.py' '$SNAPDIR' main); jq -c 'select(.cmd==\"sync\")' \"\${s%.json}.cmd\" | wc -l)\" -gt $s0 ]" && settle \
	&& pass "panel Shift+р (Shift+R)" || fail "panel Shift+р" "no sync sent ($s0→$(sent '^sync$'))"
K н
[ "$(D -r '.panelView.mode')" = form ] && pass "panel н (n)" || fail "panel н" "$(view mode)"
close_panels
nmsg panel-toggle "$NOC_ID:sheet" >/dev/null
wait_until 3 is sview open true
p0=$(sview pane)
K й
p1=$(sview pane)
K к
p2=$(sview pane)
[ "$p1" != "$p0" ] && [ "$p2" = "$p0" ] && pass "sheet й к (j k)" || fail "sheet й к" "$p0 → $p1 → $p2"
close_panels

# ── chip ────────────────────────────────────────────────────────────────────────────
# W1 waits alone now: the chip names it. Find it on screen (its primary-coloured border).
hide
sleep 1
SHOT=$B/shots/keys-bar.png
mkdir -p "$B/shots"
env XDG_RUNTIME_DIR="$RUN" WAYLAND_DISPLAY="$(nested_wayland)" grim -g "0,0 1920x46" "$SHOT"
XY=$(python3 - "$SHOT" <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB")
pts = [(x, y) for y in range(im.height) for x in range(im.width)
       if (lambda p: p[0] > 200 and 120 < p[1] < 180 and p[2] < 60)(im.getpixel((x, y)))]
if pts:
    xs = [p[0] for p in pts]
    ys = [p[1] for p in pts]
    print((min(xs) + max(xs)) // 2, (min(ys) + max(ys)) // 2)
PY
)
if [ -z "$XY" ]; then
	fail "chip click" "no chip on screen"
else
	P click $XY left
	wait_until 5 focused_is "$W1" && wait_until 3 raised && pass "chip click jumps and raises" \
		|| fail "chip click" "focused $(S .focused) want $W1"
	# The chip menu's Interrupt opens the panel with W1's question armed: Enter cancels it with
	# nothing sent; armed again, one x press confirms.
	chip_menu_interrupt() {
		hide
		P click $XY right
		sleep 0.8
		K -k Down
		K -k Return
		wait_until 3 is view open true
		sleep 0.3
	}
	chip_menu_interrupt
	armed=$(D -c '.panelView.ask|{kind,pane,ready}')
	d0=$(sent "$DESTRUCTIVE")
	K -k Return
	sleep 1
	[ "$armed" = "{\"kind\":\"interrupt\",\"pane\":$W1,\"ready\":true}" ] && [ "$(D -r '.panelView.ask')" = null ] \
		&& [ "$(sent "$DESTRUCTIVE")" = "$d0" ] && [ "$(state_of "$W1")" = waiting_input ] \
		&& pass "chip menu Interrupt arms the question; Enter cancels, nothing sent" \
		|| fail "chip menu Interrupt cancel" "armed $armed, ask $(view ask), state $(state_of "$W1")"
	close_panels
	chip_menu_interrupt
	armed=$(D -c '.panelView.ask|{kind,pane,ready}')
	K x
	wait_until 5 sh -c "[ \"\$(jq -r --argjson p $W1 '.panes[]|select(.pane==\$p)|.agent.state' \"\$(python3 $DEV/snap.py $SNAPDIR main)\")\" = exited ]" \
		&& [ "$armed" = "{\"kind\":\"interrupt\",\"pane\":$W1,\"ready\":true}" ] \
		&& pass "chip menu Interrupt arms the question; one x press confirms" \
		|| fail "chip menu Interrupt confirm" "armed $armed, state $(state_of "$W1")"
	close_panels
fi

# ── Space where idle agents start folded (level quiet) ────────────────────────────────
# The fixture edge-quiet (one row more than fits whole) replaces the test window's list: Space
# on the drift session shows its quiet agents, a second Space folds them again; the level stays.
close_panels
bash "$DEV/scenario.sh" panel-edge-quiet >/dev/null 2>&1
DR=$(S '.sessions[]|select(.name=="drift")|.id')
nmsg panel-open "$NOC_ID:panel" >/dev/null
wait_until 3 is view open true
for _ in $(seq 1 12); do
	is view selected "\"session:$DR\"" && break
	K -k Down
done
lvl0=$(view level)
listed_in quietFolded "$DR" && q0=folded || q0=shown
K -k space
listed_in quietShown "$DR" && q1=shown || q1=folded
lvl1=$(view level)
K -k space
listed_in quietFolded "$DR" && q2=folded || q2=shown
[ "$lvl0" = '"quiet"' ] && [ "$q0" = folded ] && [ "$q1" = shown ] && [ "$lvl1" = '"quiet"' ] && [ "$q2" = folded ] \
	&& pass "panel Space shows a folded session and folds it again (level quiet)" \
	|| fail "panel Space level quiet" "level $lvl0→$lvl1, drift ${DR:-?} start $q0, Space $q1, again $q2"
close_panels

# ── Noctalia log: no warning or error from this plugin, its UI tree or its colour roles ──
problems=$(noc_log_problems)
[ -z "$problems" ] && pass "noctalia log clean" \
	|| fail "noctalia log" "$(sort <<< "$problems" | sed 's/^[0-9: .-]*//' | uniq -c | head -5 | tr '\n' ';')"

[ "$FAILS" = 0 ]
