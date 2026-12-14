#!/usr/bin/env bash
# Opens the PR (or sends an existing PR back after rework). Requires a green gate on HEAD.
# Lean flow: a size:chore task (size set at design) is checked by the gate alone and goes straight to approved;
# every other PR goes to the one check step.
# The builder writes a reader summary to $STATE_DIR/summary-<issue>.md before calling it.
. "$(dirname "$0")/lib.sh"
issue="${1:?issue number}"
cd "$(git rev-parse --show-toplevel)"
sha="$(git rev-parse HEAD)"
[ "$(head_status "$sha")" = success ] || die "gate not green on $sha; run factory/bin/gate.sh"
branch="$(git rev-parse --abbrev-ref HEAD)"
lane="$(lane_of issue "$issue")"
pr="$(gh pr list -R "$FACTORY_REPO" --head "$branch" --state open --json number --jq '.[0].number // empty')"
if [ -z "$pr" ]; then
	summary="$STATE_DIR/summary-$issue.md"; [ -f "$summary" ] || echo "(the Builder wrote no summary)" > "$summary"
	title="$(gh issue view "$issue" -R "$FACTORY_REPO" --json title --jq .title)"
	body="$(printf 'Closes #%s\n\n%s\n\n---\nBuilder·%s · gate `%s` green on %s\n' "$issue" "$(cat "$summary")" "$lane" "$FACTORY_STATUS_CONTEXT" "${sha:0:12}")"
	url="$(gh pr create -R "$FACTORY_REPO" --base "$FACTORY_BASE" --head "$branch" --title "$title" --body "$body" --label "builder:$lane")"
	pr="${url##*/}"
fi
size="$(size_of issue "$issue")"
[ -n "$size" ] && label_add "$pr" "size:$size" || true
# A hotfix design releases as a patch as soon as its PR merges (has-release.sh looks for merged PRs labelled hotfix).
if gh issue view "$issue" -R "$FACTORY_REPO" --json labels --jq '.labels[].name' | grep -qx hotfix; then label_add "$pr" hotfix; fi
next=check; [ "$size" != chore ] || next=approved
# A chore touching a protected path (config.sh FACTORY_PROTECTED_PATHS) or one whose file list cannot be read goes to check,
# never straight to approved; check's pass then parks it for the owner (verdict.sh).
if [ "$next" = approved ] && ! protected_files "$pr" >/dev/null; then next=check; fi
set_stage pr "$pr" "$next"
set_stage issue "$issue" "$next"
log_run "builder-$lane" "pr#$pr" opened
echo "PR=$pr"
