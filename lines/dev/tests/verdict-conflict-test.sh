#!/usr/bin/env bash
# Tests verdict.sh's `conflict` verdict (#170) and has-medic.sh's wake-up for it, with a fake gh, on a copy of factory/ in a temp repo.
# Run when either changes: bash factory/tests/verdict-conflict-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export FACTORY_LEDGER_DIRECT=1 # test this copy of factory/bin, not origin/main (ledger.sh, #195)
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'rm -rf "$tmp"' EXIT
git init -q "$tmp/repo" && cp -R "$src" "$tmp/repo/factory"
bin="$tmp/repo/factory/bin"; st="$tmp/repo/.git/factory"; runs="$st/runs.jsonl"
export FAKE="$tmp/fake" HEAD_SHA="0123456789abcdef0123456789abcdef01234567"
mkdir -p "$FAKE" "$st"; : >"$FAKE/comments"; : >"$runs"
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails+1)); fi; }
# Fake gh: PR #7 closes issue #9. Labels live in $FAKE/labels-<n> (one per line), PR #7's comments in $FAKE/comments (one JSON string per line).
gh() {
	local q="" body="" a=("$@") i
	for ((i = 0; i < ${#a[@]}; i++)); do case "${a[i]}" in --jq) q="${a[i+1]}" ;; --body) body="${a[i+1]}" ;; esac; done
	case "$*" in
	"api -X POST repos/acme/app/issues/"*)
		local n="${4#repos/acme/app/issues/}"; n="${n%/labels}"
		for ((i = 4; i < ${#a[@]}; i++)); do case "${a[i]}" in labels\[\]=*) echo "${a[i]#labels[]=}" >>"$FAKE/labels-$n" ;; esac; done ;;
	"api -X DELETE repos/acme/app/issues/"*)
		local p="${4#repos/acme/app/issues/}" n l; n="${p%%/*}"; l="$(printf '%b' "${p##*/labels/}" | sed 's/%3A/:/g')"
		grep -vxF "$l" "$FAKE/labels-$n" >"$FAKE/tmp" || true; mv "$FAKE/tmp" "$FAKE/labels-$n" ;;
	"api repos/acme/app/issues/"*/labels*)
		local n="${2#repos/acme/app/issues/}"; n="${n%/labels}"
		jq -R '{name:.}' "$FAKE/labels-$n" 2>/dev/null | jq -s . | jq -r "$q" ;;
	"api graphql"*) echo '{"data":{"repository":{"pullRequest":{"closingIssuesReferences":{"nodes":[{"number":9}]}}}}}' | jq -r "$q" ;;
	"pr view 7 -R acme/app --json headRefOid"*) echo "$HEAD_SHA" ;;
	"pr view 7 -R acme/app --json comments"*) jq -s '{comments:[.[]|{body:.}]}' "$FAKE/comments" | jq -r "$q" ;;
	"pr view 7 -R acme/app --json labels"*) jq -R '{name:.}' "$FAKE/labels-7" | jq -s '{labels:.}' | jq -r "$q" ;;
	"pr comment 7 "*) jq -n --arg b "$body" '$b' >>"$FAKE/comments" ;;
	*) echo "fake gh: unknown '$*'" >&2; return 1 ;;
	esac
}
export -f gh
stage() { printf '%s\n' "factory:$1" >"$FAKE/labels-7"; printf '%s\n' "factory:$1" >"$FAKE/labels-9"; }
stages() { tr '\n' ' ' <"$FAKE/labels-$1" | sed 's/ $//'; }
ncomments() { wc -l <"$FAKE/comments" | tr -d ' '; }
last_run() { tail -n1 "$runs" | jq -r "$1"; }
medic() { local r=0; "$bin/has-medic.sh" >/dev/null 2>&1 || r=$?; echo "$r"; }
echo 1970-01-01T00:00:00Z >"$st/medic-last"

# K4: a station other than review/qa may not give `conflict`: exit non-zero, nothing written.
stage design
"$bin/verdict.sh" 7 design conflict "" "$HEAD_SHA" >/dev/null 2>&1; check "K4 design refused" 1 "$?"
"$bin/verdict.sh" 7 shipper conflict "" "$HEAD_SHA" >/dev/null 2>&1; check "K4 shipper refused" 1 "$?"
check "K4 no comment" 0 "$(ncomments)"; check "K4 no stage change" "factory:design" "$(stages 7)"

# K1: review says `conflict`: no round, PR and issue to needs-human, blocked:merge in runs.jsonl; K2's precheck wakes the Medic.
stage review
out="$("$bin/verdict.sh" 7 review conflict "" "$HEAD_SHA" 2>&1)"; check "K1 exits 0" 0 "$?"
check "K1 rounds stay 0" "PR=7 STATION=review VERDICT=blocked:merge ROUNDS=0" "$out"
check "K1 PR needs-human" "factory:needs-human" "$(stages 7)"; check "K1 issue needs-human" "factory:needs-human" "$(stages 9)"
check "K1 marker" '<!-- factory:review:conflict sha='"$HEAD_SHA"' -->' "$(jq -r 'split("\n")[0]' "$FAKE/comments" | tail -n1)"
check "K1 log" "review pr#7 blocked:merge 0" "$(last_run '"\(.station) \(.ref) \(.result) \(.rounds)"')"
check "K2 has-medic wakes on review blocked:merge" 0 "$(medic)"

# K3: conflict plus another blocking item stays `changes` and counts a round (the conflict comment does not).
stage review
out="$("$bin/verdict.sh" 7 review changes "" "$HEAD_SHA" 2>&1)"; check "K3 exits 0" 0 "$?"
check "K3 counts one round" "PR=7 STATION=review VERDICT=changes ROUNDS=1" "$out"
check "K3 PR rework" "factory:rework" "$(stages 7)"; check "K3 issue building" "factory:building" "$(stages 9)"

# K1 from QA (the PR's second conflict): still blocked:merge, rounds unchanged.
stage qa; : >"$runs"
out="$("$bin/verdict.sh" 7 qa conflict "" "$HEAD_SHA" 2>&1)"; check "K1 qa exits 0" 0 "$?"
check "K1 qa rounds stay 1" "PR=7 STATION=qa VERDICT=blocked:merge ROUNDS=1" "$out"
check "K1 qa PR needs-human" "factory:needs-human" "$(stages 7)"
check "K2 has-medic wakes on qa blocked:merge" 0 "$(medic)"

# K5: the third conflict stays needs-human but logs no blocked:merge, so the Medic does not wake; Monica is named.
stage review; : >"$runs"; before="$(ncomments)"
out="$("$bin/verdict.sh" 7 review conflict "" "$HEAD_SHA" 2>&1)"; check "K5 exits 0" 0 "$?"
check "K5 verdict" "PR=7 STATION=review VERDICT=needs-human ROUNDS=1" "$out"
check "K5 PR needs-human" "factory:needs-human" "$(stages 7)"; check "K5 issue needs-human" "factory:needs-human" "$(stages 9)"
check "K5 no blocked:merge" 0 "$(jq -s '[.[]|select(.result=="blocked:merge")]|length' "$runs")"
check "K5 has-medic stays asleep" 1 "$(medic)"
check "K5 two comments (verdict, hand-off)" $((before + 2)) "$(ncomments)"
case "$(tail -n1 "$FAKE/comments")" in *Monica*) ok=yes ;; *) ok=no ;; esac; check "K5 hands to Monica" yes "$ok"

[ "$fails" -eq 0 ] && echo "all ok" || { echo "$fails failed"; exit 1; }
