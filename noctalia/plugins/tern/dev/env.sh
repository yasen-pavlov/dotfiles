# Sourced by every dev script. One throwaway directory holds everything the test instances
# touch; every long-lived test process has it in its command line, so teardown can match on it.
#
#   $B/bin       symlink to this dev/ directory (scripts are started through it)
#   $B/run       XDG_RUNTIME_DIR shared by the hidden compositor, the test Tern and the test
#                Noctalia: the bridge's snapshots, its poke and the Noctalia IPC socket meet
#                here and never in /run/user/<uid>
#   $B/cfg       TERN_CONFIG_DIR            $B/ncfg  the test Noctalia's XDG_CONFIG_HOME
#   $B/logs      STENCIL_LOG_DIR and every process log

# Symlinks resolved first, so the rules below and up.sh's and down.sh's `rm -rf "$B"` see the
# directory that would really be deleted.
B=$(realpath -m -- "${TERN_NOC_DEV:-/tmp/tern-noc-dev}")
# up.sh and down.sh delete $B: only ever a dedicated directory directly under /tmp, and only
# one that carries the marker up.sh created.
case $B in
	/tmp/*/* | /tmp/ | /tmp/. | /tmp/.. | /tmp/*[!A-Za-z0-9._-]*) B_OK=no ;;
	/tmp/?*) B_OK=yes ;;
	*) B_OK=no ;;
esac
case "$HOME/" in "$B"/*) B_OK=no ;; esac
if [ "$B_OK" != yes ]; then
	echo "tern-noc dev: refusing TERN_NOC_DEV=$B (must be a directory directly under /tmp)" >&2
	exit 1
fi
MARKER=$B/.tern-noc-dev-harness
DEV=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
PLUGIN_DIR=$(cd "$DEV/.." && pwd -P)
CHECKOUT=$(cd "$PLUGIN_DIR/../../.." && pwd -P)
BRIDGE_DIR=$CHECKOUT/tern/plugins/noctalia-bridge
TERN_BIN=${TERN_BIN:-$HOME/.local/opt/tern/tern}
RUN=$B/run
SNAPDIR=$RUN/tern-noctalia
# The test Noctalia's own log (its XDG_CACHE_HOME); its stdout in $B/logs/noctalia.log holds
# only part of it.
NOC_LOG=$B/noctalia/cache/noctalia/noctalia.log

# [WRN] and [ERR] lines of the test Noctalia's log since it started that come from this plugin,
# its UI tree or its colour roles.
noc_log_problems() {
	grep -E '\[(WRN|ERR)\]' "$NOC_LOG" 2>/dev/null | grep -E '\[(ui-tree|palette)\]|muty/tern'
}
NOC_ID=muty/tern

# The nested Hyprland's instance signature, once up.sh started it.
hypr_sig() {
	local d
	d=$(ls -1t "$RUN/hypr" 2>/dev/null | head -1)
	[ -n "$d" ] && printf '%s\n' "$d"
}

# The nested Hyprland's own Wayland socket (not KWin's wayland-outer).
nested_wayland() {
	local s
	for s in $(ls -1t "$RUN" 2>/dev/null | grep -E '^wayland-[0-9]+$'); do
		printf '%s\n' "$s"
		return
	done
}

# hyprctl against the nested instance only: its runtime directory holds no other instance.
hc() {
	local sig
	sig=$(hypr_sig) || return 1
	[ -n "$sig" ] || return 1
	env -u HYPRLAND_INSTANCE_SIGNATURE XDG_RUNTIME_DIR="$RUN" hyprctl -i "$sig" "$@"
}

# noctalia msg against the test Noctalia only (same runtime directory and display name).
nmsg() {
	env -u HYPRLAND_INSTANCE_SIGNATURE -u DBUS_SESSION_BUS_ADDRESS XDG_RUNTIME_DIR="$RUN" WAYLAND_DISPLAY="$(nested_wayland)" noctalia msg "$@"
}

# The test window's control endpoint (`t ctl` joins its words into one scenario line).
ctl() {
	"$B/bin/t" ctl --control "$B/ctl.sock" "$@" 2>/dev/null
}
