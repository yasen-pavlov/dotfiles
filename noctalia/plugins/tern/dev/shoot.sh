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
menu-chip)
	# Right-click the chip (the leftmost waiting-orange pixels in the bar) to open its menu.
	sleep 0.8
	W grim -g "0,0 1920x46" "$OUT/.bar.png"
	XY=$(python3 - "$OUT/.bar.png" <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB")
pts = [(x, y) for y in range(im.height) for x in range(im.width)
       if (lambda p: p[0] > 200 and 120 < p[1] < 180 and p[2] < 60)(im.getpixel((x, y)))]
if pts:
    x0 = min(p[0] for p in pts)
    ys = [p[1] for p in pts if p[0] < x0 + 40]
    print(x0 + 20, (min(ys) + max(ys)) // 2)
PY
)
	rm -f "$OUT/.bar.png"
	[ -n "$XY" ] || { echo "shoot: no chip on screen" >&2; exit 1; }
	W python3 "$DEV/vpointer.py" move $XY >/dev/null 2>&1
	sleep 0.3
	W python3 "$DEV/vpointer.py" click $XY right >/dev/null 2>&1
	sleep 1
	geo=$(layer '^noctalia-panel')
	W grim -g "$geo" "$OUT/$NAME.png"
	W python3 "$DEV/vpointer.py" move 200 700 >/dev/null 2>&1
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
