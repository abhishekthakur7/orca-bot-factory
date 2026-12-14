#!/usr/bin/env bash
# Tests squeeze.sh with a fake Haiku (FACTORY_SQUEEZE_CMD). No network. bash factory/tests/squeeze-test.sh
set -uo pipefail
src="$(cd "$(dirname "$0")/.." && pwd -P)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
git init -q "$T/repo" && cp -R "$src" "$T/repo/factory"
export FACTORY_LEDGER_DIRECT=1
S="$T/repo/factory/bin/squeeze.sh"; fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails + 1)); fi; }
check "short output passes unchanged" "hello" "$(echo hello | "$S" "x")"
out="$(FACTORY_SQUEEZE_CMD="echo SHORT" "$S" "errors" -- sh -c 'seq 1 3000; exit 7')"; rc=$?
check "wrapper form keeps the command's exit code" 7 "$rc"
check "long output: Haiku's text first" SHORT "$(head -1 <<<"$out")"
f="$(sed -n 's/.*full output: \(.*\)]$/\1/p' <<<"$out")"
check "long output: the full text is saved" 3000 "$(wc -l <"$f" | tr -d ' ')"
out="$(seq 1 3000 | FACTORY_SQUEEZE_CMD="false" "$S" "errors")"
check "Haiku unavailable: head and tail" "1 3000" "$(head -1 <<<"$out") $(tail -1 <<<"$out")"
[ "$fails" -eq 0 ] && echo PASS || { echo "$fails failed"; exit 1; }
