#!/usr/bin/env bash
# Tests protect-branch.sh (#2) with a fake gh: the rules it sends for the base branch, the admin switch, the opt-out,
# and that a plan or rights refusal only warns, so setup-github.sh goes on.
# Run when protect-branch.sh changes: bash factory/tests/protect-branch-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'rm -rf "$tmp"' EXIT
git init -q "$tmp/repo" && cp -R "$src" "$tmp/repo/factory"
bin="$tmp/repo/factory/bin"
export LOG="$tmp/calls.log" SENT="$tmp/sent.json"
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails+1)); fi; }

# Fake gh: logs the call, keeps the JSON sent on stdin. GH_MODE=upgrade|noadmin|down answers like GitHub does then.
gh() {
	echo "$*" >>"$LOG"; cat >"$SENT"
	case "${GH_MODE:-ok}" in
	ok) echo '{}' ;;
	upgrade) echo 'gh: Upgrade to GitHub Pro or make this repository public to enable this feature. (HTTP 403)' >&2; return 1 ;;
	noadmin) echo 'gh: Not Found (HTTP 404)' >&2; return 1 ;;
	down) echo 'error connecting to api.github.com' >&2; return 1 ;;
	esac
}
export -f gh
run() { : >"$LOG"; : >"$SENT"; (cd "$tmp/repo" && "$bin/protect-branch.sh" >"$tmp/out" 2>&1); echo $?; }
sent() { jq -c "$1" "$SENT"; }

check "protects: exits 0" 0 "$(run)"
check "one PUT on the base branch's protection" 1 "$(grep -c '^api -X PUT repos/acme/app/branches/main/protection --input -$' "$LOG")"
check "requires the gate status" '["factory/checks"]' "$(sent .required_status_checks.contexts)"
check "...without making every branch merge main first" false "$(sent .required_status_checks.strict)"
check "requires a PR, no approvals (ship.sh merges)" 0 "$(sent .required_pull_request_reviews.required_approving_review_count)"
check "no force-push, no deletion" "false false" "$(sent .allow_force_pushes) $(sent .allow_deletions)"
check "admins exempt by default (owner's choice)" false "$(sent .enforce_admins)"
check "says what it set" 1 "$(grep -c '^branch protection: main needs a PR' "$tmp/out")"

check "FACTORY_PROTECT_ADMINS=1: exits 0" 0 "$(FACTORY_PROTECT_ADMINS=1 run)"
check "...admins bound too" true "$(sent .enforce_admins)"

check "FACTORY_PROTECT_BRANCH=0: exits 0" 0 "$(FACTORY_PROTECT_BRANCH=0 run)"
check "...no call to GitHub" 0 "$(wc -l <"$LOG" | tr -d ' ')"

check "private repo on GitHub Free: exits 0" 0 "$(GH_MODE=upgrade run)"
check "...warns with the reason" 1 "$(grep -c 'warning: branch protection not set on main: GitHub protects branches of a private repository only on a paid plan' "$tmp/out")"
check "no admin rights: exits 0" 0 "$(GH_MODE=noadmin run)"
check "...warns with the reason" 1 "$(grep -c 'needs admin rights' "$tmp/out")"
check "network error: exits 0" 0 "$(GH_MODE=down run)"
check "...warns with gh's line" 1 "$(grep -c 'warning: branch protection not set on main: error connecting' "$tmp/out")"

check "setup-github.sh calls it at the end" '"$(dirname "$0")/protect-branch.sh"' "$(tail -n1 "$bin/setup-github.sh")"

[ "$fails" -eq 0 ] && echo "PASS" || { echo "$fails failed"; exit 1; }
