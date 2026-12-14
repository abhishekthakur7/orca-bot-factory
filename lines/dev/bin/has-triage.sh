#!/usr/bin/env bash
# Triage precheck: exit 0 and print the numbers of the owner's open factory issues that have no milestone yet
# (any factory:* label except the digest and compass bookkeeping issues); exit 1 when there are none, 2 when GitHub cannot be read.
# Also exit 1 while the repo has no milestone with a due date: until the owner approves the goal slices, triage would
# only park everything in Later.
. "$(dirname "$0")/lib.sh"
if ! dated="$(gh api "repos/$FACTORY_REPO/milestones?state=open&per_page=100" --jq '[.[] | select(.due_on != null)] | length')"; then
	echo "factory: has-triage: could not read the milestones" >&2; exit 2
fi
[ "${dated:-0}" -gt 0 ] || exit 1
if ! list="$(gh api "repos/$FACTORY_REPO/issues?state=open&creator=$FACTORY_OWNER&per_page=100" --paginate --jq '.[]
	| select(.pull_request | not) | select(.milestone == null)
	| select([.labels[].name | select(startswith("factory:"))] | any(. != "factory:digest" and . != "factory:compass"))
	| .number')"; then
	echo "factory: has-triage: could not read the open issues" >&2; exit 2
fi
[ -n "$list" ] || exit 1
echo "$list"
