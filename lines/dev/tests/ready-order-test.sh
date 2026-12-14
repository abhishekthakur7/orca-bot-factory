#!/usr/bin/env bash
# Tests the claim order of ready_issues for the opus lane (size:large; goal order, then milestone due date, then number; epics and parked ideas never) with a fake gh.
# Run when ready_issues changes: bash factory/tests/ready-order-test.sh
set -Eeuo pipefail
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
# Fake gh: answers `issue list ... --json ... --jq <q>` from $FIX.
gh() { local q="" prev="" a; for a in "$@"; do [ "$prev" = --jq ] && q="$a"; prev="$a"; done; jq -r "$q" <"$FIX"; }; export -f gh
got="$(bash -c '. factory/bin/lib.sh; ready_issues opus' | paste -sd' ' -)"
[ "$got" = "13 11 10 12 15 16" ] || { echo "FAIL: order: expected '13 11 10 12 15 16', got '$got'" >&2; exit 1; }
echo "ok"
