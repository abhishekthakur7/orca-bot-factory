#!/usr/bin/env bash
# Tests claude-limited.sh / fable-limited.sh on made-up Claude Code session records (CLAUDE_PROJECTS, LIMIT_NOW).
set -u
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
cd "$(dirname "$0")/../.." || exit 1
T="$(mktemp -d)" && [ -n "$T" ] && [ -d "$T" ] || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'rm -rf "$T"' EXIT
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; fails=$((fails + 1)); fi; }
now=1796500000 # a fixed clock; records sit an hour before it
rec() { # rec <file> <rateLimitType> <resetsAt|null> <text>
	mkdir -p "$T/p/s"
	printf '{"timestamp":"%s","message":{"content":[{"type":"text","text":"%s"}]},"error":{"rate_limit_info":{"status":"rejected","resetsAt":%s,"rateLimitType":"%s"}}}\n' \
		"$(date -u -r $((now - 3600)) +%FT%T.000Z)" "$4" "$3" "$2" >>"$T/p/s/$1.jsonl"
	touch -t "$(date -r $((now - 3600)) +%Y%m%d%H%M.%S)" "$T/p/s/$1.jsonl"
}
rc() { local r=0; CLAUDE_PROJECTS="$T/p" LIMIT_NOW=$now factory/bin/claude-limited.sh "$@" 2>/dev/null || r=$?; echo "$r"; }
fable() { local r=0; CLAUDE_PROJECTS="$T/p" LIMIT_NOW=$now factory/bin/fable-limited.sh 2>/dev/null || r=$?; echo "$r"; }
mkdir -p "$T/p"
check "no record: usable" "1 1" "$(rc account) $(fable)"
rec a seven_day $((now + 7200)) "You've hit your weekly limit · resets 7am"
check "weekly limit: account and fable out" "0 0" "$(rc account) $(fable)"
rm -rf "$T/p/s"; rec a five_hour $((now + 600)) "You've hit your 5-hour limit · resets 1pm"
check "5-hour limit: account and fable out" "0 0" "$(rc account) $(fable)"
rm -rf "$T/p/s"; rec a seven_day $((now - 60)) "You've hit your weekly limit"
check "weekly limit past its reset: usable" "1 1" "$(rc account) $(fable)"
rm -rf "$T/p/s"; rec a seven_day_overage_included $((now + 7200)) "You've hit your Fable limit · resets Dec 12"
check "Fable's own limit: fable out, the account (opus, sonnet) usable" "1 0" "$(rc account) $(fable)"
rec b five_hour $((now - 60)) "You've hit your 5-hour limit"
check "a newer, ended account limit does not hide Fable's own limit" "1 0" "$(rc account) $(fable)"
rm -rf "$T/p/s"; rec a seven_day null "You've hit your weekly limit"
# The probe window is config.sh's FACTORY_CODEX_PROBE_MIN (60): the record is an hour old, so move the clock instead.
check "no reset time: out for the probe window" 0 "$(LIMIT_NOW=$((now - 1800)) CLAUDE_PROJECTS="$T/p" factory/bin/claude-limited.sh 2>/dev/null; echo $?)"
check "no reset time: usable after the probe window" 1 "$(rc account)"
check "bad kind refused" 2 "$(rc opus)"
[ "$fails" = 0 ] && echo PASS || { echo "FAILED: $fails"; exit 1; }
