#!/bin/bash
# shoot.sh NAME: capture the surface NAME shows (after scenario.sh NAME) from the nested
# compositor into $B/shots/NAME.png. Keys go to the nested compositor only (wtype with its
# runtime directory); pointer moves through vpointer.py, also nested only.
set -u
. "$(dirname "$0")/env.sh"
NAME=${1:?shot name}
OUT=$B/shots
mkdir -p "$OUT"
W() { env XDG_RUNTIME_DIR="$RUN" WAYLAND_DISPLAY="$(nested_wayland)" "$@"; }
layer() { # layer <namespace regex> -> "x,y wxh"
	hc -j layers | jq -r --arg re "$1" '[.[]|.levels|to_entries[]|.value[]|select(.namespace|test($re))][0]|"\(.x),\(.y) \(.w)x\(.h)"'
}
close_all() {
	nmsg panel-close >/dev/null 2>&1
	sleep 0.3
}
# Park the pointer away from everything so no hover state shows.
W python3 "$DEV/vpointer.py" move 200 700 >/dev/null 2>&1
close_all
case $NAME in
bar-*)
	sleep 0.8
	W grim -g "1320,0 600x46" "$OUT/$NAME.png"
	;;
panel-* | sheet-*)
	id=panel
	case $NAME in sheet-*) id=sheet ;; esac
	nmsg panel-open "$NOC_ID:$id" >/dev/null
	sleep 1
	case $NAME in
	panel-ask-stop) W wtype -k Down -k Down -k Down -k Down -k Down -M shift x -m shift ;;
	panel-form) W wtype n ;;
	panel-lines)
		W wtype -k Down l
		sleep 1.5
		;;
	esac
	# wtype's virtual keyboard makes Noctalia show its keyboard-layout popup for ~2 s.
	sleep 2.5
	geo=$(layer '^noctalia-panel')
	W grim -g "$geo" "$OUT/$NAME.png"
	close_all
	;;
launcher-*)
	case $NAME in
	launcher-empty) q="/t " ;;
	launcher-name) q="/t atl" ;;
	launcher-prompt) q="/t fix the flaky reconnect test" ;;
	esac
	nmsg panel-open launcher "$q" >/dev/null
	sleep 1.2
	geo=$(layer '^noctalia-panel')
	W grim -g "$geo" "$OUT/$NAME.png"
	close_all
	;;
*) echo "shoot: unknown $NAME" >&2; exit 2 ;;
esac
echo "$OUT/$NAME.png"
