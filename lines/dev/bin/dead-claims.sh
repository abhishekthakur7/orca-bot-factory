#!/usr/bin/env bash
# Dead build claims (#223): a builder run that claims work and dies leaves it at factory:building, and nothing returns it.
#   dead-claims.sh           lists them, one per line "issue|pr <n> <lane>: <why>"; exit 0 if any, 1 if none (has-medic.sh's precheck).
#   dead-claims.sh --return  the Medic run: also returns each one with stage.sh (a comment and one stage line in runs.jsonl):
#                            an issue to factory:ready, a PR to factory:rework, so the lane's next slot takes it again.
# Dead: claimed (labeled factory:building) more than 3 hours ago, its lane has no live build lease ($STATE/nhip/build-<lane>.lease), and
#   issue: no branch factory/<n>-* and no open PR for it;  PR: no commit on its branch since the claim.
# A claim time or commit date that cannot be read never counts as dead.
. "$(dirname "$0")/lib.sh"
ret=""; [ "${1:-}" != --return ] || ret=1
max=$((3 * 3600))
epoch() { date -u -j -f '%Y-%m-%dT%H:%M:%SZ' "$1" +%s; }
now_s="$(date -u +%s)"
# Open PRs, read once: "<number> <head branch> <head sha> <issues its body closes...>".
prs="$(gh api "repos/$FACTORY_REPO/pulls?state=open&per_page=100" --jq '.[]|"\(.number) \(.head.ref) \(.head.sha) \([(.body // "")|scan("(?i)\\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?) #([0-9]+)")[0]]|join(" "))"')"
found=1
while read -r kind n lane <&3; do
	[ -n "$n" ] || continue
	[ ! -f "$STATE_DIR/nhip/build-$lane.lease" ] || continue
	at="$(gh api --paginate "repos/$FACTORY_REPO/issues/$n/events?per_page=100" --jq '.[]|select(.event=="labeled" and .label.name=="factory:building")|.created_at' | tail -1)"
	[ -n "$at" ] || continue
	age=$((now_s - $(epoch "$at")))
	[ "$age" -gt "$max" ] || continue
	if [ "$kind" = issue ]; then
		[ "$(gh api "repos/$FACTORY_REPO/git/matching-refs/heads/factory/$n-" --jq length)" = 0 ] || continue
		awk -v n="$n" '{ if (index($2, "factory/" n "-") == 1) f = 1; for (i = 4; i <= NF; i++) if ($i == n) f = 1 } END { exit !f }' <<<"$prs" && continue
		why="claimed at $at ($((age / 3600)) h ago) with no branch, no open PR and no live build lease since: the claiming run died"
		to=ready
	else
		sha="$(awk -v n="$n" '$1 == n { print $3 }' <<<"$prs")"
		[ -n "$sha" ] || continue
		c="$(gh api "repos/$FACTORY_REPO/commits/$sha" --jq .commit.committer.date)"
		[ -n "$c" ] && [ "$(epoch "$c")" -le "$(epoch "$at")" ] || continue
		why="rework claimed at $at ($((age / 3600)) h ago) with no commit on the branch and no live build lease since: the claiming run died"
		to=rework
	fi
	echo "$kind $n $lane: $why"
	found=0
	[ -z "$ret" ] || "$(dirname "$0")/stage.sh" "$kind" "$n" "$to" "Returned by the Medic (#223): $why. The $lane lane takes it again." >/dev/null
done 3< <(gh api "repos/$FACTORY_REPO/issues?state=open&labels=factory:building&per_page=100" \
	--jq '.[]|"\(if .pull_request then "pr" else "issue" end) \(.number) \([.labels[].name|select(startswith("builder:"))][0] // "builder:opus"|ltrimstr("builder:"))"')
exit "$found"
