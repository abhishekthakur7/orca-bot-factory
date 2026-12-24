#!/usr/bin/env bash
# Tests has-triage.sh (factory issues without a milestone) with a fake gh, in a temp repo.
# Run when the Triage precheck changes: bash factory/tests/has-triage-test.sh
set -Eeuo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
git -C "$tmp" init -q && cp -R "$src" "$tmp/factory"
cd "$tmp"
fail() { echo "FAIL: $*" >&2; exit 1; }
export FIX="$tmp/issues.json" MS="$tmp/milestones.json"
echo '[{"title":"G2 · Safety","due_on":"2026-12-15T00:00:00Z"}]' >"$MS"
# Fake gh: `api repos/.../milestones?...` prints $MS, `api repos/.../issues?...` prints $FIX, through the --jq filter; GH_FAIL=1 makes it fail.
gh() { [ -z "${GH_FAIL:-}" ] || { echo "HTTP 502" >&2; return 1; }; local q="" prev="" a f="$FIX"; for a in "$@"; do [ "$prev" = --jq ] && q="$a"; case "$a" in *milestones*) f="$MS";; esac; prev="$a"; done; jq -r "$q" <"$f"; }; export -f gh
run() { local r=0; out="$(factory/bin/has-triage.sh 2>/dev/null)" || r=$?; echo "$r"; }
cat > "$FIX" <<'J'
[{"number":21,"labels":[{"name":"factory:ready"}],"milestone":null},
 {"number":22,"labels":[{"name":"factory:ready"}],"milestone":{"title":"G2 · Safety"}},
 {"number":23,"labels":[{"name":"ui"}],"milestone":null},
 {"number":24,"labels":[{"name":"factory:review"}],"milestone":null,"pull_request":{"url":"x"}}]
J
[ "$(run)" = 0 ] || fail "an untriaged factory issue must exit 0"
[ "$(factory/bin/has-triage.sh)" = 21 ] || fail "must print only #21 (not milestoned, not unlabelled, not a PR)"
cat > "$FIX" <<'J'
[{"number":22,"labels":[{"name":"factory:ready"}],"milestone":{"title":"G2 · Safety"}},
 {"number":25,"labels":[{"name":"factory:digest"}],"milestone":null},
 {"number":26,"labels":[{"name":"factory:compass"}],"milestone":null}]
J
[ "$(run)" = 1 ] || fail "nothing to triage must exit 1"
cat > "$FIX" <<'J'
[{"number":21,"labels":[{"name":"factory:ready"}],"milestone":null}]
J
echo '[{"title":"Later","due_on":null}]' >"$MS"
[ "$(run)" = 1 ] || fail "with no dated milestone yet, triage must not run (it would park every issue in Later)"
echo '[]' >"$MS"
[ "$(run)" = 1 ] || fail "with no milestones at all, triage must not run"
[ "$(GH_FAIL=1 run)" = 2 ] || fail "a gh error must exit 2"
echo "ok"
