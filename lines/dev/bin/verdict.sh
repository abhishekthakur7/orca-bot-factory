#!/usr/bin/env bash
# A station's verdict on a PR. station: check (lean flow: pass|changes only; past FACTORY_MAX_ROUNDS send-backs the PR is
# parked on the FACTORY_MAX_ROUNDS-th send-back, never needs-human) or the older review|qa|design. verdict: pass|changes|needs-human|noship,
# and needs-mouse (QA only): like needs-human, plus the `qa:needs-mouse` mark so a later QA run picks it up when the owner adds `qa:mouse-ok`,
# and conflict (review/QA only, #170): the PR's only blocking item is a conflict with main. Not a `changes` round: the PR goes to
# needs-human with `blocked:merge` for the Medic, like a blocked ship. A PR's third `conflict` stops there for Monica instead.
# The report body is read from a (markdown) file to keep its formatting.
# review|qa also pass <reviewed-sha>, the PR HEAD the station started on (read before the work, never at verdict time).
# If HEAD has moved since, nothing is written and the PR stays at the station to be checked again on the new HEAD.
. "$(dirname "$0")/lib.sh"
pr="${1:?pr}"; station="${2:?station}"; verdict="${3:?verdict}"; report="${4:-}"; reviewed_sha="${5:-}"
# A QA verdict ends the QA run, also when it is refused below (HEAD moved, stage guard, unreadable HEAD): release the mouse
# lock if that run still holds it for this PR, or the global lock, which never expires, blocks every later mouse QA (#241).
[ "$station" != qa ] || trap '"$(dirname "$0")/mouse.sh" release "$pr" >/dev/null 2>&1 || true' EXIT
[ "$verdict" != needs-mouse ] || [ "$station" = qa ] || die "only QA may give needs-mouse"
[ "$station" != check ] || [ "$verdict" = pass ] || [ "$verdict" = changes ] || die "check gives pass or changes only: the checker never hands a PR to the owner"
[ "$verdict" != conflict ] || [ "$station" = review ] || [ "$station" = qa ] || die "only review or QA may give conflict"
# Guard: only give a verdict while the PR is still at the station's stage. A run that hung (e.g. Codex ran out of limit and
# Orca let it continue later) may wake up after the fallback lane finished; then it must not change the stage.
case "$station" in check|review|qa|design) want="$station" ;; *) want="" ;; esac
if [ -n "$want" ]; then
	cur="$(pr_stages "$pr")"
	case ",$cur," in *",$want,"*) ;; *)
		# QA may also give the verdict on a PR waiting for / using the mouse loan (needs-human + qa:needs-mouse, #159).
		rc=1; [ "$want" != qa ] || { rc=0; qa_may_keep "$pr" || rc=$?; }
		[ "$rc" != 2 ] || die "could not read the labels of PR #$pr: no verdict written, run again later."
		if [ "$rc" != 0 ]; then
			log_run "$station" "pr#$pr" "stale" "" "PR is at '$cur', no longer $want"
			die "PR #$pr is at '${cur:-no stage}', no longer $want: another run already finished it. No verdict written; stopping this run."
		fi ;;
	esac
fi
issue="$(issue_of_pr "$pr")"
# A hidden mark records the PR's HEAD SHA at verdict time so the Shipper merges only the approved commit.
# If HEAD cannot be read, stop before writing anything: a verdict without a SHA can never ship.
head_sha="$(gh pr view "$pr" -R "$FACTORY_REPO" --json headRefOid --jq .headRefOid 2>/dev/null || true)"
[[ "$head_sha" =~ ^[0-9a-f]{40}$ ]] || die "could not read the HEAD of PR #$pr ('$head_sha'): no verdict written, run again later."
case "$station" in check|review|qa)
	[[ "$reviewed_sha" =~ ^[0-9a-f]{40}$ ]] || die "$station verdict needs the reviewed SHA as 5th argument (the PR HEAD read when the run started): no verdict written."
	if [ "$reviewed_sha" != "$head_sha" ]; then
		log_run "$station" "pr#$pr" "stale-sha" "" "checked ${reviewed_sha:0:12}, HEAD is now ${head_sha:0:12}"
		if [ "$station" = qa ] && [ -f "$STATE_DIR/qa/mouse-used-$pr" ]; then
			# This run spent the owner's mouse loan and ends without a verdict: give the mouse back, end the loan, tell the owner (#265).
			"$(dirname "$0")/mouse.sh" release "$pr" >/dev/null 2>&1 || true
			# Remove the mark only once the owner has been told, so a retry still knows the loan was used.
			gh pr comment "$pr" -R "$FACTORY_REPO" --body "QA used the owner's mouse loan (\`qa:mouse-ok\`) on ${reviewed_sha:0:12}, but the PR's HEAD moved to ${head_sha:0:12} before the verdict, so **no verdict was written and the loan is used up**. The mouse is free again. For QA to use the mouse on the new HEAD, add \`qa:mouse-ok\` again." >/dev/null &&
				rm -f "$STATE_DIR/qa/mouse-used-$pr" || echo "factory: could not tell the owner on PR #$pr that the mouse loan was used up; run this again." >&2
		fi
		die "PR #$pr: this run checked ${reviewed_sha:0:12} but HEAD is now ${head_sha:0:12}. No verdict written; the PR keeps its stage and is checked again on the new HEAD. Stopping this run."
	fi ;;
esac
sha_mark=" sha=$head_sha"
body="$( [ -n "$report" ] && cat "$report" || echo "(no report)")"
gh pr comment "$pr" -R "$FACTORY_REPO" --body "$(printf '<!-- factory:%s:%s%s -->\n### %s · %s\n\n%s\n' "$station" "$verdict" "$sha_mark" "$station" "$verdict" "$body")" >/dev/null
# check counts only its own send-backs (old review/QA marks do not count toward its rounds).
mk='[a-z]+'; [ "$station" != check ] || mk=check
rounds="$(gh pr view "$pr" -R "$FACTORY_REPO" --json comments --jq "[.comments[].body|select(test(\"<!-- factory:$mk:changes( sha=[0-9a-f]+)? -->\"))]|length")"
case "$verdict" in
pass)
	case "$station" in
	check) next=approved ;;
	review) next=qa
		# QA already passed this exact commit (ship.sh sent the PR back because review had passed another one): no second QA run (#242).
		qa_sha="$(gh pr view "$pr" -R "$FACTORY_REPO" --json comments --jq '[.comments[].body|select(test("\\A<!-- factory:qa:"))]|last // ""
			| [capture("\\A<!-- factory:qa:pass sha=(?<s>[0-9a-f]{40}) -->").s]|first // ""' 2>/dev/null || true)"
		[ "$qa_sha" != "$head_sha" ] || next=approved ;;
	qa) next=approved ;;
	*) next=approved ;;
	esac
	# Protected paths (config.sh FACTORY_PROTECTED_PATHS): bots alone never approve such a PR, nor one whose file list cannot
	# be read. It is parked for the owner, who reads the diff and moves it to approved by hand; the pass mark above keeps its sha.
	if [ "$next" = approved ]; then
		prc=0; prot="$(protected_files "$pr" || exit $?)" || prc=$?   # exit, not a failing call: no false line in errors.log
		if [ "$prc" != 0 ]; then
			next=parked; verdict="parked:protected"
			what="$( [ "$prc" = 2 ] && echo "its changed files could not be read" || echo "it changes protected paths: $(head -10 <<<"$prot" | sed 's/.*/`&`/' | paste -sd, - | sed 's/,/, /g')")"
			gh pr comment "$pr" -R "$FACTORY_REPO" --body "→ **parked**: $station passed, but $what. Bots cannot approve such a PR (\`FACTORY_PROTECTED_PATHS\`). The owner reads the diff and, to ship it, runs \`factory/bin/stage.sh pr $pr approved\`." >/dev/null
		fi
	fi
	set_stage pr "$pr" "$next"; [ -n "$issue" ] && set_stage issue "$issue" "$next" ;;
changes)
	if [ "$station" = check ] && [ "$rounds" -ge "$FACTORY_MAX_ROUNDS" ]; then
		# Lean flow: at most FACTORY_MAX_ROUNDS (2) check rounds, no owner: the PR waits as parked (daily summary), blocking nothing else.
		set_stage pr "$pr" parked; [ -n "$issue" ] && set_stage issue "$issue" parked; verdict="parked"
	elif [ "$rounds" -gt "$FACTORY_MAX_ROUNDS" ]; then
		set_stage pr "$pr" needs-human; [ -n "$issue" ] && set_stage issue "$issue" needs-human; verdict="stuck"
	else
		set_stage pr "$pr" rework; [ -n "$issue" ] && set_stage issue "$issue" building
		# Sonnet gets one round to fix its own work; a second send-back moves it to Opus. (Before 30/11 it moved on the first:
		# 16/28 Sonnet PRs escalated, and Opus re-read from scratch for mistakes Sonnet could fix itself.)
		# Lean flow: the size picked the lane at design, so a check send-back stays in its lane.
		if [ "$station" != check ] && [ -n "$issue" ] && [ "$rounds" -ge 2 ] && [ "$(lane_of pr "$pr")" = sonnet ]; then
			"$(dirname "$0")/escalate.sh" "$issue" "sent back by $station, round $rounds" "$pr" >/dev/null || true
		fi
	fi ;;
needs-human|noship)
	set_stage pr "$pr" needs-human; [ -n "$issue" ] && set_stage issue "$issue" needs-human ;;
needs-mouse)
	set_stage pr "$pr" needs-human; [ -n "$issue" ] && set_stage issue "$issue" needs-human
	label_add "$pr" qa:needs-mouse ;;
conflict)
	set_stage pr "$pr" needs-human; [ -n "$issue" ] && set_stage issue "$issue" needs-human
	conflicts="$(gh pr view "$pr" -R "$FACTORY_REPO" --json comments --jq '[.comments[].body|select(test("<!-- factory:[a-z]+:conflict( sha=[0-9a-f]+)? -->"))]|length')"
	if [ "$conflicts" -le 2 ]; then
		verdict="blocked:merge" # has-medic.sh wakes the Medic: merge main, gate, back to review
	else
		# main keeps moving under this PR: stop the merge loop, Monica decides (split, rebase, rework).
		verdict="needs-human"
		gh pr comment "$pr" -R "$FACTORY_REPO" --body "→ **needs-human**: conflict with \`$FACTORY_BASE\` again (conflict verdict #${conflicts}); the Medic no longer merges it by itself. Monica decides the next step." >/dev/null
	fi ;;
*) die "invalid verdict: $verdict" ;;
esac
# A QA verdict ends the loan's mark (the EXIT trap above releases the mouse lock).
[ "$station" != qa ] || rm -f "$STATE_DIR/qa/mouse-used-$pr"
log_run "$station" "pr#$pr" "$verdict" "$rounds" "sha=$head_sha"
echo "PR=$pr STATION=$station VERDICT=$verdict ROUNDS=$rounds"
