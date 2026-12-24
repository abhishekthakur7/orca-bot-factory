#!/usr/bin/env bash
# Tests eta.sh / board.py (history, eta, forecast) with a fake gh on PATH, in a temp repo with a fixed clock.
# Run when board.py or boardlib.py changes: bash factory/tests/eta-test.sh
set -Eeuo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)"; [ -n "${KEEP:-}" ] && echo "kept $tmp" || trap 'rm -rf "$tmp"' EXIT
git -C "$tmp" init -q && cp -R "$src" "$tmp/factory"
cd "$tmp"
fail() { echo "FAIL: $*" >&2; exit 1; }
export FIX_DIR="$tmp/fix" FACTORY_STATE_DIR="$tmp/state" FACTORY_NOW="2026-12-07T09:00:00+07:00"
mkdir -p "$FIX_DIR" "$tmp/bin" && cp factory/tests/fixtures/board/gh "$tmp/bin/gh" && export PATH="$tmp/bin:$PATH"
export FAKE_GH="$tmp/bin/gh"; gh() { "$FAKE_GH" "$@"; }; export -f gh # lib.sh puts Homebrew first on PATH, so its gh calls need the function
lab() { local o="" l; for l in "$@"; do o="$o{\"name\":\"$l\"},"; done; echo "[${o%,}]"; }
safety='{"title":"G2 · Safety","due_on":"2026-12-15T08:00:00Z"}'
{ echo "["; for n in 1 2 3 4 5 6; do
	[ $n = 1 ] || echo ","
	echo "{\"number\":$n,\"state_reason\":\"completed\",\"created_at\":\"2026-12-03T00:00:00Z\",\"closed_at\":\"2026-12-04T07:00:00Z\",\"labels\":$(lab builder:opus size:M),\"milestone\":null}"
	echo "[{\"event\":\"labeled\",\"label\":{\"name\":\"factory:ready\"},\"created_at\":\"2026-12-04T02:00:00Z\"}]" > "$FIX_DIR/timeline-$n.json"
done; echo "]"; } > "$FIX_DIR/closed.json"
cat > "$FIX_DIR/open.json" <<J
[{"number":30,"html_url":"u30","created_at":"2026-12-05T00:00:00Z","labels":$(lab factory:ready builder:opus size:M),"milestone":$safety},
 {"number":31,"html_url":"u31","created_at":"2026-12-05T00:00:00Z","labels":$(lab factory:review builder:opus size:M),"milestone":$safety},
 {"number":32,"html_url":"u32","created_at":"2026-12-05T00:00:00Z","labels":$(lab factory:ready builder:opus size:M),"milestone":$safety},
 {"number":33,"html_url":"u33","created_at":"2026-12-05T00:00:00Z","labels":$(lab factory:design builder:opus size:M),"milestone":$safety}]
J
echo '[{"event":"labeled","label":{"name":"factory:ready"},"created_at":"2026-12-06T02:00:00Z"}]' > "$FIX_DIR/timeline-31.json"
echo '[{"id":901,"body":"<!-- factory:eta -->\nPromised: 2026-12-07 · Current ETA: 2026-12-07 · Milestone G2 · Safety (due 2026-12-15) · computed 2026-12-06 from 6 runs"}]' > "$FIX_DIR/comments-31.json"

out="$(factory/bin/eta.sh 30 --dry-run)"
grep -q "from 6 runs" <<<"$out" || fail "#30 must use the 6 measured runs: $out"
p="$(grep -o 'Promised: [0-9-]*' <<<"$out" | cut -d' ' -f2)"; c="$(grep -o 'Current ETA: [0-9-]*' <<<"$out" | cut -d' ' -f3)"
[ "$p" = "$c" ] && [ "$c" = 2026-12-07 ] || fail "#30: promised '$p' and current '$c' must both be 2026-12-07 (5 h from 9:00)"
factory/bin/eta.sh 31 --dry-run | grep -q "Promised: 2026-12-07" || fail "#31 must keep its promised date"
factory/bin/eta.sh 32 --dry-run | grep -q "Promised:" || fail "#32 with an empty timeline must still get an ETA"
[ -z "$(factory/bin/eta.sh 33 --dry-run)" ] || fail "#33 in design has no ETA"
factory/bin/eta.sh 30 >/dev/null
[ "$(grep -c 'POST repos/.*/issues/30/comments' "$FIX_DIR/calls.log")" = 1 ] || fail "first write must POST one comment"
echo '[{"id":902,"body":"<!-- factory:eta -->\nPromised: 2026-12-07 · x"}]' > "$FIX_DIR/comments-30.json"
factory/bin/eta.sh 30 >/dev/null
[ "$(grep -c 'POST' "$FIX_DIR/calls.log")" = 1 ] && grep -q 'PATCH repos/.*/issues/comments/902' "$FIX_DIR/calls.log" || fail "second write must PATCH, not POST again"
python3 factory/bin/board.py forecast | grep -q $'^G2 · Safety\t2026-12-15\t2026-12-0[0-9]\tok$' || fail "forecast: $(python3 factory/bin/board.py forecast)"
r=0; GH_FAIL=1 factory/bin/eta.sh 30 --dry-run >/dev/null 2>&1 || r=$?
[ "$r" = 2 ] || fail "a gh error must exit 2, got $r"
echo "ok"
