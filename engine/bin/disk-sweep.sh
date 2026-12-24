#!/usr/bin/env bash
# Disk sweep: keeps the machine's disk from filling with Rust builds the factory and its Orca workspaces leave behind.
# bot-cleanup.sh only looks at <repo>-wt/bot-* and a slot is only checked for size when a run takes it, so three things grew
# unchecked (2026-12-05/06: 6.6G and 8.6G free, ~90G of builds in a day and a half):
#   1. Orca workspaces of this repo (as `orca worktree list` gives them, made by the owner, Monica or the Medic) whose PR is merged or closed:
#      the workspace is removed (through `orca worktree rm`, so Orca forgets it too; git if Orca cannot be reached).
#   2. The real target/ folder of an Orca workspace that is still open but has not been built in FACTORY_DISK_WS_TARGET_IDLE_HOURS.
#      1 and 2 touch folders the owner made, not the factory: they run only with FACTORY_DISK_SWEEP_WORKSPACES=1 (config.sh; off by default).
#   3. A build slot (<repo>-wt/.targets/pool.<n>, or an old per-station <station>[.<n>]) no worktree holds and nothing used in FACTORY_DISK_SLOT_IDLE_HOURS:
#      emptied under the station's workspace lock, so a run cannot take it meanwhile (bot-workspace.sh picks slots under that lock).
#   0. Every tick (#426): a bot-* worktree whose run's lease is done or expired, clean, pushed and idle, is removed through
#      bot-cleanup.sh, so a run that skipped RUN.md step 5 frees its build slot at the next tick, not after the 3-hour age sweep.
#   4. QA guest clones (30+ GB each, #369): removed when the guest does not run and nothing names it, and it was idle
#      FACTORY_DISK_SLOT_IDLE_HOURS. vm.sh's clones (<FACTORY_VM_IMAGE>-<n>) hold no evidence (vm.sh shot writes to the host): also kept
#      while $STATE/vm/<name>.pid holds a live pid, and removed with their $STATE/vm files, as vm.sh does. Older per-PR clones
#      (tart-<project>-qa<pr>, <project> = the main checkout's folder name) are removed only once the PR's evidence is saved (the PR is merged or closed, or evidence-wt/pr-<n> holds
#      every file QA made for it). The image itself and any other name (the standing guest, e.g. tart-qa15) are never removed. The guest
#      image cache (~/.tart/cache/OCIs) is only counted and reported, never removed: a rebuilt standing guest would need a long download.
# Never removes a workspace with uncommitted changes, with a HEAD on no remote branch, pinned in Orca, or one a process works in;
# never touches the owner's checkout, models or caches. Everything it deletes cargo can rebuild.
# Nhịp starts it in the background at the end of each tick (tick.sh); it runs at most every FACTORY_DISK_SWEEP_MIN minutes, every
# tick while the disk has less than FACTORY_DISK_LOW_GB free. Still low after a sweep: one line in nhip/error.log (calls the Medic),
# at most every 6 hours. Each removal and each sweep that freed space is one runs.jsonl line (station=disk-sweep, ref=disk).
#   disk-sweep.sh            sweep if due
#   disk-sweep.sh --now      sweep now
#   disk-sweep.sh --dry-run  print what a sweep would remove, change nothing
# Off: FACTORY_DISK_SWEEP=0 (config.sh or project.env), or `touch $STATE/nhip/disk-sweep-off`. Test: factory/tests/disk-sweep-test.sh
. "$(dirname "$0")/lib.sh"
trap - ERR # a step that fails is skipped and logged, never fatal: the sweep must not stop half way because one folder misbehaves
set +e
mode="${1:-}"
N="$STATE_DIR/nhip"; mkdir -p "$N"
[ "${FACTORY_DISK_SWEEP:-1}" != 0 ] && [ ! -f "$N/disk-sweep-off" ] || exit 0
if [ -z "${DISK_SWEEP_LOCKED:-}" ]; then # one sweep at a time; another one running → nothing to do
	DISK_SWEEP_LOCKED=1 /usr/bin/lockf -k -t 0 "$N/disk-sweep.lock" bash "$0" "$@" 2>/dev/null
	rc=$?; [ "$rc" -eq 75 ] && exit 0; exit "$rc"
fi

M="$FACTORY_MAIN_CHECKOUT"
TARGETS="$M-wt/.targets"
TN="${FACTORY_SHARED_TARGET:-target}" # the build folder's name in a worktree (config.sh FACTORY_SHARED_TARGET)
EVERY="${FACTORY_DISK_SWEEP_MIN:-60}"
LOW="${FACTORY_DISK_LOW_GB:-40}"
WS_IDLE=$(( ${FACTORY_DISK_WS_IDLE_HOURS:-2} * 60 ))
WS_TARGET_IDLE=$(( ${FACTORY_DISK_WS_TARGET_IDLE_HOURS:-24} * 60 ))
SLOT_IDLE=$(( ${FACTORY_DISK_SLOT_IDLE_HOURS:-6} * 60 ))
NOW="$(date +%s)"

free_kb() { df -k "$M" | awk 'NR==2{print $4}'; }
gb() { awk -v k="$1" 'BEGIN{printf "%.1f", k / 1048576}'; }
size_kb() { du -sk "$1" 2>/dev/null | cut -f1; }
# The working folder of every process, read once: a cargo or app started inside a folder may not name it on its command line.
CWDS="$(lsof -a -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')"
busy() { # path → 0 when a process works in it or names it
	awk -v p="$1" '$0 == p || index($0, p "/") == 1 {f=1} END {exit !f}' <<<"$CWDS" && return 0
	pgrep -f -- "$1" >/dev/null 2>&1
}
recent() { [ -n "$(find "$1" -maxdepth 3 -mmin "-$2" -print 2>/dev/null | head -1)" ]; } # path minutes
note() { echo "disk-sweep: $*"; }
act() { # result note command... → runs the command (dry run: only prints), logs one runs.jsonl line when it worked
	local r="$1" n="$2"; shift 2
	if [ "$mode" = --dry-run ]; then note "would $n"; return 0; fi
	"$@" >/dev/null 2>&1
	case $? in
	0) note "$n"; log_run disk-sweep disk "$r" 0 "$n" ;;
	75) note "skipped (a run holds its lock): $n" ;;
	*) note "FAILED: $n"; echo "$(date -u +%FT%TZ) disk-sweep.sh: could not $n" >>"$STATE_DIR/logs/errors.log" ;;
	esac
}

# 0. Finished bot runs (#426), every tick, before the "due" check: a bot-* worktree whose run's lease (recorded by bot-workspace.sh)
#    is done or expired is removed through bot-cleanup.sh when it is clean, pushed and no process works in it, so its build slot is
#    free within one tick instead of after the FACTORY_WT_MAX_AGE_HOURS age sweep. Kept ones keep their slot (#213); why each
#    is kept is printed when the disk is low.
run_live() { # key:at → 0 while that run still holds its lease
	local k="${1%%:*}"
	case "$k" in '' | *[!a-z0-9-]*) return 1 ;; esac
	[ -f "$N/$k.lease" ] && [ "$(jq -r '.at' "$N/$k.lease" 2>/dev/null)" = "${1#*:}" ]
}
kept_slots=""
for d in "$M"-wt/bot-*; do
	[ -d "$d" ] || continue
	l="$(cat "$(git -C "$d" rev-parse --absolute-git-dir 2>/dev/null)/factory-lease" 2>/dev/null)"
	if [ -z "$l" ]; then kw="no lease recorded (age sweep after ${FACTORY_WT_MAX_AGE_HOURS:-3}h)"
	elif run_live "$l"; then kw="run still going (lease $l)"
	elif busy "$d"; then kw="a process works in it"
	elif [ -n "$(git -C "$d" status --porcelain 2>/dev/null)" ]; then kw="uncommitted changes"
	elif [ -z "$(git -C "$d" branch -r --contains HEAD 2>/dev/null)" ]; then kw="HEAD not pushed to a remote"
	else act ws-removed "remove finished run $(basename "$d") (lease $l done)" bash "$(dirname "$0")/bot-cleanup.sh" "$d"; continue
	fi
	[ ! -L "$d/$TN" ] || kept_slots+="$(basename "$d") holds slot $(basename "$(readlink "$d/$TN")"): $kw"$'\n'
done

before="$(free_kb)"
last="$(cat "$N/disk-sweep-last" 2>/dev/null || echo 0)"
if [ "$mode" != --now ] && [ "$mode" != --dry-run ] && [ $((NOW - last)) -lt $((EVERY * 60)) ] && [ "$before" -ge $((LOW * 1048576)) ]; then exit 0; fi
[ "$mode" = --dry-run ] || echo "$NOW" >"$N/disk-sweep-last"

# 1 + 2 only when the owner asked for them (FACTORY_DISK_SWEEP_WORKSPACES=1): these are the owner's own workspaces. The block
# down to its closing "fi" is left unindented.
if [ "${FACTORY_DISK_SWEEP_WORKSPACES:-0}" = 1 ]; then
# Which workspaces exist is asked of Orca (no folder layout is assumed, each machine keeps them where Orca puts them).
# FACTORY_DISK_EXTRA_WORKSPACES: optional extra folders, each holding workspaces (one per subfolder), for worktrees made without Orca.
# ORCA set: only that one. Otherwise the app's own CLI first, then the one on PATH: a shortcut on PATH can be unreadable
# (/usr/local/bin/orca is a root-only link on some Macs: "Unable to determine Orca.app path"), and a list that is not JSON
# used to look like "no workspaces", so the sweep removed nothing and said nothing (2026-12-06).
LIST=""
for o in ${ORCA:-/Applications/Orca.app/Contents/Resources/bin/orca $(command -v orca 2>/dev/null)}; do
	[ -x "$o" ] || continue
	out="$("$o" worktree list --json 2>&1)"
	if jq -e '.result.worktrees | type == "array"' <<<"$out" >/dev/null 2>&1; then ORCA="$o"; LIST="$out"; break; fi
	why="$o: $(head -1 <<<"$out" | cut -c1-200)"
done
ORCA="${ORCA:-/Applications/Orca.app/Contents/Resources/bin/orca}"
if [ -z "$LIST" ]; then
	note "could not list the Orca workspaces (${why:-no orca found}); workspaces skipped, build slots still swept"
	[ "$mode" = --dry-run ] || echo "$(date -u +%FT%TZ) disk-sweep.sh: could not list the Orca workspaces, so none were checked: ${why:-no orca found}" >>"$STATE_DIR/logs/errors.log"
fi
pinned="$(jq -r '.result.worktrees[]? | select(.isPinned) | .path' <<<"$LIST" 2>/dev/null || true)"
workspaces() {
	jq -r '.result.worktrees[]? | select(.isMainWorktree | not) | .path' <<<"$LIST" 2>/dev/null || true
	local x d; for x in ${FACTORY_DISK_EXTRA_WORKSPACES:-}; do for d in "$x"/*/; do [ -d "$d" ] && echo "${d%/}"; done; done
}
rm_ws() { # path: through Orca so it forgets the workspace; plain git when Orca is not reachable
	"$ORCA" worktree rm --worktree "path:$1" --force --json >/dev/null 2>&1 && [ ! -d "$1" ] && return 0
	git -C "$M" worktree remove --force "$1"
}

# 1 + 2. Workspaces of this repo, except the owner's checkout and the folders bot-cleanup.sh and nhip.sh look after
workspaces | sort -u | while IFS= read -r d; do
	[ -d "$d" ] || continue
	case "$d" in "$M" | "$M-wt/bot-"* | "$M-wt/factory-live" | "$M-wt/.targets"*) continue ;; esac
	[ "$(git -C "$d" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" = "$COMMON_DIR" ] || continue
	busy "$d" && continue
	b="$(git -C "$d" branch --show-current 2>/dev/null)"
	st=""; [ -z "$b" ] || st="$(gh pr list -R "$FACTORY_REPO" --head "$b" --state all --json state -q '.[0].state // ""' 2>/dev/null)"
	if { [ "$st" = MERGED ] || [ "$st" = CLOSED ]; } && ! recent "$d" "$WS_IDLE" && ! grep -qxF "$d" <<<"$pinned" &&
		[ -z "$(git -C "$d" status --porcelain 2>/dev/null)" ] && [ -n "$(git -C "$d" branch -r --contains HEAD 2>/dev/null)" ]; then
		act ws-removed "remove workspace $(basename "$d") ($b, PR $(tr "[:upper:]" "[:lower:]" <<<"$st"), $(gb "$(size_kb "$d")")G)" rm_ws "$d"
		continue
	fi
	t="$d/$TN"
	if [ -d "$t" ] && [ ! -L "$t" ] && ! recent "$t" "$WS_TARGET_IDLE"; then
		act target-removed "remove unused build $(basename "$d")/$TN ($(gb "$(size_kb "$t")")G)" rm -rf "$t"
	fi
done
fi # FACTORY_DISK_SWEEP_WORKSPACES

# 3. Build slots no worktree holds
held="$(for l in "$M"-wt/*/"$TN"; do if [ -L "$l" ]; then readlink "$l"; fi; done)"
empty_slot() { # slot station → empty it while holding the lock runs take a slot under (pool.<n>: .pool.lock; lockf exits 75 when a run holds it)
	# Under the lock, check again that no worktree took it since the list above was read.
	/usr/bin/lockf -k -t 0 "$TARGETS/.$2.lock" bash -c 'for l in "$2"-wt/*/"$3"; do [ "$(readlink "$l" 2>/dev/null)" != "$1" ] || exit 0; done
		find "$1" -mindepth 1 -maxdepth 1 -exec rm -rf {} +' _ "$1" "$M" "$TN"
}
for s in "$TARGETS"/*/; do
	s="${s%/}"; [ -d "$s" ] || continue
	[ -n "$(ls -A "$s" 2>/dev/null)" ] || continue
	grep -qxF "$s" <<<"$held" && continue
	busy "$s" && continue
	recent "$s" "$SLOT_IDLE" && continue
	k="$(basename "$s")"; station="${k%.[0-9]*}"
	act slot-emptied "empty build slot $k ($(gb "$(size_kb "$s")")G)" empty_slot "$s" "$station"
done

# 4. QA guest clones (the tart VMs); the image cache is reported only
TART_HOME="${TART_HOME:-$HOME/.tart}"; TART="${TART:-tart}"
cache="$TART_HOME/cache/OCIs"
[ ! -d "$cache" ] || note "guest image cache $(gb "$(size_kb "$cache")")G (reported only, never removed)"
IMAGE="${FACTORY_VM_IMAGE:-tart-qa27}"; VMS="$STATE_DIR/vm"
drop_clone() { "$TART" delete "$1" && rm -f "$VMS/$1".*; } # name → as vm.sh cleanup, so no pid or log is left behind
saved() { # pr → 0 when the PR's QA evidence needs nothing from the guest any more
	local pr="$1" st ev="$STATE_DIR/evidence/pr-$1" pub="$STATE_DIR/evidence-wt/pr-$1"
	st="$(gh pr view "$pr" -R "$FACTORY_REPO" --json state -q .state 2>/dev/null)"
	{ [ "$st" = MERGED ] || [ "$st" = CLOSED ]; } && return 0
	[ -d "$ev" ] || return 1 # no evidence made here: nothing is known, keep it
	[ -n "$(ls -A "$pub" 2>/dev/null)" ] && [ -z "$(find "$ev" -type f -newer "$pub" 2>/dev/null | head -1)" ]
}
"$TART" list 2>/dev/null | awk '$1 == "local" {print $2, $NF}' | while read -r vm state; do
	pr=""
	case "$vm" in
	"$IMAGE"-[0-9]*) case "${vm#"$IMAGE"-}" in *[!0-9]*) continue ;; esac ;;
	"tart-$(basename "$M")-qa"[0-9]*) pr="${vm#"tart-$(basename "$M")-qa"}"; case "$pr" in *[!0-9]*) continue ;; esac ;;
	*) continue ;;
	esac
	[ "$state" = running ] && continue
	d="$TART_HOME/vms/$vm"; [ -d "$d" ] || continue
	busy "$vm" && continue
	recent "$d" "$SLOT_IDLE" && continue
	if [ -z "$pr" ]; then
		pid="$(cat "$VMS/$vm.pid" 2>/dev/null)"; [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && continue
		act guest-removed "remove QA guest clone $vm ($(gb "$(size_kb "$d")")G)" drop_clone "$vm"
		continue
	fi
	saved "$pr" || { note "keep QA guest $vm: evidence of PR $pr is not saved"; continue; }
	act guest-removed "remove QA guest clone $vm ($(gb "$(size_kb "$d")")G, PR $pr)" "$TART" delete "$vm"
done

git -C "$M" worktree prune 2>/dev/null
[ "$mode" != --dry-run ] || exit 0
after="$(free_kb)"; freed=$((after - before))
note "free $(gb "$before")G → $(gb "$after")G"
[ "$freed" -lt 1048576 ] || log_run disk-sweep disk swept 0 "freed $(gb "$freed")G, $(gb "$after")G free"
if [ "$after" -lt $((LOW * 1048576)) ]; then
	printf '%s' "$kept_slots" | while IFS= read -r k; do note "kept: $k"; done
	told="$(cat "$N/disk-low-told" 2>/dev/null || echo 0)"
	note "largest remaining users: $(du -sk "$TARGETS"/* "$TART_HOME"/vms/* "$cache" 2>/dev/null | sort -rn | head -5 | awk '{printf "%s %.1fG; ", $2, $1 / 1048576}')"
	if [ $((NOW - told)) -ge 21600 ]; then
		echo "$NOW" >"$N/disk-low-told"
		echo "$(date -u +%FT%TZ) disk low: $(gb "$after")G free after the disk sweep (below FACTORY_DISK_LOW_GB=$LOW); largest users: $(du -sk "$TARGETS"/* "$TART_HOME"/vms/* "$cache" 2>/dev/null | sort -rn | head -3 | awk '{printf "%s %.1fG, ", $2, $1 / 1048576}')look at the Orca workspaces (orca worktree list), du -sh $TARGETS/*, and the user caches" >>"$N/error.log"
	fi
fi
exit 0
