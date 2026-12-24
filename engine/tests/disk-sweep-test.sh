#!/usr/bin/env bash
# Tests disk-sweep.sh on a temp repo with a fake orca (worktree list/rm) and a fake gh (PR state per branch). No network.
# Run when disk-sweep.sh changes: bash factory/tests/disk-sweep-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export FACTORY_LEDGER_DIRECT=1
src="$(cd "$(dirname "$0")/.." && pwd -P)"
export T; T="$(mktemp -d)" && [ -n "$T" ] && [ -d "$T" ] && T="$(cd "$T" && pwd -P)" || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'kill ${busy_pid:-} ${busy2_pid:-} ${lock_pid:-} 2>/dev/null; wait 2>/dev/null; rm -rf "$T"' EXIT # only after the check above: a failed mktemp must never make this delete the caller's folder
export TART=/usr/bin/false TART_HOME="$T/tart" # no sweep here may reach the real tart guests; the fake tart comes with its tests below
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails + 1)); fi; }
exists() { [ -e "$1" ] && echo kept || echo gone; }
old() { find "$1" -exec touch -h -t "$(date -v-30H +%Y%m%d%H%M)" {} +; } # nothing changed for 30 hours

git init -q --bare "$T/remote.git" \
	&& git clone -q "$T/remote.git" "$T/repo" 2>/dev/null || { echo "setup failed: git init or clone" >&2; exit 2; }
cd "$T/repo" && [ "$(git rev-parse --show-toplevel)" = "$T/repo" ] || { echo "setup failed: not inside the throwaway repo; nothing was written" >&2; exit 2; }
git config user.email t@t && git config user.name t && git checkout -q -b main
cp -R "$src" factory; echo /target >.gitignore; git add -A && git commit -qm base && git push -q origin main
echo "FACTORY_MAIN_CHECKOUT=\"$T/repo\"" >>factory/config.sh
M="$T/repo"; S="$M/.git/factory"; runs="$S/runs.jsonl"; bin="$M/factory/bin"
WS="$T/workspaces"; mkdir -p "$WS"

# Fake gh: the PR state of branch <b> is in $T/pr/<b> (no file: no PR).
gh() {
	[ "$1 $2" = "pr view" ] && { cat "$T/prview/$3" 2>/dev/null || true; return 0; } # state of PR <n> (guest clones)
	[ "$1 $2" = "pr list" ] || { echo "fake gh: unknown '$*'" >&2; return 1; }
	local b=""; while [ $# -gt 0 ]; do [ "$1" = --head ] && b="$2"; shift; done
	cat "$T/pr/$b" 2>/dev/null || true
}
export -f gh
# Fake orca: lists $T/list (one path per line, "pin:" prefix = pinned); rm removes through git and logs.
cat >"$T/orca" <<'EOF'
#!/bin/bash
case "$1 $2" in
"worktree list")
	[ -z "${ORCA_DOWN:-}" ] || exit 1
	[ -z "${ORCA_BROKEN:-}" ] || { echo "Unable to determine Orca.app path from symlink: /usr/local/bin/orca"; exit 0; }
	{ echo '{"result":{"worktrees":['; sep=""
	while IFS= read -r l; do p="${l#pin:}"; pin=false; [ "$p" = "$l" ] || pin=true
		printf '%s{"path":"%s","isPinned":%s,"isMainWorktree":false}' "$sep" "$p" "$pin"; sep=,; done <"$T/list"
	echo ']}}'; } ;;
"worktree rm") p="${4#path:}"; echo "$p" >>"$T/orca-rm.log"; git -C "$T/repo" worktree remove --force "$p" ;;
esac
EOF
chmod +x "$T/orca"; export ORCA="$T/orca"
: >"$T/list"; mkdir -p "$T/pr"

ws() { # name branch pr-state → a workspace on its own pushed branch
	git -C "$M" worktree add -q -b "$2" "$WS/$1" main
	git -C "$WS/$1" commit -q --allow-empty -m "$1" && git -C "$WS/$1" push -q origin "$2" 2>/dev/null
	[ -z "$3" ] || echo "$3" >"$T/pr/$2"
	echo "$WS/$1" >>"$T/list"
}
ws merged b-merged MERGED
ws closed b-closed CLOSED
ws dirty b-dirty MERGED; echo x >>"$WS/dirty/.gitignore"
ws young b-young MERGED
ws pinned b-pinned MERGED; sed -i '' "s#^$WS/pinned\$#pin:$WS/pinned#" "$T/list"
ws busy b-busy MERGED
ws unpushed b-unpushed CLOSED; git -C "$WS/unpushed" commit -q --allow-empty -m local
ws open-old b-open OPEN; mkdir -p "$WS/open-old/target/debug"; echo b >"$WS/open-old/target/debug/big"
ws open-new b-open2 OPEN; mkdir -p "$WS/open-new/target"; echo b >"$WS/open-new/target/big"
ws nopr b-nopr ""
for n in merged closed dirty pinned busy unpushed open-old nopr; do old "$WS/$n"; done
old "$WS/open-new"; touch "$WS/open-new/target/big"
(cd "$WS/busy" && exec sleep 300) >/dev/null 2>&1 &
busy_pid=$!

# Build slots: free+old, free+young, held by a bot worktree, free+old but its station lock is held by a run.
TG="$M-wt/.targets"; mkdir -p "$TG"
for s in qa qa.2 reviewer builder-opus medic; do mkdir -p "$TG/$s/debug"; echo b >"$TG/$s/debug/big"; done
git -C "$M" worktree add -q --detach "$M-wt/bot-reviewer-1" main && ln -s "$TG/reviewer" "$M-wt/bot-reviewer-1/target"
for s in qa reviewer builder-opus medic; do old "$TG/$s"; done
/usr/bin/lockf -k "$TG/.medic.lock" sleep 300 >/dev/null 2>&1 &
lock_pid=$!
sleep 1

# Off switch and dry run change nothing.
FACTORY_DISK_SWEEP=0 bash "$bin/disk-sweep.sh" --now >/dev/null 2>&1
check "FACTORY_DISK_SWEEP=0: nothing removed" kept "$(exists "$WS/merged")"
# The owner's own Orca workspaces are swept only when the owner asks (FACTORY_DISK_SWEEP_WORKSPACES=1); off by default.
out="$(bash "$bin/disk-sweep.sh" --dry-run 2>&1)"
check "workspaces off by default: none would be removed" 0 "$(grep -c -e "would remove workspace" -e "would remove unused build" <<<"$out")"
check "...build slots are still swept" 1 "$(grep -c "would empty build slot qa (" <<<"$out")"
FACTORY_DISK_LOW_GB=0 bash "$bin/disk-sweep.sh" --dry-run >/dev/null 2>&1
check "...and nothing of the owner's is touched" "kept kept" "$(exists "$WS/merged") $(exists "$WS/open-old/target/debug/big")"
export FACTORY_DISK_SWEEP_WORKSPACES=1
out="$(bash "$bin/disk-sweep.sh" --dry-run 2>&1)"
check "dry run: nothing removed" "kept kept" "$(exists "$WS/merged") $(exists "$TG/qa/debug")"
check "dry run: says what it would remove" 1 "$(grep -c "would remove workspace merged" <<<"$out")"
check "dry run: no run log line" 0 "$(grep -c disk-sweep "$runs" 2>/dev/null || echo 0)"

out="$(FACTORY_DISK_LOW_GB=0 bash "$bin/disk-sweep.sh" --now 2>&1)"; rc=$?
check "finishes" 0 "$rc"
check "merged PR, clean, pushed, idle: removed" gone "$(exists "$WS/merged")"
check "closed PR: removed" gone "$(exists "$WS/closed")"
check "removed through Orca" 2 "$(wc -l <"$T/orca-rm.log" | tr -d ' ')"
check "uncommitted changes: kept" kept "$(exists "$WS/dirty")"
check "changed recently: kept" kept "$(exists "$WS/young")"
check "pinned in Orca: kept" kept "$(exists "$WS/pinned")"
check "a process works in it: kept" kept "$(exists "$WS/busy")"
check "HEAD on no remote branch: kept" kept "$(exists "$WS/unpushed")"
check "no PR: kept" kept "$(exists "$WS/nopr")"
check "open PR: kept" kept "$(exists "$WS/open-old")"
check "open PR, target idle 30h: target removed" gone "$(exists "$WS/open-old/target")"
check "open PR, target built just now: kept" kept "$(exists "$WS/open-new/target")"
check "free idle slot: emptied" "kept gone" "$(exists "$TG/qa") $(exists "$TG/qa/debug")"
check "free idle slot (builder-opus): emptied" gone "$(exists "$TG/builder-opus/debug")"
check "free slot used recently: kept" kept "$(exists "$TG/qa.2/debug")"
check "slot held by a worktree: kept" kept "$(exists "$TG/reviewer/debug")"
check "slot whose station lock a run holds: kept" kept "$(exists "$TG/medic/debug")"
check "owner's checkout untouched" kept "$(exists "$M/factory")"
check "run log: one line per removal" 5 "$(grep -c '"station":"disk-sweep"' "$runs")"
check "no error lines" 0 "$(grep -c disk-sweep "$S/logs/errors.log" 2>/dev/null || echo 0)"

# Due only every FACTORY_DISK_SWEEP_MIN minutes, unless the disk is low.
mkdir -p "$TG/shipper/debug"; echo b >"$TG/shipper/debug/big"; old "$TG/shipper"
FACTORY_DISK_LOW_GB=0 bash "$bin/disk-sweep.sh" >/dev/null 2>&1
check "not due yet: nothing done" kept "$(exists "$TG/shipper/debug")"
FACTORY_DISK_LOW_GB=100000 bash "$bin/disk-sweep.sh" >/dev/null 2>&1
check "disk low: sweeps even when not due" gone "$(exists "$TG/shipper/debug")"
check "disk still low: one line in nhip/error.log" 1 "$(grep -c 'disk low' "$S/nhip/error.log")"
FACTORY_DISK_LOW_GB=100000 bash "$bin/disk-sweep.sh" >/dev/null 2>&1
check "disk still low: told at most every 6 hours" 1 "$(grep -c 'disk low' "$S/nhip/error.log")"

# Orca not reachable: workspaces are left alone, slots are still swept.
mkdir -p "$TG/security/debug"; echo b >"$TG/security/debug/big"; old "$TG/security"
ORCA_DOWN=1 FACTORY_DISK_LOW_GB=0 bash "$bin/disk-sweep.sh" --now >/dev/null 2>&1; rc=$?
check "Orca down: finishes" 0 "$rc"
check "Orca down: slots still swept" gone "$(exists "$TG/security/debug")"

check "Orca down: one error line" 1 "$(grep -c 'could not list the Orca workspaces' "$S/logs/errors.log")"

# Orca answers with something that is not a list (an unreadable shortcut): said in errors.log, never taken as "no workspaces".
ws broken b-broken MERGED; old "$WS/broken"
ORCA_BROKEN=1 FACTORY_DISK_LOW_GB=0 bash "$bin/disk-sweep.sh" --now >/dev/null 2>&1; rc=$?
check "Orca answers garbage: finishes" 0 "$rc"
check "Orca answers garbage: workspace kept" kept "$(exists "$WS/broken")"
check "Orca answers garbage: error names the cause" 1 "$(grep -c 'Unable to determine Orca.app path' "$S/logs/errors.log")"
FACTORY_DISK_LOW_GB=0 bash "$bin/disk-sweep.sh" --now >/dev/null 2>&1
check "Orca answers again: workspace removed" gone "$(exists "$WS/broken")"

# Finished bot runs (#426): removed at every sweep, even one not due, once their lease is done and they are clean, pushed and idle.
bot() { # name lease slot → a bot-* worktree holding build slot <slot>, its run's lease recorded as bot-workspace.sh does
	git -C "$M" worktree add -q --detach "$M-wt/bot-$1" main
	mkdir -p "$TG/$3/debug"; echo b >"$TG/$3/debug/big"; ln -s "$TG/$3" "$M-wt/bot-$1/target"
	[ -z "$2" ] || echo "$2" >"$(git -C "$M-wt/bot-$1" rev-parse --absolute-git-dir)/factory-lease"
}
mkdir -p "$S/nhip"
bot done build-sonnet:100 bs
bot live build-opus:200 bo; echo '{"at":200}' >"$S/nhip/build-opus.lease"
bot expired build-opus-2:300 bo2; echo '{"at":301}' >"$S/nhip/build-opus-2.lease" # released, the station runs a newer one
bot dirty2 build-sonnet-2:400 bs2; echo x >"$M-wt/bot-dirty2/new-file"
bot unpushed2 build-sonnet-3:500 bs3; git -C "$M-wt/bot-unpushed2" commit -q --allow-empty -m local
bot busy2 review:600 rv; (cd "$M-wt/bot-busy2" && exec sleep 300) >/dev/null 2>&1 &
busy2_pid=$!
bot nolease "" ql
sleep 1
FACTORY_DISK_LOW_GB=0 bash "$bin/disk-sweep.sh" >/dev/null 2>&1
check "finished run, lease done: removed when not due" gone "$(exists "$M-wt/bot-done")"
check "finished run: its slot is free and keeps its build" "kept 0" "$(exists "$TG/bs/debug") $(grep -c "$TG/bs\$" <(for l in "$M"-wt/*/target; do readlink "$l"; done))"
check "lease given to a newer run: removed" gone "$(exists "$M-wt/bot-expired")"
check "lease still held: kept" kept "$(exists "$M-wt/bot-live")"
check "finished, uncommitted changes: kept with its slot" kept "$(exists "$M-wt/bot-dirty2/target/debug")"
check "finished, HEAD not pushed: kept" kept "$(exists "$M-wt/bot-unpushed2")"
check "finished, a process works in it: kept" kept "$(exists "$M-wt/bot-busy2")"
check "no lease recorded: left to the age sweep" kept "$(exists "$M-wt/bot-nolease")"
check "run log: one line per finished run removed" 2 "$(grep -c 'remove finished run' "$runs")"
out="$(FACTORY_DISK_LOW_GB=100000 bash "$bin/disk-sweep.sh" --now 2>&1)"
check "disk low: says why a kept run holds its slot" 1 "$(grep -c 'kept: bot-dirty2 holds slot bs2: uncommitted changes' <<<"$out")"
check "disk low: names a running run" 1 "$(grep -c 'kept: bot-live holds slot bo: run still going' <<<"$out")"
check "bot-workspace.sh records the run's lease" 1 "$(grep -c 'factory-lease' "$bin/bot-workspace.sh")"

# QA guest clones (tart VMs): fake tart lists $TART_HOME/vms/<name>, its state is in the file "state".
export TART_HOME="$T/tart"; mkdir -p "$TART_HOME/vms" "$TART_HOME/cache/OCIs" "$T/prview" "$S/evidence-wt"
cat >"$T/faketart" <<'EOF'
#!/bin/bash
case "$1" in
list) echo "Source Name Disk Size Accessed State"; for f in "$TART_HOME"/vms/*; do echo "local $(basename "$f") 60 31 1_hour_ago $(cat "$f/state")"; done ;;
delete) echo "$2" >>"$T/tart-rm.log"; rm -rf "$TART_HOME/vms/$2" ;;
esac
EOF
chmod +x "$T/faketart"; export TART="$T/faketart"
vm() { mkdir -p "$TART_HOME/vms/$1"; echo "$2" >"$TART_HOME/vms/$1/state"; echo x >"$TART_HOME/vms/$1/disk"; old "$TART_HOME/vms/$1"; }
hourago() { touch -t "$(date -v-1H +%Y%m%d%H%M)" "$@"; }
vm tart-qa15 stopped                                   # the standing guest
vm tart-repo-qa1 stopped; echo MERGED >"$T/prview/1" # PR merged
vm tart-repo-qa2 stopped; mkdir -p "$S/evidence/pr-2" "$S/evidence-wt/pr-2"; echo a >"$S/evidence/pr-2/shot"; echo a >"$S/evidence-wt/pr-2/shot"
hourago "$S/evidence/pr-2/shot"; echo OPEN >"$T/prview/2" # evidence published
vm tart-repo-qa3 stopped; echo OPEN >"$T/prview/3"   # open PR, no evidence made
vm tart-repo-qa4 stopped; mkdir -p "$S/evidence/pr-4" "$S/evidence-wt/pr-4"; echo a >"$S/evidence-wt/pr-4/shot"
hourago "$S/evidence-wt/pr-4/shot"; echo b >"$S/evidence/pr-4/new" # a newer file not published yet
vm tart-repo-qa5 running; echo MERGED >"$T/prview/5" # guest running
vm tart-repo-qa6 stopped; echo MERGED >"$T/prview/6"; touch "$TART_HOME/vms/tart-repo-qa6/disk" # used just now
# vm.sh clones (<image>-<n>): the image itself is never a clone
mkdir -p "$S/vm"
vm tart-qa27 stopped                                     # the image
vm tart-qa27-1 stopped; echo 99999999 >"$S/vm/tart-qa27-1.pid"; echo x >"$S/vm/tart-qa27-1.log"; old "$S/vm" # stopped, idle, dead pid
vm tart-qa27-2 stopped; echo $$ >"$S/vm/tart-qa27-2.pid"  # a live pid holds it
vm tart-qa27-3 running                                   # running
vm tart-qa27-4 stopped; touch "$TART_HOME/vms/tart-qa27-4/disk" # used just now
out="$(bash "$bin/disk-sweep.sh" --dry-run 2>&1)"
check "guests dry run: nothing removed" kept "$(exists "$TART_HOME/vms/tart-repo-qa1")"
check "guests dry run: says what it would remove" 1 "$(grep -c 'would remove QA guest clone tart-repo-qa1' <<<"$out")"
check "vm.sh clone dry run: says what it would remove, with size" 1 "$(grep -c 'would remove QA guest clone tart-qa27-1 ([0-9.]*G)' <<<"$out")"
check "vm.sh clone dry run: nothing removed" kept "$(exists "$TART_HOME/vms/tart-qa27-1")"
FACTORY_DISK_LOW_GB=0 bash "$bin/disk-sweep.sh" --now >/dev/null 2>&1
check "guest of a merged PR: removed" gone "$(exists "$TART_HOME/vms/tart-repo-qa1")"
check "guest with published evidence: removed" gone "$(exists "$TART_HOME/vms/tart-repo-qa2")"
check "standing guest: kept" kept "$(exists "$TART_HOME/vms/tart-qa15")"
check "open PR, no evidence made: kept" kept "$(exists "$TART_HOME/vms/tart-repo-qa3")"
check "evidence not published: kept" kept "$(exists "$TART_HOME/vms/tart-repo-qa4")"
check "running guest: kept" kept "$(exists "$TART_HOME/vms/tart-repo-qa5")"
check "guest used just now: kept" kept "$(exists "$TART_HOME/vms/tart-repo-qa6")"
check "vm.sh clone stopped and idle: removed" gone "$(exists "$TART_HOME/vms/tart-qa27-1")"
check "vm.sh clone removed: its pid file too" gone "$(exists "$S/vm/tart-qa27-1.pid")"
check "vm.sh clone removed: its log too" gone "$(exists "$S/vm/tart-qa27-1.log")"
check "guest image: kept" kept "$(exists "$TART_HOME/vms/tart-qa27")"
check "vm.sh clone with a live pid: kept" kept "$(exists "$TART_HOME/vms/tart-qa27-2")"
check "vm.sh clone running: kept" kept "$(exists "$TART_HOME/vms/tart-qa27-3")"
check "vm.sh clone used just now: kept" kept "$(exists "$TART_HOME/vms/tart-qa27-4")"
check "image cache: kept" kept "$(exists "$TART_HOME/cache/OCIs")"
out="$(FACTORY_DISK_LOW_GB=100000 bash "$bin/disk-sweep.sh" --now 2>&1)"
check "disk still low: names the largest users" 1 "$(grep -c 'largest remaining users' <<<"$out")"

# tick.sh starts it in the background, unless FACTORY_DISK_SWEEP=0.
check "tick.sh starts disk-sweep.sh" 1 "$(grep -c 'nohup bash "$B/disk-sweep.sh"' "$bin/tick.sh")"

[ "$fails" -eq 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
