#!/usr/bin/env bash
# Tests stuck.sh / board.py stuck (precheck, report, report memory) with a fake gh and a fixed clock, in a temp repo.
# Run when the stuck rules or stuck.sh change: bash factory/tests/stuck-test.sh
set -Eeuo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
git -C "$tmp" init -q && cp -R "$src" "$tmp/factory"
cd "$tmp"
fail() { echo "FAIL: $*" >&2; exit 1; }
export FIX_DIR="$tmp/fix" FACTORY_STATE_DIR="$tmp/state"
mkdir -p "$FIX_DIR" "$tmp/bin" "$FACTORY_STATE_DIR" && cp factory/tests/fixtures/board/gh "$tmp/bin/gh" && export PATH="$tmp/bin:$PATH"
export FAKE_GH="$tmp/bin/gh"; gh() { "$FAKE_GH" "$@"; }; export -f gh # lib.sh puts Homebrew first on PATH
echo '[]' > "$FIX_DIR/pulls.json"
cat > "$FIX_DIR/closed.json" <<'J'
[{"number":40,"state_reason":"completed","closed_at":"2026-12-04T05:00:00Z","created_at":"2026-12-02T01:00:00Z",
  "labels":[{"name":"builder:opus"},{"name":"size:M"}]}]
J
echo '[{"event":"labeled","label":{"name":"factory:ready"},"created_at":"2026-12-02T02:00:00Z"}]' > "$FIX_DIR/timeline-40.json"
cat > "$FIX_DIR/open.json" <<'J'
[{"number":50,"html_url":"https://x/issues/50","created_at":"2026-12-01T00:00:00Z","updated_at":"2026-12-05T00:00:00Z","body":"",
  "labels":[{"name":"factory:needs-human"},{"name":"builder:opus"},{"name":"size:M"}],"milestone":{"title":"G2 · Safety","due_on":"2026-12-12T08:00:00Z"}},
 {"number":51,"html_url":"https://x/issues/51","created_at":"2026-12-01T00:00:00Z","updated_at":"2026-12-05T00:00:00Z","body":"**Depends on: #50 (merge first).**",
  "labels":[{"name":"factory:ready"},{"name":"design:ok"},{"name":"size:large"}],"milestone":{"title":"G2 · Safety","due_on":"2026-12-12T08:00:00Z"}}]
J
echo '[{"event":"labeled","label":{"name":"factory:needs-human"},"created_at":"2026-12-05T02:00:00Z"}]' > "$FIX_DIR/timeline-50.json"
printf '{"time":"2026-12-05T02:00:00Z","station":"stage","ref":"issue#50","result":"needs-human","rounds":0,"note":"owner must lend the mouse"}\n' > "$FACTORY_STATE_DIR/runs.jsonl"
rc() { local r=0; FACTORY_NOW="$1" factory/bin/stuck.sh --precheck >/dev/null 2>&1 || r=$?; echo "$r"; }
# #50 is new and its milestone is due within 7 days: reported at once, even before the 8:40 daily report.
[ "$(rc 2026-12-07T08:00:00+07:00)" = 0 ] || fail "a new near-due blocker must pass the precheck at once"
[ "$(jq -r '."51" // empty' "$FACTORY_STATE_DIR/eta/promised.json" 2>/dev/null)" != "" ] || fail "the first ETA of a ready issue must be recorded as its promise"
grep -q 'issues?state=closed.*&since=[0-9T:-]*Z&' "$FIX_DIR/reads.log" || fail "the history since= must be UTC with Z: $(grep state=closed "$FIX_DIR/reads.log" | head -1)"
echo '[{"title":"G2 · Safety","due_on":"2026-12-12T08:00:00Z","created_at":"2026-11-30T03:00:00Z","open_issues":2,"closed_issues":3,"html_url":"m4"}]' > "$FIX_DIR/milestones.json"
FACTORY_NOW=2026-12-07T09:00:00+07:00 factory/bin/stuck.sh > "$tmp/report.txt"
b="$FACTORY_STATE_DIR/board.json"
[ "$(jq -r .schema "$b")" = bot-board/1 ] || fail "stuck.sh must write board.json (bot-board/1)"
[ "$(jq -r '.milestones[0] | "\(.title)|\(.due)|\(.open)|\(.closed)|\(.goal)"' "$b")" = "G2 · Safety|2026-12-12|2|3|G2" ] || fail "board milestone: $(jq -c '.milestones[0]' "$b")"
[ "$(jq -r '.tasks[] | select(.ref=="issue#50") | .stuck | join(",")' "$b")" = needs-human-old ] || fail "board task #50 must carry its stuck kind"
[ "$(jq -r '.tasks[] | select(.ref=="issue#51") | .stuck | join(",")' "$b")" = dep-stuck ] || fail "board task #51 must carry dep-stuck"
[ "$(jq -r '.milestones[0].start' "$b")" = 2026-11-30 ] || fail "board milestone must carry its start date: $(jq -c '.milestones[0]' "$b")"
[ "$(jq -r '.tasks[] | select(.ref=="issue#50") | .stuck_h' "$b")" = 48 ] || fail "board task #50 must carry how long it is stuck: $(jq -c '.tasks[] | select(.ref=="issue#50")' "$b")"
[ "$(jq -r '.done_per_day | length' "$b")" = 14 ] || fail "board must carry 14 days of finished tasks"
[ "$(jq -r '.done_per_day[] | select(.date=="2026-12-04") | .count' "$b")" = 1 ] || fail "done_per_day must count the issue closed on 4 Dec: $(jq -c .done_per_day "$b")"
! grep -q "Needs the owner" "$tmp/report.txt" || fail "lean flow: the report asks the owner nothing: $(cat "$tmp/report.txt")"
grep -q "https://x/issues/50 .*who: Monica" "$tmp/report.txt" || fail "#50 (needs-human) must be for Monica"
grep -q "https://x/issues/51 .*dep-stuck\|https://x/issues/51 .*waits for stuck #50" "$tmp/report.txt" || fail "#51 waits on stuck #50"
grep -q "owner must lend the mouse" "$tmp/report.txt" || fail "the reason comes from the run log"
grep -q "POST repos/.*/issues/51/comments" "$FIX_DIR/calls.log" 2>/dev/null || fail "the daily report must post the ETA comment of #51"
[ "$(rc 2026-12-07T09:00:00+07:00)" = 0 ] || fail "after 8:40 with stuck items the precheck must pass"
FACTORY_NOW=2026-12-07T09:05:00+07:00 factory/bin/stuck.sh --mark-reported
[ "$(rc 2026-12-07T10:00:00+07:00)" = 1 ] || fail "after marking, the same day must stay quiet"
[ "$(rc 2026-12-08T09:00:00+07:00)" = 0 ] || fail "the next day the daily report must run again"
FACTORY_NOW=2026-12-08T09:00:00+07:00 factory/bin/stuck.sh | grep -q "still stuck since 2026-12-07" || fail "a known item must show as still stuck"
echo '{' > "$FACTORY_STATE_DIR/stuck/since.json"
[ "$(rc 2026-12-09T09:00:00+07:00)" = 0 ] || fail "a corrupt state file must not stop the precheck"
r=0; GH_BADJSON=1 FACTORY_NOW=2026-12-08T09:00:00+07:00 factory/bin/stuck.sh --precheck >/dev/null 2>&1 || r=$?
[ "$r" = 2 ] || fail "an answer that is not JSON must exit 2, got $r"
r=0; GH_FAIL=1 FACTORY_NOW=2026-12-08T09:00:00+07:00 factory/bin/stuck.sh --precheck >/dev/null 2>&1 || r=$?
[ "$r" = 2 ] || fail "a gh error must exit 2, got $r"
echo "ok"
