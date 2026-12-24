#!/usr/bin/env bash
# Tests vm.sh (the macOS QA guest driver) with a fake tart and ssh. No real VM is started.
# Run when vm.sh changes: bash factory/tests/vm-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export FACTORY_LEDGER_DIRECT=1
src="$(cd "$(dirname "$0")/.." && pwd -P)"
export T; T="$(mktemp -d)" && [ -n "$T" ] && [ -d "$T" ] || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'pkill -f "$T/tart" 2>/dev/null; rm -rf "$T"' EXIT # only after the check above: with an empty $T the pattern is "/tart", every real guest
git init -q "$T/repo" && cp -R "$src" "$T/repo/factory"
vm="$T/repo/factory/bin/vm.sh"
mkdir -p "$T/vms"
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails+1)); fi; }
has() { if grep -qF -- "$2" "$3" 2>/dev/null; then echo "ok   $1"; else echo "FAIL $1: '$2' not in $(basename "$3"): $(tail -2 "$3" 2>/dev/null)"; fails=$((fails+1)); fi; }
gh() { return 1; }; export -f gh

# Fake tart: one file per VM in $T/vms holding its state (stopped|running).
cat >"$T/tart" <<'EOF'
#!/bin/bash
echo "$*" >>"$T/tart.log"
case "$1" in
list) printf '['; sep=""; for f in "$T"/vms/*; do [ -f "$f" ] || continue
		printf '%s{"Name":"%s","State":"%s"}' "$sep" "$(basename "$f")" "$(cat "$f")"; sep=,; done; echo ']' ;;
clone) [ -f "$T/vms/$2" ] || [ "$2" = tart-qa27 ] || exit 1; echo stopped >"$T/vms/$3" ;;
run) [ -z "${FAKE_RUN_FAIL:-}" ] || { echo "boot failed" >&2; exit 1; }
	sleep "${FAKE_RUN_DELAY:-0}"; echo running >"$T/vms/$2"; sleep 30 ;;
ip) [ "$(cat "$T/vms/$2" 2>/dev/null)" = running ] && echo 192.168.64.5 || exit 1 ;;
stop) echo stopped >"$T/vms/$2" ;;
delete) rm -f "$T/vms/$2" ;;
*) echo "fake tart: unknown $*" >&2; exit 1 ;;
esac
EOF
# Fake ssh: logs its arguments and stdin, answers screencapture with fake PNG bytes and AX reads with $T/ax.txt.
cat >"$T/ssh" <<'EOF'
#!/bin/bash
echo "$*" >>"$T/ssh.log"
[ -z "${FAKE_SLOW_SSH:-}" ] || sleep "$FAKE_SLOW_SSH"
in="$(cat)"; [ -n "$in" ] && printf '%s\n' "$in" >>"$T/ssh.log"
case "$*" in
*screencapture*) printf 'PNGDATA' ;;
*"entire contents"*|*puff.log*) cat "$T/ax.txt" 2>/dev/null ;;
esac
exit 0
EOF
chmod +x "$T/tart" "$T/ssh"
export FACTORY_TART="$T/tart" FACTORY_VM_SSH="$T/ssh" FACTORY_VM_IMAGE=tart-qa27 FACTORY_VM_MAX=1 FACTORY_VM_BOOT_WAIT=3
# The fakes also in the temp config: lib.sh sources config.sh after the environment, so a plain FACTORY_TART or FACTORY_VM_SSH
# the owner set there would win, and `vm.sh down` below would then reach real guests.
printf '\nFACTORY_TART="%s" FACTORY_VM_SSH="%s" FACTORY_VM_IMAGE=tart-qa27\n' "$T/tart" "$T/ssh" >>"$T/repo/factory/config.sh"

# up_prints_ip: a free guest is cloned, started headless, and named with its IP once SSH answers.
out="$("$vm" up 2>/dev/null)"; rc=$?
check up_prints_ip "0 VM=tart-qa27-1 IP=192.168.64.5" "$rc $out"
has up_runs_headless "run tart-qa27-1 --no-graphics" "$T/tart.log"
has ssh_uses_factory_key "-i $(cd "$T/repo" && pwd -P)/.git/factory/vm/id_ed25519" "$T/ssh.log"

# max_guests: with FACTORY_VM_MAX guests running, another up is an infra error (exit 3) and starts nothing.
out="$("$vm" up 2>&1)"; rc=$?
check max_guests_exit "3" "$rc"
case "$out" in *"1 guest(s) running"*) check max_guests_says_why yes yes ;; *) check max_guests_says_why yes "$out" ;; esac

# launch: Puff starts through LaunchServices (so the microphone request is Puff's), its log in /tmp/puff.log.
"$vm" launch tart-qa27-1 >/dev/null 2>&1
has launch_uses_open "open -a /Applications/Puff.app" "$T/ssh.log"

# menu: opens Puff's menu-bar menu and clicks an item by its title, through accessibility in the guest.
"$vm" menu tart-qa27-1 "Show Puff" >/dev/null 2>&1; check menu_exit 0 $?
has menu_clicks_item 'click menu item "Show Puff"' "$T/ssh.log"
# menu_closes: the menu is closed after the click; Puff acts on a menu choice only once its menu has closed.
has menu_closes 'key code 53' "$T/ssh.log"

# key: a key code with modifiers (the talk key ⌃⌥T is 17 control,option).
"$vm" key tart-qa27-1 17 control,option >/dev/null 2>&1
has key_uses_ax "key code 17 using {control down, option down}" "$T/ssh.log"

# fill + press: Puff's own windows (sign-in, welcome) through accessibility: the text field, then the button.
"$vm" fill tart-qa27-1 "qa@example.com" >/dev/null 2>&1
has fill_sets_field 'set value of text field 1 of group 1 of window 1 to "qa@example.com"' "$T/ssh.log"
"$vm" press tart-qa27-1 >/dev/null 2>&1
has press_clicks_button 'click button 1 of group 1 of window 1' "$T/ssh.log"

# log_deadline: the wait is wall-clock seconds, however long each read of the log takes.
t0=$(date +%s); FAKE_SLOW_SSH=2 timeout 30 "$vm" log tart-qa27-1 'never-there' 3 >/dev/null 2>&1; rc=$?; el=$(( $(date +%s) - t0 ))
check log_deadline "1 in-time" "$rc $([ "$el" -le 6 ] && echo in-time || echo "took ${el}s")"

# see: text in Puff's accessibility tree → 0; absent → 1.
echo 'static text "Puff is awake"' >"$T/ax.txt"
"$vm" see tart-qa27-1 "Puff is awake" >/dev/null 2>&1; check see_found 0 $?
"$vm" see tart-qa27-1 "Nope" >/dev/null 2>&1; check see_absent 1 $?

# log: waits for a line in Puff's log; 0 when it shows up, 1 when the wait runs out.
echo 'INFO tobi_host::supervisor: renewed Full runtime engagement source="explicit-summon"' >"$T/ax.txt"
"$vm" log tart-qa27-1 'explicit-summon' 2 >/dev/null 2>&1; check log_found 0 $?
"$vm" log tart-qa27-1 'never-there' 1 >/dev/null 2>&1; check log_absent 1 $?
# log_ignores_colour: Puff's log has terminal colour codes inside "key=value"; they do not hide a match.
printf 'INFO tobi_host::supervisor: menu-bar choice \033[3mchoice\033[0m\033[2m=\033[0mShow\n' >"$T/ax.txt"
"$vm" log tart-qa27-1 'menu-bar choice choice=Show' 2 >/dev/null 2>&1; check log_ignores_colour 0 $?

# shot: the guest's screenshot lands in a host file.
"$vm" shot tart-qa27-1 "$T/s.png" >/dev/null 2>&1
check shot_writes_file "PNGDATA" "$(cat "$T/s.png" 2>/dev/null)"

# down: stops and deletes the clone, so the slot is free again.
"$vm" down tart-qa27-1 >/dev/null 2>&1
check down_deletes "no" "$([ -f "$T/vms/tart-qa27-1" ] && echo yes || echo no)"

# vm_down_exit3: a guest that does not boot is an infra error, and its clone is removed.
FAKE_RUN_FAIL=1 "$vm" up >/dev/null 2>&1; rc=$?
check vm_down_exit3 3 "$rc"
check vm_down_cleans "no" "$([ -f "$T/vms/tart-qa27-1" ] && echo yes || echo no)"

# boot_failure_alarms: a real infra failure (the guest does not boot) reaches nhip/error.log, which wakes the Medic.
S="$(cd "$T/repo" && pwd -P)/.git/factory"
check boot_failure_alarms 1 "$(grep -cE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T.* vm: .*did not boot' "$S/nhip/error.log" 2>/dev/null)"

# reserved_for_release: while a release waits for the guest, a checker's up is refused (exit 3, nothing cloned, no alarm);
# the release's own up gets it; a reservation older than an hour is ignored.
touch "$S/vm/release-wants"; : >"$T/tart.log"
"$vm" up >/dev/null 2>&1; rc=$?
check reserved_refuses_checker "3 0" "$rc $(grep -c '^clone' "$T/tart.log")"
check busy_no_alarm 1 "$(wc -l <"$S/nhip/error.log" | tr -d ' ')"
out="$(FACTORY_VM_FOR=release "$vm" up 2>/dev/null)"; check reserved_lets_release "VM=tart-qa27-1 IP=192.168.64.5" "$out"
"$vm" down tart-qa27-1 >/dev/null 2>&1
touch -t "$(date -v-2H +%Y%m%d%H%M)" "$S/vm/release-wants"
out="$("$vm" up 2>/dev/null)"; check stale_reservation_ignored "VM=tart-qa27-1 IP=192.168.64.5" "$out"

# reap_stale_guest: a guest left running by a run that died (older than FACTORY_VM_LEASE_MIN) is removed by the next up.
touch -t "$(date -v-3H +%Y%m%d%H%M)" "$S/vm/tart-qa27-1.pid"
out="$("$vm" up 2>/dev/null)"; check reap_stale_guest "VM=tart-qa27-1 IP=192.168.64.5" "$out"
"$vm" down tart-qa27-1 >/dev/null 2>&1; pkill -f "$T/tart run" 2>/dev/null

# up_race: two ups at once with two slots get two different guests; neither deletes the other's clone while it boots.
FACTORY_VM_MAX=2 FAKE_RUN_DELAY=1 "$vm" up >"$T/up1" 2>/dev/null & FACTORY_VM_MAX=2 FAKE_RUN_DELAY=1 "$vm" up >"$T/up2" 2>/dev/null & wait
check up_race "tart-qa27-1 tart-qa27-2" "$(cat "$T/up1" "$T/up2" | sed -n 's/^VM=\([^ ]*\).*/\1/p' | sort | xargs)"

[ "$fails" -eq 0 ] && echo "vm-test: all ok" || { echo "vm-test: $fails failed"; exit 1; }
