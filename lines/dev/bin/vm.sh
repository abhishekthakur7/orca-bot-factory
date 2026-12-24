#!/usr/bin/env bash
# The macOS 27 QA guest (tart clone of $FACTORY_VM_IMAGE), this project's example (Puff, a menu-bar app; adapt the app
# path, log and FACTORY_VM_PROCESSES to yours), driven from inside over SSH: accessibility actions for
# menus and keys, screencapture for pictures, afplay into BlackHole for the microphone (lean flow, 2026-12-07).
# vm.sh up                        clone the image to <image>-<n>, boot it headless, print "VM=<name> IP=<ip>" once SSH answers
# vm.sh install <name> <Puff.app> copy an app into the guest's /Applications
# vm.sh launch <name>             start Puff through LaunchServices; its log goes to /tmp/puff.log in the guest
# vm.sh menu <name> <item>        open Puff's menu-bar menu and click the item with that title
# vm.sh key <name> <code> [mods]  press a key code with modifiers, e.g. "17 control,option" (the talk key ⌃⌥T)
# vm.sh fill <name> <text>        put text into the text field of Puff's front window (sign-in email)
# vm.sh press <name> [n]          press button n (default 1, the main one) of Puff's front window
# vm.sh type <name> <text>        bring Puff forward and type text into its focused field
# vm.sh see <name> <text>         exit 0 when <text> is in Puff's accessibility tree, 1 when not
# vm.sh log <name> <text> [secs]  exit 0 when <text> appears in Puff's log within secs (default 30), 1 when not
# vm.sh shot <name> <file.png>    screenshot of the guest screen into a host file
# vm.sh say <name> <file.wav>     play a WAV into the guest's microphone (BlackHole 2ch is default input and output)
# vm.sh down <name>               stop and delete the clone
# Exit 3 = infra error (tart, ssh, no free guest): never a verdict on the work being checked. A real failure (no boot, no
# SSH, a failed action) is also written to nhip/error.log, which wakes the Medic; a busy guest is not.
# up: one at a time (lockf $STATE/vm/up.lock); a guest whose run died more than FACTORY_VM_LEASE_MIN (150) minutes ago is
# removed first; while a release waits for the guest ($STATE/vm/release-wants, under an hour old) only FACTORY_VM_FOR=release
# gets it.
# Test: factory/tests/vm-test.sh (FACTORY_TART and FACTORY_VM_SSH point at fakes there).
. "$(dirname "$0")/lib.sh"
TART="${FACTORY_TART:-tart}"; SSH="${FACTORY_VM_SSH:-ssh}"
IMAGE="${FACTORY_VM_IMAGE:-tart-qa27}"; MAX="${FACTORY_VM_MAX:-1}"; WAIT="${FACTORY_VM_BOOT_WAIT:-180}"
GUEST_USER="${FACTORY_VM_USER:-admin}"
PROCS="${FACTORY_VM_PROCESSES:-App}"; PROC="${PROCS%% *}" # the app's process names in the guest, main one first
VMS="$STATE_DIR/vm"; mkdir -p "$VMS"
KEY="${FACTORY_VM_KEY:-$VMS/id_ed25519}"
PUFF_LOG=/tmp/puff.log
busy() { echo "vm: $*" >&2; exit 3; }
infra() { echo "vm: $*" >&2; mkdir -p "$STATE_DIR/nhip"; echo "$(now) vm: $*" >>"$STATE_DIR/nhip/error.log"; exit 3; }
running() { "$TART" list --format json 2>/dev/null | jq -r --arg p "$IMAGE-" '[.[] | select((.Name | startswith($p)) and .State == "running")] | length'; }
exists() { "$TART" list --format json 2>/dev/null | jq -e --arg n "$1" 'any(.[]; .Name == $n)' >/dev/null; }
ip() { "$TART" ip "$1" 2>/dev/null || infra "no IP for $1"; }
rsh() { # name, command...: run in the guest as the logged-in user, stdin passed through
	local name="$1"; shift
	"$SSH" -i "$KEY" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
		-o BatchMode=yes -o ConnectTimeout=10 "$GUEST_USER@$(ip "$name")" "$@"
}
ax() { # name: AppleScript on stdin, run by System Events in the guest (sshd has Automation + Accessibility there)
	rsh "$1" osascript - || infra "accessibility action failed in $1"
}
cleanup() { "$TART" stop "$1" >/dev/null 2>&1 || true; "$TART" delete "$1" >/dev/null 2>&1 || true; rm -f "$VMS/$1".*; }
ascript() { printf '"%s"' "$(printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g')"; } # text -> AppleScript string literal

cmd="${1:-}"; [ $# -gt 0 ] && shift
case "$cmd" in
up)
	[ -n "${VM_UP_LOCKED:-}" ] || { rc=0; VM_UP_LOCKED=1 lockf -k -t "${FACTORY_VM_LOCK_WAIT:-600}" "$VMS/up.lock" "$0" up || rc=$?; exit "$rc"; }
	if [ "${FACTORY_VM_FOR:-}" != release ] && [ -n "$(find "$VMS/release-wants" -mmin -60 2>/dev/null)" ]; then
		busy "the guest is reserved for a release smoke"
	fi
	for f in $(find "$VMS" -name "$IMAGE-*.pid" -mmin +"${FACTORY_VM_LEASE_MIN:-150}" 2>/dev/null); do
		c="$(basename "$f" .pid)"; kill "$(cat "$f")" 2>/dev/null || true; cleanup "$c"
	done
	[ "$(running)" -lt "$MAX" ] || busy "$(running) guest(s) running, the limit is $MAX (FACTORY_VM_MAX)"
	name=""
	for n in $(seq 1 "$MAX"); do
		c="$IMAGE-$n"
		if exists "$c"; then [ "$("$TART" list --format json | jq -r --arg n "$c" '.[] | select(.Name == $n) | .State')" = running ] && continue; cleanup "$c"; fi
		name="$c"; break
	done
	[ -n "$name" ] || busy "no free guest slot"
	"$TART" clone "$IMAGE" "$name" >/dev/null 2>&1 || infra "could not clone $IMAGE"
	nohup "$TART" run "$name" --no-graphics >"$VMS/$name.log" 2>&1 &
	echo $! >"$VMS/$name.pid"
	addr=""
	for _ in $(seq 1 "$WAIT"); do
		kill -0 "$(cat "$VMS/$name.pid")" 2>/dev/null || { tail -3 "$VMS/$name.log" >&2; cleanup "$name"; infra "$name did not boot"; }
		addr="$("$TART" ip "$name" 2>/dev/null || true)"; if [ -n "$addr" ] && rsh "$name" true </dev/null >/dev/null 2>&1; then break; fi
		addr=""; sleep 1
	done
	[ -n "$addr" ] || { cleanup "$name"; infra "$name had no SSH after ${WAIT}s"; }
	echo "VM=$name IP=$addr" ;;
install)
	name="${1:?name}" app="${2:?Puff.app}"; [ -d "$app" ] || infra "no app at $app"
	tar -C "$(dirname "$app")" -cf - "$(basename "$app")" | rsh "$name" "tar -C /Applications -xf -" || infra "could not copy $app into $name" ;;
launch)
	name="${1:?name}"
	rsh "$name" "rm -f $PUFF_LOG; open -a /Applications/Puff.app --env RUST_LOG=info --stdout $PUFF_LOG --stderr $PUFF_LOG" </dev/null \
		|| infra "could not start Puff in $name" ;;
menu)
	name="${1:?name}" item="${2:?menu item}"
	ax "$name" <<EOF >/dev/null
tell application "System Events" to tell process "$PROC"
	click menu bar item 1 of menu bar 2
	delay 0.8
	click menu item $(ascript "$item") of menu 1 of menu bar item 1 of menu bar 2
	delay 0.5
end tell
-- The menu can stay open after an accessibility click, and Puff acts on the choice only once it closes.
tell application "System Events" to key code 53
EOF
	;;
key)
	name="${1:?name}" code="${2:?key code}" mods="${3:-}"
	using=""
	if [ -n "$mods" ]; then using=" using {$(printf '%s' "$mods" | sed 's/[^,][^,]*/& down/g; s/,/, /g')}"; fi
	ax "$name" <<EOF >/dev/null
tell application "System Events" to key code $code$using
EOF
	;;
fill)
	name="${1:?name}" text="${2:?text}"
	# Puff's own windows (sign-in) are SwiftUI with one text field in their first group.
	ax "$name" <<EOF >/dev/null
tell application "System Events" to tell process "$PROC" to set value of text field 1 of group 1 of window 1 to $(ascript "$text")
EOF
	;;
press)
	name="${1:?name}" n="${2:-1}"
	# Puff's window buttons have no accessibility names yet, so they are pressed by position (1 = the main one).
	ax "$name" <<EOF >/dev/null
tell application "System Events" to tell process "$PROC" to click button $n of group 1 of window 1
EOF
	;;
type)
	name="${1:?name}" text="${2:?text}"
	ax "$name" <<EOF >/dev/null
tell application "System Events"
	set frontmost of process "$PROC" to true
	delay 0.3
	keystroke $(ascript "$text")
end tell
EOF
	;;
see)
	name="${1:?name}" text="${2:?text}"
	# Every UI element of Puff's processes (host windows and menu bar item, Body window), each read on its own: a
	# process without windows answers with an AppleScript error, which is "not seen", not an infra error.
	tree="$(rsh "$name" "for p in $PROCS; do osascript -e \"tell application \\\"System Events\\\" to get entire contents of process \\\"\$p\\\"\" 2>&1; done; true" </dev/null)" \
		|| infra "could not reach $name"
	grep -qF -- "$text" <<<"$tree" ;;
log)
	name="${1:?name}" text="${2:?text}" secs="${3:-30}"
	end=$(( $(date +%s) + secs ))
	while [ "$(date +%s)" -lt "$end" ]; do
		left=$(( end - $(date +%s) )); [ "$left" -ge 1 ] || break
		# Puff's log carries terminal colour codes, also inside "key=value": strip them before matching.
		timeout "$left" "$0" _cat_log "$name" 2>/dev/null | sed $'s/\x1b\\[[0-9;]*m//g' | grep -qF -- "$text" && exit 0
		sleep 1
	done
	exit 1 ;;
_cat_log) rsh "${1:?name}" "cat $PUFF_LOG" </dev/null ;;
shot)
	name="${1:?name}" file="${2:?file.png}"
	rsh "$name" "screencapture -x /tmp/vm-shot.png && cat /tmp/vm-shot.png" </dev/null >"$file" && [ -s "$file" ] \
		|| infra "could not take a screenshot in $name" ;;
say)
	name="${1:?name}" wav="${2:?file.wav}"; [ -f "$wav" ] || infra "no file $wav"
	rsh "$name" "cat > /tmp/say.wav && afplay /tmp/say.wav" <"$wav" || infra "could not play $wav in $name" ;;
down)
	# Only a guest `vm.sh up` made (<image>-<n>): any other name is one of the owner's own virtual machines, never deleted here.
	name="${1:?name}"
	case "$name" in "$IMAGE"-[0-9]*) case "${name#"$IMAGE"-}" in *[!0-9]*) die "vm.sh down: $name is not a guest of this script ($IMAGE-<n>)" ;; esac ;; *) die "vm.sh down: $name is not a guest of this script ($IMAGE-<n>)" ;; esac
	cleanup "$name" ;;
*) die "usage: vm.sh up|install|launch|menu|fill|press|key|type|see|log|shot|say|down" ;;
esac
