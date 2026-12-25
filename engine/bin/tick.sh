#!/usr/bin/env bash
# Nhịp (#118): the only precheck of the automation "<project> · Nhịp" (every 5 minutes), replacing one automation per station.
# For each station in factory/stations.tsv: a new cron slot → the station's precheck → a machine slot (~/.orca/bin/slot.sh)
# → a one-off run for the station's bot on the right model of its fallback chain (`orca automations create --once`) → lease.
# Exit 1: normal, Nhịp spends no model run. Exit 0: alarm (the Nhịp run reads nhip/error.log and tells the owner),
# at most once an hour. The automation wraps it: `$STATE/bin/nhip.sh; [ $? -eq 1 ] && exit 1; exit 0`, so a missing file or a
# syntax error (any code other than 1) also becomes an alarm. nhip.sh (#255) first moves the factory's own worktree
# <checkout>-wt/factory-live to origin/main and runs this file from there, so the tick, the prompts it writes and the prechecks
# are the merged version; the owner's checkout is not read for scripts. TICK_T0: when nhip.sh started (the budget counts from it).
#   tick.sh --seed   writes .slot = the latest slot for each station that has none (setup-bots.sh calls it when switching to Nhịp,
#                    so a job the old schedule just ran is not dispatched again).
# State in $STATE/nhip/ (not committed): <key>.slot, <key>.lease, <key>.wait, slot-wait, last, begin, alarm-last,
# error.log, paused. Tests: TICK_NOW=<epoch>, FACTORY_STATIONS=<table>, ORCA=<fake orca>, SLOT=<fake slot.sh>;
# test: factory/tests/tick-test.sh
# #275: the tick ends only through verdict, the lock or --seed (TICK_DONE). Any other end, such as a merged config.sh or
# lib.sh that stops while loading (a failing command, an unset variable, a missing tool), is logged and exits 2 or higher,
# an alarm, never 1 ("no work"). Not 0 either: bash 3.2 with set -eu exits 0 on an unset variable in a sourced file.
TICK_DONE=""
trap 'rc=$?; [ -n "$TICK_DONE" ] || { c="$(git -C "$(dirname "$0")" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" &&
	mkdir -p "$c/factory/nhip" && echo "$(date -u +%FT%TZ) tick.sh stopped before its verdict (code $rc), e.g. loading config.sh or lib.sh" >>"$c/factory/nhip/error.log" || true
	[ "$rc" -gt 1 ] || rc=2; exit "$rc"; }' EXIT
. "$(dirname "$0")/lib.sh"
N="$STATE_DIR/nhip"; mkdir -p "$N"
export TICK_T0="${TICK_T0:-$(date +%s)}"
if [ -z "${TICK_LOCKED:-}" ]; then # one tick at a time; if another tick holds the lock, stop quietly
	w=0; [ "${1:-}" != --seed ] || w=30 # --seed (setup-bots.sh) waits for a running tick to finish
	rc=0; TICK_LOCKED=1 /usr/bin/lockf -k -t "$w" "$N/tick.lock" "$0" "$@" 2>/dev/null || rc=$?
	TICK_DONE=1 # the locked tick's verdict, or 75: another tick holds the lock
	[ "$rc" -eq 75 ] && exit 1
	exit "$rc"
fi
B="$FACTORY_DIR/bin"; M="$FACTORY_MAIN_CHECKOUT"; P="$(basename "$M")"; TZ_="${FACTORY_TZ:-UTC}"
ORCA="${ORCA:-/Applications/Orca.app/Contents/Resources/bin/orca}"
SLOT="${SLOT:-$HOME/.orca/bin/slot.sh}"
TABLE="${FACTORY_STATIONS:-$FACTORY_DIR/stations.tsv}"
# A table saved in the Team panel runs at once (live/stations.tsv, written by the Bot Factory plugin), until main has it: used while
# main's table is still the blob it was saved over (live/stations.base); dropped once main has the same table, or moved on.
LIVE="$STATE_DIR/live"
if [ -z "${FACTORY_STATIONS:-}" ] && [ -s "$LIVE/stations.tsv" ]; then
	if cmp -s "$LIVE/stations.tsv" "$TABLE"; then rm -rf "$LIVE"
	elif [ "$(git hash-object "$TABLE" 2>/dev/null)" = "$(head -1 "$LIVE/stations.base" 2>/dev/null)" ]; then TABLE="$LIVE/stations.tsv"
	else echo "$(date -u +%FT%TZ) main changed stations.tsv after the Team panel's save; running main's table" >>"$N/error.log"; rm -rf "$LIVE"; fi
fi
NOW="${TICK_NOW:-$(date +%s)}"
BUDGET="${TICK_BUDGET:-90}" # seconds from TICK_T0; stations not reached wait for the next tick (Nhịp's precheck has 120 seconds)
rm -f "$N/.alarm"

err() { echo "$(date -u +%FT%TZ) $*" >>"$N/error.log"; }
alarm() { # reason → error.log; this tick becomes an alarm if none was raised in the last hour
	err "alarm: $*"
	local a; a="$(cat "$N/alarm-last" 2>/dev/null || echo 0)"
	[ $((NOW - a)) -lt 3600 ] || { echo "$NOW" >"$N/alarm-last"; touch "$N/.alarm"; }
}
verdict() { TICK_DONE=1; [ -f "$N/.alarm" ] && exit 0; exit 1; }
trap 'err "error $? at tick.sh:$LINENO: $BASH_COMMAND"; alarm "tick.sh failed midway"; verdict' ERR
put() { printf '%s\n' "$2" >"$1.tmp.$$" && mv "$1.tmp.$$" "$1"; } # file content, written as tmp+mv

slots() { # prints "key<TAB>slot": epoch of the latest cron time ≤ NOW (in FACTORY_TZ, searching back 8 days)
	python3 -I - "$NOW" "$TZ_" "$TABLE" <<'PY'
import sys, datetime, zoneinfo, re
now, tz = int(sys.argv[1]), zoneinfo.ZoneInfo(sys.argv[2])
def field(s, lo, hi):
    out = set()
    for part in s.split(","):
        rng, _, step = part.partition("/")
        if rng == "*": a, b = lo, hi
        elif "-" in rng: a, b = map(int, rng.split("-"))
        else: a = int(rng); b = hi if step else a
        out.update(range(a, b + 1, int(step or 1)))
    return out
for line in open(sys.argv[3], encoding="utf-8"):
    if not line.strip() or line.startswith("#"): continue
    f = line.rstrip("\n").split("\t"); c = f[5].split()
    # The key names state files ($STATE/nhip/<key>.*): a plain name only, never a path. Such a row is not a station.
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]*", f[0]):
        print(f"station table: row with a bad key skipped: {f[0][:40]!r}", file=sys.stderr); continue
    mi, hr, dom, mon, dow = field(c[0], 0, 59), field(c[1], 0, 23), field(c[2], 1, 31), field(c[3], 1, 12), field(c[4], 0, 7)
    if 7 in dow: dow.add(0)
    t = datetime.datetime.fromtimestamp(now - now % 60, tz)
    for _ in range(8 * 1440):
        if t.minute in mi and t.hour in hr and t.month in mon:
            d, w = t.day in dom, t.isoweekday() % 7 in dow
            if (d or w) if (c[2] != "*" and c[4] != "*") else (d and w):
                print(f"{f[0]}\t{int(t.timestamp())}"); break
        t -= datetime.timedelta(minutes=1)
PY
}
row() { awk -F'\t' -v k="$1" '$1==k' "$TABLE"; }
slot_of() { awk -F'\t' -v k="$1" '$1==k{print $2}' <<<"$SLOTS"; }
ttl_of() { # section → lease minutes: the first matching "<glob>=<minutes>" of FACTORY_LEASE_TTL (config.sh), else 60
	local p
	for p in ${FACTORY_LEASE_TTL:-}; do
		# shellcheck disable=SC2254
		case "$1" in ${p%%=*}) echo "${p#*=}"; return ;; esac
	done
	echo 60
}

SLOTS="$(slots)"
if [ "${1:-}" = --seed ]; then
	while IFS=$'\t' read -r k s; do [ -f "$N/$k.slot" ] || put "$N/$k.slot" "$s"; done <<<"$SLOTS"
	TICK_DONE=1; exit 0
fi

if [ -f "$N/paused" ]; then # paused by the owner; after 24 hours remind once
	[ -n "$(find "$N/paused" -mmin +1440)" ] && [ ! -f "$N/paused-told" ] && { touch "$N/paused-told"; alarm "Nhịp paused for over 24 hours ($N/paused)"; }
	verdict
fi
rm -f "$N/paused-told"
[ -z "${NHIP_ERR:-}" ] || alarm "nhip.sh: $NHIP_ERR" # the launcher could not move or create factory-live (#275)
# The previous tick started but never finished (hung, or cut by Orca after 120 seconds): alarm. A sleeping machine starts no tick, so no false alarm.
b="$(cat "$N/begin" 2>/dev/null || echo 0)"; l="$(cat "$N/last" 2>/dev/null || echo 0)"
[ "$b" -le "$l" ] || alarm "tick at $(date -r "$b" '+%d/%m %H:%M') did not finish (hung or over the precheck time)"
put "$N/begin" "$NOW"

# A station is due when its slot is newer than its .slot. Stations waiting for a machine slot (.wait holds when the wait began) go first, longest wait
# first; the rest in table order (K8: no station loses the machine slot forever).
newer() { local s; s="$(slot_of "$1")"; [ -n "$s" ] && [ "$s" -gt "$(cat "$N/$1.slot" 2>/dev/null || echo 0)" ]; }
due="$(i=0; while IFS=$'\t' read -r k s; do
	i=$((i + 1)); [ -n "$k" ] || continue
	if newer "$k"; then printf '%s\t%s\t%s\n' "$(cat "$N/$k.wait" 2>/dev/null || echo 9999999999)" "$i" "$k"; else rm -f "$N/$k.wait"; fi
done <<<"$SLOTS" | sort -n -k1,1 -k2,2 | cut -f3 | tr '\n' ' ')"

# Model limits: read once per tick, only when a station is due or a lease exists (lane.sh's rules).
# Every label other than codex, omp and cursor runs on Claude, so the account's 5-hour/weekly limit stops it (claude-limited.sh).
# omp runs on OMP with an Anthropic API key (pay per token, see docs/INSTALL.md): no subscription limit, so it is never limited here.
# cursor (cursor-limited.sh; read only when a station's chain or a lease names it): exit 0, a limit or sign-in error was read, so
# its runs died: no new run, and rule d releases its leases. Exit 4 (rest: the CLI is missing, or the last runs failed for a
# reason nobody knows): no new run, but no lease is released, a run that is going may be fine. Exit 3 (a plan that refuses
# named models) rests only the links other than cursor:auto and cursor:default (Orca's id for Auto), and releases no lease.
LIM_fable=1 LIM_codex=1 LIM_claude=1 LIM_cursor=1 LIM_cursor_rest=1 LIM_cursor_named=1
if [ -n "$due" ] || ls "$N"/*.lease >/dev/null 2>&1; then
	"$B/fable-limited.sh" 2>/dev/null && LIM_fable=0
	"$B/codex-limited.sh" 2>/dev/null && LIM_codex=0
	"$B/claude-limited.sh" account 2>/dev/null && LIM_claude=0
	if awk -F'\t' '!/^#/ && ("," $4) ~ /,cursor:/ {f=1} END {exit !f}' "$TABLE" || grep -qs '"model":"cursor"' "$N"/*.lease; then
		cl=0; "$B/cursor-limited.sh" 2>/dev/null || cl=$?
		case "$cl" in 0) LIM_cursor=0 ;; 3) LIM_cursor_named=0 ;; 4) LIM_cursor_rest=0 ;; esac
	fi
fi
limited() { case "$1" in fable) return "$LIM_fable" ;; codex) return "$LIM_codex" ;; cursor) return "$LIM_cursor" ;; omp) return 1 ;; *) return "$LIM_claude" ;; esac; }

# Release a lease: (b) past the station's TTL, (e) the run is over: Orca deletes a one-off run's automation when its run ends,
# so a lease whose automation is no longer listed is released at once, `lease-ended` if the run marked it started, else
# `lease-unstarted` (it ended before bot-workspace.sh). This does not depend on the run remembering lease.sh done (#243: a Ship
# run told "only run ship.sh and report" skipped RUN.md step 5 and held its lease to the TTL, dropping the next slots).
# (c') after 5 minutes, the run fired but Orca skipped it (skipped_*/dispatch_failed, e.g. bot paused): release with
# `lease-skipped`. (c) the run has not started after 15 minutes and never fired (still listed, lastRunAt empty): remove it;
# fired but not marked started is kept until the TTL. (d) the run's model is out of limit (that run died of the limit; the next
# model takes it this tick). (a) is lease.sh done.
skipnote=""
LISTED="" LIST="" # "id<TAB>lastRunAt" from automations list, read once per tick; "?" means the read failed (no release under rules e and c)
listed() { # id → yes (fired) | no (not fired yet) | "" (not listed) | ? (the list could not be read)
	[ "$LIST" != '?' ] || { echo '?'; return; }
	awk -F'\t' -v i="$1" '$1==i{print ($2=="" ? "no" : "yes")}' <<<"$LIST"
}
for f in "$N"/*.lease; do
	[ -f "$f" ] || continue
	k="$(basename "$f" .lease)"
	at="" id="" model="" started=""
	IFS=$'\t' read -r at id model started < <(jq -r '[.at, .automation_id, .model, (.started // "")] | @tsv' "$f" 2>/dev/null) || true
	case "$at" in '' | *[!0-9]*) rm -f "$f"; err "lease $k broken, released"; continue ;; esac
	ttl="$(ttl_of "$(row "$k" | cut -f9)")"; why=""
	[ -n "$LISTED" ] || LISTED=1 LIST="$({ "$ORCA" automations list --json | jq -r '.result.automations[] | "\(.id)\t\(.lastRunAt // "")"'; } 2>/dev/null || echo '?')"
	ran="$(listed "$id")"
	if [ -z "$ran" ]; then
		if [ -n "$started" ]; then why=ended; else why=unstarted skipnote="ended before it started"; fi
	elif [ $((NOW - at)) -gt $((ttl * 60)) ]; then why=ttl
	elif [ -z "$started" ] && [ $((NOW - at)) -gt 300 ]; then
		if [ "$ran" = '?' ]; then :
		elif [ "$ran" = yes ]; then
			# Fired but not started: ask Orca what happened to it. If Orca skipped it (the bot or all of Orca paused, could not
			# dispatch), no session runs: release at once and remove the run, or the station sits idle until the TTL (2–4 hours) after the bot
			# is turned back on. Really running (forgot to pass <lease>) or unreadable: keep until the TTL as before.
			st="$("$ORCA" automations runs --id "$id" --limit 1 --json 2>/dev/null | jq -r '.result.runs[0] | "\(.status // "")\t\(.errorCode // "")"' 2>/dev/null || true)"
			case "${st%%$'\t'*}" in
			skipped_* | dispatch_failed)
				why=skipped; skipnote="${st//$'\t'/ }"
				"$ORCA" automations remove --id "$id" --json >/dev/null 2>&1 || err "could not remove run $id of $k" ;;
			esac
		elif [ $((NOW - at)) -gt 900 ]; then
			why=unstarted
			"$ORCA" automations remove --id "$id" --json >/dev/null 2>&1 || err "could not remove run $id of $k"
		fi
	elif limited "$model"; then
		why=limited
		# The run died of the limit but Orca keeps it waiting and resumes it at the reset, hours or days later, when its work is
		# stale or done by the next model (03–05/12: 33 such resumes, ~400–700k tokens each to find nothing). Remove it.
		[ "$ran" = '?' ] || "$ORCA" automations remove --id "$id" --json >/dev/null 2>&1 || err "could not remove run $id of $k"
	fi
	[ -n "$why" ] || continue
	rm -f "$f"; log_run nhip "$k" "lease-$why" 0 "$model $id${skipnote:+ ($skipnote)}"; skipnote=""
done

station() { # one station: precheck → machine slot → create → lease → .slot. Exit 3 (runs in a subshell): no machine slot.
	local k="$1" s="$2" bot name chain eff cron grace pre sec task
	IFS=$'\t' read -r k bot name chain eff cron grace pre sec task <<<"$(row "$k")"
	# The section is written into the command the run starts with (bot-workspace.sh <section>) and matched against lease globs.
	case "$sec" in '' | *[!a-z0-9-]*) alarm "station $k: section '$sec' is not a plain name (a-z, 0-9, -); station not run"; return 0 ;; esac
	if [ "$pre" != - ]; then
		# shellcheck disable=SC2086
		set -- $pre
		# A precheck is a script of factory/bin, named plainly: a cell with a path in it (../, /) would run any program on the machine.
		case "${1:-}" in '' | */* | .* | -*) alarm "station $k: precheck '${1:-}' is not a script name in $B; station not run"; return 0 ;; esac
		"$B/$1" "${@:2}" >/dev/null 2>&1 || { put "$N/$k.slot" "$s"; rm -f "$N/$k.wait"; return 0; }
	fi
	# A script station (chain "script:-"): the task column is a factory/bin command that does the whole job and logs it
	# (ship.sh, digest.sh), so no model runs: it starts in the background, one at a time (lockf), output in nhip/<key>.log.
	if [ "$chain" = script:- ]; then
		# shellcheck disable=SC2086
		set -- $task
		case "${1:-}" in '' | */* | .* | -*) alarm "station $k: script '${1:-}' is not a script name in $B; station not run"; return 0 ;; esac
		[ -x "$B/$1" ] || [ -f "$B/$1" ] || { alarm "station $k: script $1 not found in $B"; return 0; }
		(cd / && nohup /usr/bin/lockf -k -t 0 "$N/$k.run.lock" bash "$B/$1" "${@:2}" >>"$N/$k.log" 2>&1 </dev/null &)
		put "$N/$k.slot" "$s"; rm -f "$N/$k.wait"
		log_run nhip "$k" dispatched 0 "script $task"
		return 0
	fi
	# Weekly token budget (#3, budget.sh, config.sh FACTORY_BUDGET): a station over it skips this slot (`skip-budget`), like a
	# limited chain. Script stations (ship, digest) spend no model and never get here; the Medic is never skipped. When the
	# spend cannot be read (no or old summary.json), the station is dispatched as before and one `budget-unknown` line a day says why.
	if [ -n "${FACTORY_BUDGET:-}" ] && [ "$sec" != medic ]; then
		local bn brc=0
		bn="$(BUDGET_NOW="$NOW" "$B/budget.sh" "$sec" 2>&1)" || brc=$?
		if [ "$brc" = 0 ]; then put "$N/$k.slot" "$s"; rm -f "$N/$k.wait"; log_run nhip "$k" skip-budget 0 "$bn"; return 0; fi
		if [ "$brc" = 2 ] && [ "$(cat "$N/budget-unknown" 2>/dev/null)" != "$(date -r "$NOW" +%F)" ]; then
			put "$N/budget-unknown" "$(date -r "$NOW" +%F)"; log_run nhip "$k" budget-unknown 0 "$bn"
		fi
	fi
	# Machine gate: exit 1 is "no slot", waiting, not an error: exit (not return) 3, because a function returning 3 fires the
	# caller's ERR trap (#240). Any other code (syntax error 2, cannot run 126/127, killed 137) is a broken gate: alarm, exit 4 (#286).
	if [ -e "$SLOT" ] || [ -L "$SLOT" ]; then # a dangling link is a gate that cannot run (126), not "no gate"
		local g=126 # not executable: bash 3.2 under set -e reports 1 for it, which would read as "no slot"
		[ ! -x "$SLOT" ] || { g=0; "$SLOT" >/dev/null 2>&1 || g=$?; }
		[ "$g" != 1 ] || exit 3
		[ "$g" = 0 ] || { alarm "station $k: machine gate $SLOT exited $g"; exit 4; }
	fi
	local p l m="" agent=claude chosen=""
	IFS=, read -r -a parts <<<"$chain"
	for p in "${parts[@]}"; do
		l="${p%%:*}" m="${p#*:}"
		if [ "$l" = cursor ]; then
			[ "$LIM_cursor_rest" != 0 ] || continue
			case "$m" in auto | default) ;; *) [ "$LIM_cursor_named" != 0 ] || continue ;; esac # a named model the plan refuses
		fi
		limited "$l" || { chosen="$l"; break; }
	done
	# Every model of the chain is out of limit: a run would die at once and wake up stale at the reset, so skip this slot.
	# A limit with no reset time ends after FACTORY_CODEX_PROBE_MIN minutes, and then the stations that are due run again.
	if [ -z "$chosen" ]; then put "$N/$k.slot" "$s"; rm -f "$N/$k.wait"; log_run nhip "$k" skip-limited 0 "$chain"; return 0; fi
	case "$chosen" in codex | omp | cursor) agent="$chosen" ;; esac
	local prompt="Project: $P ($M, GitHub $FACTORY_REPO). Station: $sec. Follow $FACTORY_DIR/RUN.md."
	[ "$task" = - ] || prompt="$prompt Task for this run: $task."
	prompt="$prompt Lease: $k:$NOW." # the run's own <at>: an old run's lease.sh never touches a new run's lease
	# The opening command is in the prompt: the run spends no model call just to read RUN.md (brief.sh prints RUN.md too).
	prompt="$prompt Start with this one command, it prints RUN.md and everything this station must read: cd \"\$($B/bot-workspace.sh $sec $k:$NOW)\" && factory/bin/brief.sh $sec"
	local out id
	out="$("$ORCA" automations create --bot "$bot" --name "$P · $name · $(date -r "$s" '+%d/%m %H:%M')" \
		--agent "$agent" --model "$m" --effort "$eff" --runs-in new --results-to chat --once \
		--by "$(date -u -r $(($(date +%s) + 60)) +%FT%TZ)" --timezone "$TZ_" --prompt "$prompt" --json 2>"$N/create.err" || true)"
	id="$(jq -r '.result.automation.id // empty' <<<"$out" 2>/dev/null || true)"
	if [ -z "$id" ]; then err "station $k: automations create returned no id: $(tr '\n' ' ' <"$N/create.err" | cut -c1-300)"; return 0; fi
	jq -cn --argjson at "$NOW" --argjson slot "$s" --arg id "$id" --arg m "$chosen" \
		'{at:$at, slot:$slot, automation_id:$id, model:$m}' >"$N/$k.lease.tmp" && mv "$N/$k.lease.tmp" "$N/$k.lease"
	put "$N/$k.slot" "$s"; rm -f "$N/$k.wait" "$N/slot-wait" # a dispatch ends the wait episode (#286 K4)
	log_run nhip "$k" dispatched 0 "$chosen $m $id"
}

wait_slot() { # mark a station as waiting for a machine slot; the run log gets one line when the wait begins
	[ ! -f "$N/$1.wait" ] || return 0
	echo "$NOW" >"$N/$1.wait"; log_run nhip "$1" wait-slot 0 "no machine slot"
}
# GitHub access (#246 part 3): a precheck that calls gh fails while gh is signed out and the tick reads that as "no work", so a
# daytime outage was only logged by a station without such a precheck (digest at 21:00). When a station is due, the tick runs
# bot-workspace.sh's two checks (#128) itself; a precheck's own exit code is never read as an outage. An outage gets one
# blocked:auth|remote line (nhip/outage holds when it was logged, so a long outage is logged once) and the Medic, which tells the
# owner (#128), is dispatched this tick, outside its slot, until it has reported (auth-reported). A Medic run still going holds
# its lease, so the loop below sends no second one; a run that died before reporting is followed by a new one on the next due tick.
# Access back after an outage (nhip/outage or auth-reported, reported or not yet): auth-cleared is written as bot-workspace.sh
# does, so has-medic.sh drops the outage's lines (no sign-in request for an outage already over) and a later outage is reported again.
urgent=""
if [ -n "$due" ]; then
	t="${AUTH_TIMEOUT_CMD-$(command -v timeout || command -v gtimeout || true)}" acc="" arc=0
	e="$(trap - ERR; GIT_TERMINAL_PROMPT=0 ${t:+$t 20} git -C "$M" ls-remote -q origin HEAD 2>&1 >/dev/null)" || { arc=$?; acc="blocked:remote git"; }
	[ -n "$acc" ] || e="$(trap - ERR; ${t:+$t 20} gh auth status -h github.com 2>&1 >/dev/null)" || { arc=$?; acc="blocked:auth gh"; }
	if [ -n "$acc" ]; then
		[ -f "$N/outage" ] || { put "$N/outage" "$(now)"; log_run nhip auth "${acc% *}" 0 "${acc#* } failed: $(access_line "$e" "$arc")"; }
		mk="$(awk -F'\t' '$9=="medic"{print $1; exit}' "$TABLE")"
		if [ -n "$mk" ] && [ -n "$(slot_of "$mk")" ] && [ ! -e "$STATE_DIR/auth-reported" ]; then
			urgent="$mk"; due="$mk $(tr ' ' '\n' <<<"$due" | { grep -vxF "$mk" || true; } | tr '\n' ' ')"
		fi
	else
		if [ -e "$N/outage" ] || [ -e "$STATE_DIR/auth-reported" ]; then
			put "$STATE_DIR/auth-cleared" "$(now)"; rm -f "$N/outage" "$STATE_DIR/auth-reported"
		fi
	fi
fi

noslot=0
for k in $due; do
	s="$(slot_of "$k")"
	[ ! -f "$N/$k.lease" ] || continue # the previous run is still going: no duplicate dispatch, .slot unchanged
	grace="$(row "$k" | cut -f7)"
	case "$grace" in '' | *[!0-9]*) alarm "station $k: grace '$grace' is not a number of minutes; using 10"; grace=10 ;; esac # never text inside $(( ))
	if [ "$k" != "$urgent" ] && [ $((NOW - s)) -gt $((grace * 60)) ]; then
		put "$N/$k.slot" "$s"; rm -f "$N/$k.wait"; log_run nhip "$k" skip-grace 0 "slot $(date -r "$s" '+%d/%m %H:%M')"
		continue
	fi
	[ "$noslot" = 0 ] || { wait_slot "$k"; continue; }
	[ $(($(date +%s) - TICK_T0)) -lt "$BUDGET" ] || break
	rc=0
	set +e
	(trap 'err "station $k: error $? at tick.sh:$LINENO: $BASH_COMMAND"; exit 2' ERR; set -e; station "$k" "$s")
	rc=$?; set -e
	case "$rc" in 0 | 4) ;; 3) noslot=1; wait_slot "$k" ;; *) alarm "station $k failed (code $rc)" ;; esac
done
# A long wait for a machine slot (#286): slot-wait holds "<episode start> <last wait> <alarmed 0|1>". The episode starts at a tick
# where the gate said no slot, ends at the next dispatch, and also restarts when no station waited for WAIT_ALARM (e.g. overnight).
# Waiting WAIT_ALARM with nothing dispatched raises one alarm per episode, whichever station waits (the Medic too, K5).
WAIT_ALARM=7200
if [ "$noslot" = 1 ]; then
	w0="" w1="" told=""
	read -r w0 w1 told 2>/dev/null <"$N/slot-wait" || true
	case "$w0$w1" in '' | *[!0-9]*) w0="$NOW" w1="$NOW" told=0 ;; esac
	[ $((NOW - w1)) -le "$WAIT_ALARM" ] || { w0="$NOW"; told=0; }
	if [ "${told:-0}" != 1 ] && [ $((NOW - w0)) -ge "$WAIT_ALARM" ]; then
		alarm "no machine slot for $(((NOW - w0) / 60)) minutes: stations wait and nothing was dispatched ($SLOT exits 1)"
		[ ! -f "$N/.alarm" ] || told=1 # told only once an alarm tick really went out: a line held back by the hourly limit retries
	fi
	put "$N/slot-wait" "$w0 $NOW ${told:-0}"
fi
# Disk sweep (disk-sweep.sh): started in the background so it never uses the tick's time; it decides itself whether it is due
# (every FACTORY_DISK_SWEEP_MIN minutes, every tick while the disk is low). Its output goes to nhip/disk-sweep.log.
[ "${FACTORY_DISK_SWEEP:-1}" = 0 ] || (cd / && nohup bash "$B/disk-sweep.sh" >>"$N/disk-sweep.log" 2>&1 </dev/null &)
put "$N/last" "$NOW"
verdict
