#!/usr/bin/env bash
# Tests has-improve.sh in a temp repo (never touches the real $STATE). Run when the Improver precheck changes:
# bash factory/tests/has-improve-test.sh
set -Eeuo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
git -C "$tmp" init -q && cp -R "$src" "$tmp/factory" || { echo "setup failed: the throwaway repo" >&2; exit 2; }
cd "$tmp"
st="$(git rev-parse --path-format=absolute --git-common-dir)/factory"
fail() { echo "FAIL: $*" >&2; exit 1; }
# Fake gh: no open factory:feedback issue or PR, so only runs.jsonl decides and the test stays offline.
gh() { echo 0; }; export -f gh
rc() { local r=0; factory/bin/has-improve.sh >/dev/null 2>&1 || r=$?; echo "$r"; }
mkdir -p "$st"
# #246 K3: a line that is not valid JSON is skipped: 0 or 1 as without it, never jq's 5.
printf '{"time":"%s","station":"shipper","result":"blocked:merge","ref":"#1"}\n{"time":"2026-12-0\n' "$(date -u +%FT%TZ)" > "$st/runs.jsonl"
[ "$(rc)" = 0 ] || fail "#246 K3: an incident followed by a bad line must exit 0"
printf '{"time":"2026-12-0\n' > "$st/runs.jsonl"
[ "$(rc)" = 1 ] || fail "#246 K3: only a bad line must exit 1"
echo "ok"
