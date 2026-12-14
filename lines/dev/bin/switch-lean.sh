#!/usr/bin/env bash
# One-time switch of the live board to the lean flow (Task 6). Without --apply it only prints what it would do.
#   1. creates the new labels (factory:check, factory:parked, design:ok, size:chore|small|large, hotfix)
#   2. open PRs at factory:review or factory:qa → check (the review and QA stations are gone), with their issues
#   3. open PRs at factory:needs-human → parked (the owner is no longer asked; Monica redesigns them)
#   4. size:S → also size:small, size:M → also size:large, on open issues and PRs that have no new size yet
#   5. writes $STATE/switch/design-batch.md: the issues waiting for the owner's design approval (ready, design, arch,
#      needs-human without design:ok), for Monica's first design batch. design:ok itself is never added here.
# Test: factory/tests/switch-test.sh
. "$(dirname "$0")/lib.sh"
apply=""; [ "${1:-}" = --apply ] && apply=1
do_() { if [ -n "$apply" ]; then "$@"; else :; fi; }
say() { if [ -n "$apply" ]; then echo "$1"; else echo "would $1"; fi; }
newsize() { case "$1" in *size:chore*|*size:small*|*size:large*) echo "" ;; *size:S*) echo small ;; *size:M*) echo large ;; *) echo "" ;; esac; }

for l in "factory:check|5319e7|One check per PR (lean flow)" "factory:parked|ededed|Two check rounds failed; waits in the daily summary, blocks nothing" \
	"design:ok|0e8a16|The owner approved this design; only these are built" "size:chore|ededed|Set at design: gate only (lean flow)" \
	"size:small|ededed|Set at design: gate + VM e2e; Sonnet lane" "size:large|ededed|Set at design: gate + code read + VM e2e; Opus lane" \
	"hotfix|b60205|Releases as a patch as soon as it merges"; do
	IFS='|' read -r name color desc <<<"$l"
	say "create label $name"; do_ gh label create "$name" -R "$FACTORY_REPO" --color "$color" --description "$desc" --force >/dev/null
done

prs="$(gh pr list -R "$FACTORY_REPO" --state open --limit 200 --json number,title,labels)"
while IFS=$'\x1f' read -r n labels; do
	[ -n "$n" ] || continue
	to=""; case ",$labels," in *,factory:review,*) from=review; to=check ;; *,factory:qa,*) from=qa; to=check ;; *,factory:needs-human,*) from=needs-human; to=parked ;; esac
	if [ -n "$to" ]; then
		say "move PR #$n $from → $to"
		issue="$(issue_of_pr "$n" 2>/dev/null || true)"
		do_ set_stage pr "$n" "$to"; [ -z "$issue" ] || do_ set_stage issue "$issue" "$to"
	fi
	s="$(newsize "$labels")"; [ -z "$s" ] || { say "add size:$s to PR #$n"; do_ label_add "$n" "size:$s"; }
done < <(jq -r '.[] | [(.number|tostring), ([.labels[].name] | join(","))] | join("\u001f")' <<<"$prs")

issues="$(gh issue list -R "$FACTORY_REPO" --state open --limit 400 --json number,title,labels,milestone)"
while IFS=$'\x1f' read -r n labels; do
	[ -n "$n" ] || continue
	s="$(newsize "$labels")"; [ -z "$s" ] || { say "add size:$s to issue #$n"; do_ label_add "$n" "size:$s"; }
done < <(jq -r '.[] | [(.number|tostring), ([.labels[].name] | join(","))] | join("\u001f")' <<<"$issues")

mkdir -p "$STATE_DIR/switch"; batch="$STATE_DIR/switch/design-batch.md"
{
	echo "# Design batch for the owner (lean flow switch, $(date +%F))"
	echo; echo "Each line: issue, size (from size:S → small, size:M → large; Monica marks chores), milestone, title. On the owner's yes: design:ok + ready."
	echo
	jq -r '.[] | ([.labels[].name]) as $l
		| select(any($l[]; . == "factory:ready" or . == "factory:design" or . == "factory:arch" or . == "factory:needs-human"))
		| select(any($l[]; . == "design:ok") | not)
		| (if any($l[]; . == "size:chore") then "chore" elif any($l[]; . == "size:small" or . == "size:S") then "small"
		   elif any($l[]; . == "size:large" or . == "size:M") then "large" else "size not set" end) as $s
		| "- #\(.number) · \($s) · \(.milestone.title // "no milestone") · \(.title)"' <<<"$issues"
} >"$batch"
echo "design batch: $batch ($(grep -c '^- #' "$batch") issues)"
[ -n "$apply" ] || echo "dry run: nothing changed; run again with --apply"
