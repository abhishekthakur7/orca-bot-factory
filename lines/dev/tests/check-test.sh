#!/usr/bin/env bash
# Tests the one check step per PR (lean flow, Task 3) with a fake gh: open-pr.sh sends a chore straight to approved and
# everything else to check; verdict.sh's check verdict moves the PR to approved or rework, and past FACTORY_MAX_ROUNDS
# send-backs to parked (never needs-human).
# Run when open-pr.sh or verdict.sh change: bash factory/tests/check-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export FACTORY_LEDGER_DIRECT=1
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'rm -rf "$tmp"' EXIT
git init -q "$tmp/repo" && cp -R "$src" "$tmp/repo/factory"
git -C "$tmp/repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m base
git -C "$tmp/repo" checkout -q -b factory/9-thing
bin="$tmp/repo/factory/bin"
export LOG="$tmp/calls.log" HEAD_FILE="$tmp/head" PR_LABELS="$tmp/prlabels" ISSUE_LABELS="$tmp/issuelabels" COMMENTS_FILE="$tmp/comments"
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails+1)); fi; }
A="$(printf 'a%.0s' {1..40})"

# Fake gh: one PR (#7) closing one issue (#9). Labels are one per line; comments are JSONL {body}.
gh() {
	echo "$*" >>"$LOG"
	local q="." body="" a prev=""
	for a in "$@"; do case "$prev" in --jq) q="$a" ;; --body) body="$a" ;; esac; prev="$a"; done
	labels_json() { jq -R '{name:.}' "$1" | jq -s .; }
	case "$1 ${2:-}" in
	"pr list") echo 7 ;;
	"pr view") jq -n --arg h "$(cat "$HEAD_FILE")" --slurpfile c "$COMMENTS_FILE" --argjson l "$(labels_json "$PR_LABELS")" \
		'{headRefOid:$h, comments:$c, labels:$l}' | jq -r "$q" ;;
	"pr comment") jq -Rsc '{body:.}' <<<"$body" >>"$COMMENTS_FILE" ;;
	"issue view") jq -n --argjson l "$(labels_json "$ISSUE_LABELS")" '{labels:$l, title:"Thing"}' | jq -r "$q" ;;
	"api graphql") echo 9 ;;
	"api repos/"*) case "$*" in
		*statuses*) echo success ;;
		*/issues/7/labels*) labels_json "$PR_LABELS" | jq -r "$q" ;;
		*/issues/9/labels*) labels_json "$ISSUE_LABELS" | jq -r "$q" ;;
		esac ;;
	"api -X") ;;
	*) ;;
	esac
}
export -f gh
reset() { : >"$LOG"; : >"$COMMENTS_FILE"; echo "$A" >"$HEAD_FILE"; printf '%s\n' "$1" >"$PR_LABELS"; printf '%s\n' "$2" >"$ISSUE_LABELS"; }
moved_to() { grep -c "issues/7/labels -f labels\[\]=factory:$1\$" "$LOG"; }
mark() { jq -Rsc '{body:.}' <<<"$(printf '<!-- factory:%s:%s sha=%s -->\n### %s · %s\n\nreport\n' "$1" "$2" "$A" "$1" "$2")" >>"$COMMENTS_FILE"; }
openpr() { (cd "$tmp/repo" && "$bin/open-pr.sh" 9 >/dev/null 2>&1); }

# chore_goes_approved: a chore is checked by the gate only, so its PR goes straight to approved.
reset factory:building $'size:chore\nfactory:building'; openpr
check chore_goes_approved "1 0" "$(moved_to approved) $(moved_to check)"
# small_goes_check / large_goes_check: anything else goes to the one check step (not review, not QA).
reset factory:building $'size:small\nfactory:building'; openpr
check small_goes_check "1 0" "$(moved_to check) $(moved_to review)"
reset factory:building $'size:large\nfactory:building'; openpr
check large_goes_check 1 "$(moved_to check)"

# hotfix_label_copied: a hotfix design (label on the issue) marks its PR too, so has-release.sh releases it on merge.
reset factory:building $'size:small\nhotfix'; openpr
check hotfix_label_copied 1 "$(grep -c 'issues/7/labels -f labels\[\]=hotfix$' "$LOG")"

# pass_to_approved: a check pass on the HEAD it checked moves the PR to approved, with the sha mark ship.sh reads.
reset factory:check size:small
"$bin/verdict.sh" 7 check pass "" "$A" >/dev/null 2>&1; check pass_to_approved "0 1" "$? $(moved_to approved)"
check pass_writes_mark 1 "$(jq -r .body "$COMMENTS_FILE" | grep -c "^<!-- factory:check:pass sha=$A -->")"

# changes_to_rework: the first send-back goes to the builder.
reset factory:check size:small
"$bin/verdict.sh" 7 check changes "" "$A" >/dev/null 2>&1; check changes_to_rework "0 1" "$? $(moved_to rework)"

# second_changes_parks: at most FACTORY_MAX_ROUNDS (2) check rounds: the second send-back parks the PR, never needs-human.
reset factory:check size:large; mark check changes
out="$("$bin/verdict.sh" 7 check changes "" "$A" 2>&1)"
check second_changes_parks "1 0 0" "$(moved_to parked) $(moved_to needs-human) $(moved_to rework)"
check parks_says_so 1 "$(grep -c 'VERDICT=parked' <<<"$out")"

# old_marks_not_counted: send-backs from the old review/QA steps do not count toward the check rounds.
reset factory:check size:small; mark review changes; mark qa changes
"$bin/verdict.sh" 7 check changes "" "$A" >/dev/null 2>&1; check old_marks_not_counted "1 0" "$(moved_to rework) $(moved_to parked)"

# check_needs_sha: a check verdict names the HEAD it checked, like review/QA did.
reset factory:check size:small
"$bin/verdict.sh" 7 check pass >/dev/null 2>&1; check check_needs_sha "1 0" "$? $(moved_to approved)"
# check_only_pass_changes: the checker never hands a PR to the owner.
reset factory:check size:small
"$bin/verdict.sh" 7 check needs-human "" "$A" >/dev/null 2>&1; check check_only_pass_changes "1 0" "$? $(moved_to needs-human)"
# stale_check: a PR no longer at check gets no verdict.
reset factory:approved size:small
"$bin/verdict.sh" 7 check pass "" "$A" >/dev/null 2>&1; check stale_check "1 0" "$? $(wc -l <"$COMMENTS_FILE" | tr -d ' ')"

[ "$fails" -eq 0 ] && echo "check-test: all ok" || { echo "check-test: $fails failed"; exit 1; }
