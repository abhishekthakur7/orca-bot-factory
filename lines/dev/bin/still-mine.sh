#!/usr/bin/env bash
# The review/qa stations call this before each heavy step (build, run-app, export, real use) and as soon as a run resumes
# after a pause: if the PR is still in the station's stage, exit 0 silently. If not, log `stale`, print why, exit 1.
# If labels cannot be read (gh signed out, no network), exit 2 without logging: an ordinary error, not stale.
# Usage: still-mine.sh <pr> <stage> <station>
# Builder (#267): still-mine.sh <issue, or the PR of a rework> building builder-<lane>, from the run's own worktree
# (exit 3 from anywhere else, #292).
. "$(dirname "$0")/lib.sh"
pr="${1:?pr}"; want="${2:?stage}"; station="${3:?station}"
if [ "$want" = building ]; then
	# The claim is found from this run's own worktree (bot-<station>-*, a linked worktree). Any other root, such as the main
	# checkout (the root when started from outside the repo, ledger.sh), would count every claim the item ever had and stop a
	# healthy run as "claimed again" (#292): refuse with exit 3 instead, counting nothing.
	{ case "$(basename "$REPO_ROOT")" in "bot-$station-"*) true ;; *) false ;; esac &&
		[ "$(git -C "$REPO_ROOT" rev-parse --absolute-git-dir)" != "$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-common-dir)" ]; } \
		|| { echo "factory: still-mine.sh $station must be started from this run's worktree (bot-$station-*), not from $REPO_ROOT: run it as cd <worktree> && \$STATE/bin/still-mine.sh ..." >&2; exit 3; }
	# A builder run paused past the dead-claim return (#223) may find its claim returned, or taken by another run that builds
	# on the same branch name. Still its own: the item is at factory:building and the only factory:building label added since
	# this run's worktree was made (bot-workspace.sh makes it before the claim; one minute of clock slack) is this run's claim.
	# A claim already removed before the worktree was made (a previous run's, returned at its cleanup, #268) is not counted.
	info="$(gh api "repos/$FACTORY_REPO/issues/$pr" --jq '"\(if .pull_request then "pr" else "issue" end) \([.labels[].name|select(startswith("factory:"))|ltrimstr("factory:")]|join(","))"')" \
		|| { echo "factory: could not read the stage of #$pr" >&2; exit 2; }
	kind="${info%% *}"; cur="${info#* }"
	# Whose claim it is comes from the run log (#292): a second live worktree of the same lane matches the name above too.
	# A worktree that never claimed the item is refused (exit 3); one whose claim is no longer the last is stale.
	ws="$(basename "$REPO_ROOT")"
	claimers="$(jq -Rnr --arg r "$kind#$pr" '[inputs | fromjson? | objects | select(.ref == $r and (.result == "claimed" or .result == "claimed-rework")) | .ws // "-"] | join(" ")' "$RUNS")" \
		|| { echo "factory: could not read the run log $RUNS" >&2; exit 2; }
	case " $claimers " in *" $ws "*) ;; *)
		echo "factory: $ws holds no claim of $kind #$pr in the run log: start still-mine.sh from the worktree of the run that claimed it" >&2; exit 3 ;;
	esac
	case ",$cur," in *",building,"*)
		if [ "${claimers##* }" != "$ws" ]; then
			why="it was claimed again by another run (${claimers##* })"
			log_run "$station" "$kind#$pr" "stale" "" "$why (at resume or before a push)"
			die "$kind #$pr is no longer this run's: $why. Stopping this run: push nothing, change no label."
		fi
		made="$(stat -f %B "$(git -C "$REPO_ROOT" rev-parse --absolute-git-dir)")" \
			|| { echo "factory: could not read when this worktree was made" >&2; exit 2; }
		since="$(date -u -r $((made - 60)) +%Y-%m-%dT%H:%M:%SZ)"; born="$(date -u -r "$made" +%Y-%m-%dT%H:%M:%SZ)"
		events="$(gh api --paginate "repos/$FACTORY_REPO/issues/$pr/events?per_page=100" \
			--jq '.[]|select((.event=="labeled" or .event=="unlabeled") and .label.name=="factory:building")|"\(.event) \(.created_at)"')" \
			|| { echo "factory: could not read the claims of #$pr" >&2; exit 2; }
		claims="$(awk -v since="$since" -v born="$born" '
			$1 == "labeled" { at = $2; if (at >= since) n++ }
			$1 == "unlabeled" && at != "" { if (at >= since && $2 < born) n--; at = "" }
			END { print n + 0 }' <<<"$events")"
		[ "$claims" != 1 ] || exit 0
		why="it was claimed again by another run ($claims factory:building labels since this run's worktree was made at $since)"
		[ "$claims" != 0 ] || why="no claim by this run found since its worktree was made at $since" ;;
	*) why="its claim was returned: it is at '${cur:-no stage}', no longer building" ;;
	esac
	log_run "$station" "$kind#$pr" "stale" "" "$why (at resume or before a push)"
	die "$kind #$pr is no longer this run's: $why. Stopping this run: push nothing, change no label."
fi
cur="$(pr_stages "$pr")" || { echo "factory: could not read the stage of PR #$pr" >&2; exit 2; }
case ",$cur," in *",$want,"*) exit 0 ;; esac
# QA also keeps a PR waiting for the mouse loan, before and after mouse.sh claim (qa_may_keep in lib.sh).
if [ "$want" = qa ]; then
	rc=0; qa_may_keep "$pr" || rc=$?
	[ "$rc" != 0 ] || exit 0
	[ "$rc" != 2 ] || { echo "factory: could not read the labels of PR #$pr" >&2; exit 2; }
fi
log_run "$station" "pr#$pr" "stale" "" "PR is at '$cur', no longer $want (before a heavy step)"
die "PR #$pr is at '${cur:-no stage}', no longer $want: stopping this run, skipping the heavy step."
