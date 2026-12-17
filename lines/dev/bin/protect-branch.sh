#!/usr/bin/env bash
# Run once, by setup-github.sh (#2): makes GitHub hold the rules that must never break, so a run that goes off-script
# cannot break them either. Classic branch protection on $FACTORY_BASE:
#   - the "$FACTORY_STATUS_CONTEXT" status must be green (only gate.sh writes it), on a PR (no approvals needed: ship.sh merges);
#   - no force-push, no deletion;
#   - FACTORY_PROTECT_ADMINS=1 (default): the same for admins. The bots sign in to gh as the owner, so without it the rules bind
#     no one. The owner then changes main through a PR too (factory/bin/gate.sh on the branch, then merge); 0 lets the owner's
#     account, and so the bots, push straight to main.
# FACTORY_PROTECT_BRANCH=0 skips this. A repository GitHub does not protect on its plan (a private repo on GitHub Free) or a
# token without admin rights gets a warning and no change; setup goes on. Running it again sets the same rules again.
. "$(dirname "$0")/lib.sh"
[ "${FACTORY_PROTECT_BRANCH:-1}" = 1 ] || { echo "branch protection: skipped (FACTORY_PROTECT_BRANCH=${FACTORY_PROTECT_BRANCH})"; exit 0; }
admins=false; [ "${FACTORY_PROTECT_ADMINS:-1}" != 1 ] || admins=true
rules="$(jq -n --arg ctx "$FACTORY_STATUS_CONTEXT" --argjson admins "$admins" '{
	required_status_checks: {strict: false, contexts: [$ctx]},
	enforce_admins: $admins,
	required_pull_request_reviews: {required_approving_review_count: 0},
	restrictions: null,
	allow_force_pushes: false,
	allow_deletions: false}')"
if out="$(gh api -X PUT "repos/$FACTORY_REPO/branches/$FACTORY_BASE/protection" --input - <<<"$rules" 2>&1 >/dev/null)"; then
	echo "branch protection: $FACTORY_BASE needs a PR with a green $FACTORY_STATUS_CONTEXT, no force-push, no deletion (admins included: $admins)"
	exit 0
fi
case "$out" in
*"Upgrade to GitHub Pro"*|*"make this repository public"*)
	why="GitHub protects branches of a private repository only on a paid plan (or make the repository public)" ;;
*"Not Found"*|*"Must have admin rights"*|*"Resource not accessible"*|*" 403"*)
	why="this gh account cannot change the repository's settings (needs admin rights)" ;;
*) why="$(access_line "$out" 1)" ;;
esac
echo "warning: branch protection not set on $FACTORY_BASE: $why. The rules stay in the scripts only (ship.sh checks the gate)." >&2
exit 0
