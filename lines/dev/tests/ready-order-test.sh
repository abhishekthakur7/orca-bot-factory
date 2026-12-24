#!/usr/bin/env bash
# Tests ready_issues: the claim order (goal order, then milestone due date, then number; epics and parked ideas never) and one milestone at a time, with a fake gh.
# Run when ready_issues changes: bash factory/tests/ready-order-test.sh
set -Eeuo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
git -C "$tmp" init -q && cp -R "$src" "$tmp/factory"
cd "$tmp"
export FIX="$tmp/issues.json"
export FACTORY_GOAL_ORDER="G2 G1 G3 G4" # a goal order that differs from due-date order
cat > "$FIX" <<'J'
[
 {"number":10,"labels":[{"name":"factory:ready"},{"name":"design:ok"},{"name":"size:large"}],"milestone":{"title":"G1 · Store page","dueOn":"2026-12-20T00:00:00Z"}},
 {"number":11,"labels":[{"name":"factory:ready"},{"name":"design:ok"},{"name":"size:large"}],"milestone":{"title":"G2 · Safety","dueOn":"2027-01-10T00:00:00Z"}},
 {"number":12,"labels":[{"name":"factory:ready"},{"name":"design:ok"},{"name":"size:large"}],"milestone":null},
 {"number":13,"labels":[{"name":"factory:ready"},{"name":"design:ok"},{"name":"size:large"}],"milestone":{"title":"G2 · Buyers","dueOn":"2026-12-15T00:00:00Z"}},
 {"number":14,"labels":[{"name":"factory:ready"},{"name":"design:ok"},{"name":"size:large"},{"name":"factory:epic"}],"milestone":{"title":"G2 · Safety","dueOn":"2027-01-10T00:00:00Z"}},
 {"number":15,"labels":[{"name":"factory:ready"},{"name":"design:ok"},{"name":"size:large"}],"milestone":{"title":"Later","dueOn":null}},
 {"number":16,"labels":[{"name":"factory:ready"},{"name":"design:ok"},{"name":"size:large"}],"milestone":{"title":"Misc","dueOn":null}},
 {"number":17,"labels":[{"name":"factory:ready"},{"name":"design:ok"},{"name":"size:large"},{"name":"factory:idea"}],"milestone":{"title":"Later","dueOn":null}}
]
J
# Fake gh: the issue list from $FIX; `issue view` bodies from $DEPS ("<n> <text>" lines, a body "ERR" fails); every issue named there is open.
export DEPS="$tmp/deps"; : >"$DEPS"
gh() {
	case "$1 $2 $*" in
	"issue list "*) cat "$FIX" ;;
	"issue view "*"--json body"*) local b; b="$(sed -n "s/^$3 //p" "$DEPS")"; [ "$b" != ERR ] || return 1; echo "$b" ;;
	"issue view "*"--json state"*) echo OPEN ;;
	esac
}; export -f gh
fails=0
order() { # name expected lane [one-milestone]
	local got; got="$(FACTORY_ONE_MILESTONE="${4:-1}" bash -c '. factory/bin/lib.sh; ready_issues "$1"' _ "$3" 2>/dev/null | paste -sd' ' -)"
	if [ "$got" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$got'"; fails=$((fails+1)); fi
}
order "off: goal order over every milestone" "13 11 10 12 15 16" opus 0
got="$(bash -c '. factory/bin/lib.sh; ready_issues opus' | paste -sd' ' -)"
[ "$got" = "13 11 10 12 15 16" ] || { echo "FAIL default is off: got '$got'"; fails=$((fails+1)); }
order "on: only the first milestone" "13" opus
echo "13 Depends on: #99" >"$DEPS"
order "its only issue is blocked: the next milestone" "11" opus
echo "13 ERR" >"$DEPS"
order "unreadable dependency: stay on the milestone" "13" opus
: >"$DEPS"

i() { # number title due label...
	local n="$1" t="$2" d="$3"; shift 3
	jq -cn --argjson n "$n" --arg t "$t" --arg d "$d" '{number:$n,milestone:(if $t == "" then null else {title:$t,dueOn:(if $d == "" then null else $d end)} end),labels:($ARGS.positional|map({name:.}))}' --args "$@"
}
R="factory:ready design:ok"
# shellcheck disable=SC2086
{ i 30 "G2 · One" 2026-12-20 factory:check size:large; i 31 "G2 · Two" 2026-12-30 $R size:large; i 32 "G2 · Two" 2026-12-30 $R size:small
  i 33 "G2 · One" 2026-12-20 $R size:small; } | jq -s . >"$FIX"
order "in check: the other lane waits, no later milestone" "" opus
order "in check: ready work of the same milestone goes on" "33" sonnet
echo "33 Depends on: #30" >"$DEPS"
order "blocked by work of the same milestone that moves: wait" "" opus
# shellcheck disable=SC2086
{ i 30 "G2 · One" 2026-12-20 factory:parked design:ok size:large; i 34 "G2 · One" 2026-12-20 factory:needs-human design:ok size:large
  i 35 "G2 · One" 2026-12-20 factory:design; i 33 "G2 · One" 2026-12-20 $R size:small; i 31 "G2 · Two" 2026-12-30 $R size:large; } | jq -s . >"$FIX"
echo "33 Depends on: #34" >"$DEPS"
order "only parked, needs-human, undesigned, blocked left: the next milestone" "31" opus
# shellcheck disable=SC2086
{ i 30 "G2 · One" 2026-12-20 $R size:large; i 31 "G2 · Two" 2026-12-20 $R size:large; i 36 "G1 · Late" 2027-02-01 $R size:large hotfix; } | jq -s . >"$FIX"
: >"$DEPS"
order "a hotfix comes first; same due date stays one milestone" "36 30" opus
order "off: a hotfix keeps its place" "30 31 36" opus 0
# The board's ETAs count the work of every milestone (board.py queue).
got="$(cd factory/bin && python3 -c 'import board; print(*board.queue("opus"))')"
if [ "$got" = "30 31 36" ]; then echo "ok   board queue: every milestone"; else echo "FAIL board queue: expected '30 31 36', got '$got'"; fails=$((fails+1)); fi
[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
echo "ok"
