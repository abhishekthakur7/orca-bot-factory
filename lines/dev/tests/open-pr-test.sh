#!/usr/bin/env bash
# Tests that open-pr.sh owns the PR description on every round (orca-bot-factory #1): the body always starts with
# "Closes #<issue>", then the Builder's summary, then one gate line, also after a builder rewrote the body by hand.
# Run when open-pr.sh changes: bash factory/tests/open-pr-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export FACTORY_LEDGER_DIRECT=1
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'rm -rf "$tmp"' EXIT
git init -q "$tmp/repo" && cp -R "$src" "$tmp/repo/factory"
git -C "$tmp/repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m base
git -C "$tmp/repo" checkout -q -b factory/9-thing
bin="$tmp/repo/factory/bin"; summary="$tmp/repo/.git/factory/summary-9.md"
export LOG="$tmp/calls.log" PR_FILE="$tmp/pr" BODY_FILE="$tmp/body" SENT_FILE="$tmp/sent"
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails+1)); fi; }

# Fake gh: PR_FILE holds the open PR's number (empty: none yet), BODY_FILE its current body; SENT_FILE gets the body
# open-pr.sh sends, through `pr create --body` or the REST PATCH's `-f body=`.
gh() {
	echo "$*" >>"$LOG"
	local q="." a prev=""
	for a in "$@"; do
		case "$prev" in --jq) q="$a" ;; --body) printf '%s' "$a" >"$SENT_FILE" ;; -f) case "$a" in body=*) printf '%s' "${a#body=}" >"$SENT_FILE" ;; esac ;; esac
		prev="$a"
	done
	case "$1 ${2:-}" in
	"pr list") cat "$PR_FILE" ;;
	"pr view") jq -n --rawfile b "$BODY_FILE" '{body:$b}' | jq -r "$q" ;;
	"pr create") echo "https://github.com/acme/app/pull/7" ;;
	"issue view") jq -n '{labels:[], title:"Thing"}' | jq -r "$q" ;;
	"api repos/"*) case "$*" in *statuses*) echo success ;; esac ;;
	*) ;;
	esac
}
export -f gh
openpr() { : >"$LOG"; : >"$SENT_FILE"; (cd "$tmp/repo" && "$bin/open-pr.sh" 9 >/dev/null 2>&1); }
sent_closes() { grep -cE '^Closes #9$' "$SENT_FILE"; }
gate_lines() { grep -c '^Builder·' "$SENT_FILE"; }

# Round 1: a new PR; the body opens with Closes #9 and holds the summary.
: >"$PR_FILE"; mkdir -p "$(dirname "$summary")"; printf 'Adds the thing.\n' >"$summary"
openpr; check "round 1: exits 0" 0 "$?"
check "round 1: pr create" 1 "$(grep -c '^pr create' "$LOG")"
check "round 1: first line is Closes #9" "Closes #9" "$(head -n1 "$SENT_FILE")"
check "round 1: summary in the body" 1 "$(grep -c 'Adds the thing' "$SENT_FILE")"

# Rework: the builder rewrote the body by hand and dropped the Closes line; the summary file holds the new summary.
echo 7 >"$PR_FILE"; printf 'Reworked by hand, no closing line.\n' >"$BODY_FILE"; printf 'Adds the thing, fixed after check.\n' >"$summary"
openpr; check "rework: exits 0" 0 "$?"
check "rework: no new PR" 0 "$(grep -c '^pr create' "$LOG")"
check "rework: body written back through REST" 1 "$(grep -c '^api -X PATCH repos/.*/pulls/7 ' "$LOG")"
check "rework: Closes #9 is back, once" 1 "$(sent_closes)"
check "rework: the new summary, the hand-written body gone" "1 0" "$(grep -c 'fixed after check' "$SENT_FILE") $(grep -c 'Reworked by hand' "$SENT_FILE")"
check "rework: one gate line" 1 "$(gate_lines)"

# Rework with no summary file: the current body's own text is kept, without its old Closes lines and gate line.
rm -f "$summary"; printf 'Closes #9\n\nOld summary text.\nfixes #9\n\n---\nBuilder·opus · gate `factory/checks` green on 0123456789ab\n' >"$BODY_FILE"
openpr; check "no summary file: exits 0" 0 "$?"
check "no summary file: old text kept once" 1 "$(grep -c 'Old summary text' "$SENT_FILE")"
check "no summary file: one Closes line, no old fixes line" "1 0" "$(sent_closes) $(grep -ci '^fixes #9' "$SENT_FILE")"
check "no summary file: one gate line, for this HEAD" "1 1" "$(gate_lines) $(grep -c "green on $(git -C "$tmp/repo" rev-parse --short=12 HEAD)" "$SENT_FILE")"

[ "$fails" -eq 0 ] && echo "PASS" || { echo "$fails failed"; exit 1; }
