#!/usr/bin/env bash
# Run once, by setup-github.sh (#2): makes GitHub hold the rules that must never break, so a run that goes off-script
# cannot break them either. Classic branch protection on $FACTORY_BASE:
#   - the "$FACTORY_STATUS_CONTEXT" status must be green (only gate.sh writes it), on a PR (no approvals needed: ship.sh merges);
#   - no force-push, no deletion;
#   - admins are exempt by default (owner's choice, Dec 17): the owner can still push straight to main. The bots sign in to gh
#     as the owner, so this exemption covers them too; the playbook and the scripts keep them on PRs.
#     FACTORY_PROTECT_ADMINS=1 binds admins as well: the owner then changes main through a PR too (gate.sh, then merge).
# FACTORY_PROTECT_BRANCH=0 skips this. A repository GitHub does not protect on its plan (a private repo on GitHub Free) or a
# token without admin rights gets a warning and no change; setup goes on. Running it again sets the same rules again.
# The PUT below writes the whole protection, so it would drop rules the owner already set (required approvals, code owners,
# push restrictions, other status checks, admins bound...). The rules on the branch are read first: when any of them is
# stricter than what this script sets, nothing is changed and the owner is told. FACTORY_PROTECT_OVERWRITE=1 replaces them anyway.
. "$(dirname "$0")/lib.sh"
[ "${FACTORY_PROTECT_BRANCH:-1}" = 1 ] || { echo "branch protection: skipped (FACTORY_PROTECT_BRANCH=${FACTORY_PROTECT_BRANCH})"; exit 0; }
admins=false; [ "${FACTORY_PROTECT_ADMINS:-0}" != 1 ] || admins=true
if [ "${FACTORY_PROTECT_OVERWRITE:-0}" != 1 ]; then
	# No protection yet (404), or an answer that cannot be read: there is nothing to lose, go on to the PUT (it reports its own errors).
	cur="$(gh api "repos/$FACTORY_REPO/branches/$FACTORY_BASE/protection" </dev/null 2>/dev/null || true)"
	lost="$(jq -r --arg ctx "$FACTORY_STATUS_CONTEXT" --argjson admins "$admins" '
		def on(f): (f // false) == true;
		[ (select((.required_pull_request_reviews.required_approving_review_count // 0) > 0) | "required approving reviews"),
		  (select(on(.required_pull_request_reviews.require_code_owner_reviews)) | "code owner reviews"),
		  (select(on(.required_pull_request_reviews.dismiss_stale_reviews)) | "dismissal of stale reviews"),
		  (select(on(.required_pull_request_reviews.require_last_push_approval)) | "approval of the last push"),
		  (select(.restrictions != null) | "push restrictions"),
		  (select(on(.required_status_checks.strict)) | "branch must be up to date"),
		  (select(([.required_status_checks.contexts[]?] - [$ctx] | length) > 0) | "other required status checks"),
		  (select(on(.enforce_admins.enabled) and ($admins | not)) | "rules that bind admins"),
		  (select(on(.required_linear_history.enabled)) | "linear history"),
		  (select(on(.required_conversation_resolution.enabled)) | "conversation resolution"),
		  (select(on(.lock_branch.enabled)) | "branch lock"),
		  (select(on(.block_creations.enabled)) | "blocked creations") ] | join(", ")' <<<"$cur" 2>/dev/null || true)"
	if [ -n "$lost" ]; then
		echo "warning: branch protection on $FACTORY_BASE left as it is: it already has rules this setup would remove ($lost). Add the required status check \"$FACTORY_STATUS_CONTEXT\" to it by hand, or run again with FACTORY_PROTECT_OVERWRITE=1 to replace the rules." >&2
		exit 0
	fi
fi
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
