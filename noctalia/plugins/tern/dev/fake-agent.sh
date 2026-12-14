#!/bin/bash
# Fake agent for the dev harness: reports progress states on command, one code per line on
# stdin (typed into its pane with `t send <pane> text <code>` + Enter). Never calls a model.
#   w working   p waiting for input   e failed turn   i idle   t <text> set the title
#   b bell      n OSC 9 notification  d OSC 7501 done
#   x exit 0    x3 exit 3
printf 'fake agent %s ready\n' "$$"
while IFS= read -r line; do
	case "$line" in
		w) printf '\e]9;4;3\a' ;;
		p) printf '\e]9;4;4;50\a' ;;
		e) printf '\e]9;4;2;50\a' ;;
		i) printf '\e]9;4;0\a' ;;
		b) printf '\a' ;;
		n) printf '\e]9;fake agent done\a' ;;
		d) printf '\e]7501;state=done\a' ;;
		t\ *) printf '\e]2;%s\a' "${line#t }" ;;
		x) exit 0 ;;
		x3) exit 3 ;;
	esac
	echo "ok $line"
done
