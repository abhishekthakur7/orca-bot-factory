#!/usr/bin/env bash
# Tests budget.sh (#3): the weekly token budget read from Bot Metrics' summary.json. No network.
#   bash factory/tests/budget-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
bin="$(cd "$(dirname "$0")/../bin" && pwd -P)"
T="$(mktemp -d)" && [ -n "$T" ] && [ -d "$T" ] || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'rm -rf "$T"' EXIT
export FACTORY_BUDGET_FILE="$T/summary.json" BUDGET_NOW=1797380400 FACTORY_BUDGET_MAX_AGE_H=24
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails + 1)); fi; }
summary() { # generatedAt(ms) totals.tokens [byStation json] [v]
	jq -cn --argjson g "$1" --argjson t "$2" --argjson by "${3:-null}" --argjson v "${4:-1}" \
		'{v:$v, generatedAt:$g, days:7, filter:{}, totals:{tokens:$t, calls:1, sessions:1, rereadShare:0.9, startupAvg:1}, optimize:[]}
		+ (if $by == null then {} else {byStation:$by} end)' >"$FACTORY_BUDGET_FILE"
}
run() { out="$(FACTORY_BUDGET="$1" "$bin/budget.sh" "$2")"; echo "$? $out"; }
fresh=$(((BUDGET_NOW - 3600) * 1000))

check "no budget: off" "1 off" "$(run "" builder-opus)"
check "no rule for this section, no file needed" "1 no rule for checker" "$(rm -f "$FACTORY_BUDGET_FILE"; run "builder-*=1M" checker)"
check "file missing: cannot be read" 2 "$(run "all=1M" checker | cut -d' ' -f1)"
summary "$fresh" 900000
check "all: under" "1 within budget" "$(run "all=1M" checker)"
check "all: over" "0 all 900000/800000 tokens" "$(run "all=800k" checker)"
check "all: k M B suffixes" "0 all 900000/900000 tokens" "$(run "all=0.9M" checker)"
check "all: 1.5B" "1 within budget" "$(run "all=1.5B" checker)"
check "station rule without byStation: cannot be read" "2 unreadable: $FACTORY_BUDGET_FILE has no byStation (update Bot Metrics to 0.8.0 or newer)" "$(run "builder-*=1M" builder-opus)"
check "all over still wins without byStation" "0 all 900000/1000 tokens" "$(run "all=1000 builder-*=1M" builder-opus)"
summary "$fresh" 900000 '{"builder-opus":700000,"checker":5}'
check "station over (glob)" "0 builder-* 700000/600000 tokens" "$(run "builder-*=600k" builder-opus)"
check "station under" "1 within budget" "$(run "builder-*=800k" builder-opus)"
check "first matching glob counts" "1 within budget" "$(run "builder-opus=800k builder-*=1" builder-opus)"
check "station absent from byStation: spent 0" "1 within budget" "$(run "builder-*=1" builder-sonnet)"
check "other station's rule does not apply" "1 within budget" "$(run "builder-*=1 checker=10" checker)"
summary $(((BUDGET_NOW - 25 * 3600) * 1000)) 900000
check "old file: cannot be read" "2 unreadable: $FACTORY_BUDGET_FILE is 25 hours old (over 24; open the Bot Metrics panel)" "$(run "all=1" checker)"
summary "$fresh" 900000 null 2
check "unknown version: cannot be read" 2 "$(run "all=1" checker | cut -d' ' -f1)"
echo '{not json' >"$FACTORY_BUDGET_FILE"
check "broken file: cannot be read" 2 "$(run "all=1" checker | cut -d' ' -f1)"
check "broken rule: cannot be read" 2 "$(run "all=lots" checker | cut -d' ' -f1)"

[ "$fails" -eq 0 ] && echo "PASS" || { echo "$fails failed"; exit 1; }
