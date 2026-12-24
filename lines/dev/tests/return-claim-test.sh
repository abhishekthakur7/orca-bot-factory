#!/usr/bin/env bash
# Tests that a builder run ending without work for its claim gives the claim back at cleanup (#268), with a fake gh,
# on a copy of factory/ in a temp repo: claim.sh in a bot-* worktree, then RUN.md step 5 (claim.sh return <worktree>, then
# bot-cleanup.sh <worktree>, which this PR leaves as it was: the main checkout's copy may lag origin/main).
# Run when claim.sh or bot-cleanup.sh changes: bash factory/tests/return-claim-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export FACTORY_LEDGER_DIRECT=1 # test this copy of factory/bin, not origin/main (ledger.sh, #195)
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'rm -rf "$tmp"' EXIT # only after the check above: a failed mktemp must never make this delete the caller's folder
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails+1)); fi; }

git init -q --bare "$tmp/remote.git" \
	&& git clone -q "$tmp/remote.git" "$tmp/repo" 2>/dev/null || { echo "setup failed: git init or clone" >&2; exit 2; }
cd "$tmp/repo" && [ "$(git rev-parse --show-toplevel)" = "$tmp/repo" ] || { echo "setup failed: not inside the throwaway repo; nothing was written" >&2; exit 2; }
git config user.email t@t && git config user.name t && git checkout -q -b main
cp -R "$src" factory; git add -A && git commit -qm base && git push -q origin main
runs="$tmp/repo/.git/factory/runs.jsonl"
export FIX="$tmp/issues.json" BRANCHES="$tmp/branches" HEADS="$tmp/heads" COMMENTS="$tmp/comments" STATUSES="$tmp/statuses"
: >"$BRANCHES"; : >"$HEADS"; : >"$COMMENTS"; : >"$STATUSES"

# Fake gh. $FIX: issues and PRs {number,title,labels:[name]} (PRs carry pull_request, as in REST). $BRANCHES: pushed branch
# names. $HEADS: "<pr> <sha>" lines. Comments are appended to $COMMENTS. REWORK="<pr> <branch> <sha>" is the open rework PR.
# FAIL_POST=1: adding a label fails, as on a GitHub 502; FAIL_DELETE=1: removing one. FAIL_COMMENT=1: a comment fails.
# $STATUSES: "<sha> <gate state>" lines. CHECK: the JSON of the open PRs at factory:check ({number,headRefOid,labels}).
gh() {
	local q="" want=() a prev="" sub="$1 ${2:-}" n
	for a in "$@"; do
		[ "$prev" = --jq ] && q="$a"; [ "$prev" = --label ] && want+=("$a"); prev="$a"
	done
	case "$sub" in
	"pr list") case "${want[*]:-}" in
		factory:check) jq -r "$q" <<<"${CHECK:-[]}" ;;
		*) if [ -n "$q" ]; then echo "${REWORK:-}"; else echo "[]"; fi ;; # no --jq: prs_in_flight, no PR in flight
		esac ;;
	"api graphql") echo "${REWORK_ISSUE:-}" ;;
	"issue list") jq -c '[.[]|select(.labels as $l|all($ARGS.positional[];. as $w|$l|index($w)))]' --args ${want[@]+"${want[@]}"} <"$FIX" | jq -c 'map(.labels |= map({name:.}))' | jq -r "$q" ;;
	"issue view") case "$*" in
		*"--json body"*) echo "" ;;
		*) jq -r --argjson n "$3" '.[]|select(.number==$n)|.title' "$FIX" ;;
		esac ;;
	"issue edit") ;;
	"issue comment"|"pr comment") [ -z "${FAIL_COMMENT:-}" ] || { echo "HTTP 502" >&2; return 1; }; echo "$1#$3 ${*: -1}" >>"$COMMENTS" ;;
	"api repos/"*"/issues?"*)
		a="${2#*labels=}"; IFS=, read -ra want <<<"${a%%&*}"
		jq -c '[.[]|select(.labels as $l|all($ARGS.positional[];. as $w|$l|index($w)))]' --args ${want[@]+"${want[@]}"} <"$FIX" | jq -r "$q" ;;
	"api repos/"*"/git/matching-refs/heads/"*) { grep "^${2#*/matching-refs/heads/}" "$BRANCHES" || true; } | jq -R '{ref:("refs/heads/"+.), object:{sha:"x"}}' | jq -s . | jq -r "${q:-.}" ;;
	"api repos/"*"/commits/"*"/statuses") awk -v s="$(cut -d/ -f5 <<<"$2")" '$1==s{print $2; f=1} END{if(!f) print "none"}' "$STATUSES" ;;
	"api repos/"*"/pulls/"*) awk -v n="${2##*/}" '$1==n{print $2}' "$HEADS" ;;
	"api -X")
		n="$(cut -d/ -f5 <<<"$4")"
		if [ "$3" = POST ]; then
			[ -z "${FAIL_POST:-}" ] || { echo "HTTP 502" >&2; return 1; }
			for a in "${@:5}"; do case "$a" in labels*) jq --argjson n "$n" --arg l "${a#labels[]=}" 'map(if .number==$n and (.labels|index($l)|not) then .labels+=[$l] else . end)' "$FIX" >"$FIX.t" && mv "$FIX.t" "$FIX" ;; esac; done
		else
			[ -z "${FAIL_DELETE:-}" ] || { echo "HTTP 502" >&2; return 1; }
			a="${4##*/}"; a="${a//%3A/:}"
			jq --argjson n "$n" --arg l "$a" 'map(if .number==$n then .labels-=[$l] else . end)' "$FIX" >"$FIX.t" && mv "$FIX.t" "$FIX"
		fi ;;
	"api repos/"*) n="$(cut -d/ -f5 <<<"$2")"; jq -r --argjson n "$n" '.[]|select(.number==$n)|.labels[]' "$FIX" ;;
	*) echo "fake gh: unknown '$*'" >&2; return 1 ;;
	esac
}
export -f gh
item() { local n="$1"; shift; jq -cn --argjson n "$n" '$ARGS.positional|{number:$n,title:"Task \($n)",labels:.}' --args "$@"; }
pr() { item "$@" | jq -c '.pull_request = {}'; }
stage_of() { jq -r --argjson n "$1" '.[]|select(.number==$n)|.labels[]|select(startswith("factory:"))' "$FIX"; }
released() { jq -r --arg r "$1" --arg w "$2" 'select(.ref==$r and .ws==$w and .result=="released")|.place' "$runs"; }
newwt() { git -C "$tmp/repo" worktree add -q --detach "$tmp/repo-wt/$1" main && echo "$tmp/repo-wt/$1"; }
cleanup() { # RUN.md step 5; exit code: claim.sh return's
	local rc; (cd "$1" && bash "$tmp/repo/factory/bin/claim.sh" return "$1" >/dev/null 2>&1); rc=$?
	(cd "$tmp" && FACTORY_CLEANUP_MAIN="$tmp/repo" bash "$tmp/repo/factory/bin/bot-cleanup.sh" "$1" >/dev/null 2>&1)
	return "$rc"
}
exists() { [ -d "$1" ] && echo kept || echo gone; }
mkdir -p "$tmp/repo-wt"

# K1 + K6: the piped claim line of #193. `eval` runs in the pipe's subshell, so the run never sees the issue it claimed.
{ item 7 factory:ready design:ok size:small builder:sonnet; item 9 factory:ready design:ok size:large builder:opus; pr 20 factory:rework builder:sonnet; pr 21 factory:rework builder:sonnet; } | jq -s . >"$FIX"
w1="$(newwt bot-builder-sonnet-1)"
seen="$(cd "$w1" && eval "$(factory/bin/claim.sh sonnet 2>/dev/null)" | head -5; echo "${ISSUE:-}")"
check "K6 piped claim: the run sees no issue" "" "$seen"
check "K6 piped claim: issue 7 was claimed anyway" factory:building "$(stage_of 7)"
cleanup "$w1"; rc=$?
check "K1 cleanup finishes" 0 "$rc"
check "K1 issue back at factory:ready" factory:ready "$(stage_of 7)"
check "K1 comment says why" 1 "$(grep -c '^issue#7 .*Back to \*\*ready\*\*.*bot-builder-sonnet-1) ended without a branch or PR' "$COMMENTS")"
check "K1 one run-log line, place ready" ready "$(released issue#7 bot-builder-sonnet-1)"
check "K1 worktree removed" gone "$(exists "$w1")"

# K3: the lane's next slot takes work again.
w2="$(newwt bot-builder-sonnet-2)"
out="$(cd "$w2" && factory/bin/claim.sh sonnet 2>/dev/null)"; rc=$?
check "K3 next claim succeeds" 0 "$rc"
check "K3 next claim takes issue 7" 7 "$(sed -n 's/^ISSUE=//p' <<<"$out")"

# K2: the run pushed a branch for its issue → nothing returned.
echo "factory/7-task-7" >>"$BRANCHES"
cleanup "$w2"
check "K2 pushed branch: issue stays building" factory:building "$(stage_of 7)"
check "K2 pushed branch: no released line" "" "$(released issue#7 bot-builder-sonnet-2)"

# K2: a commit not pushed anywhere → the work stays claimed (and the worktree stays).
w3="$(newwt bot-builder-opus-3)"
(cd "$w3" && factory/bin/claim.sh opus >/dev/null 2>&1 && git commit -q --allow-empty -m wip)
cleanup "$w3"
check "K2 unpushed commit: issue stays building" factory:building "$(stage_of 9)"
check "K2 unpushed commit: worktree kept" kept "$(exists "$w3")"

# K2 rework: the run pushed a new commit to its PR → nothing returned.
echo "20 aaa" >>"$HEADS"
w4="$(newwt bot-builder-sonnet-4)"
(cd "$w4" && REWORK="20 factory/5-x aaa" REWORK_ISSUE=5 factory/bin/claim.sh sonnet >/dev/null 2>&1)
check "K2 rework claimed" factory:building "$(stage_of 20)"
sed -i '' 's/^20 aaa$/20 bbb/' "$HEADS" 2>/dev/null || sed -i 's/^20 aaa$/20 bbb/' "$HEADS"
cleanup "$w4"
check "K2 rework with a new commit: stays building" factory:building "$(stage_of 20)"

# K4: a rework claim whose PR head did not move → back to factory:rework.
echo "21 ccc" >>"$HEADS"
w5="$(newwt bot-builder-sonnet-5)"
(cd "$w5" && REWORK="21 factory/6-y ccc" REWORK_ISSUE=6 factory/bin/claim.sh sonnet >/dev/null 2>&1)
check "K4 rework claimed" factory:building "$(stage_of 21)"
cleanup "$w5"
check "K4 PR back at factory:rework" factory:rework "$(stage_of 21)"
check "K4 comment on the PR" 1 "$(grep -c '^pr#21 .*Back to \*\*rework\*\*.*without a new commit' "$COMMENTS")"
check "K4 one run-log line, place build" build "$(released pr#21 bot-builder-sonnet-5)"

# A claim followed by a later line for the same ref (another run claimed it since) is not touched.
w6="$(newwt bot-builder-sonnet-6)"
jq -cn '{schema:"bot-run-log/1",station:"builder-sonnet",ref:"issue#30",result:"claimed",ws:"bot-builder-sonnet-6",note:""}' >>"$runs"
jq -cn '{schema:"bot-run-log/1",station:"builder-sonnet",ref:"issue#30",result:"claimed",ws:"bot-builder-sonnet-other",note:""}' >>"$runs"
jq --argjson e "$(item 30 factory:building builder:sonnet)" '. + [$e]' "$FIX" >"$FIX.t" && mv "$FIX.t" "$FIX"
cleanup "$w6"
check "claimed since by another run: untouched" factory:building "$(stage_of 30)"

# A label write that fails while returning: the issue keeps its stage, nothing says it is ready, and the step reports it.
w7="$(newwt bot-builder-opus-7)"
jq -cn '{schema:"bot-run-log/1",station:"builder-opus",ref:"issue#40",result:"claimed",ws:"bot-builder-opus-7",note:""}' >>"$runs"
jq --argjson e "$(item 40 factory:building builder:opus)" '. + [$e]' "$FIX" >"$FIX.t" && mv "$FIX.t" "$FIX"
FAIL_POST=1 cleanup "$w7"; rc=$?
check "label write fails: claim.sh return exits 1" 1 "$rc"
check "label write fails: issue stays building" factory:building "$(stage_of 40)"
check "label write fails: no comment" 0 "$(grep -c '^issue#40 ' "$COMMENTS")"
check "label write fails: no released line" "" "$(released issue#40 bot-builder-opus-7)"

# #292 K1: the label moved back but the comment failed → the next call writes only the missing comment and run-log line,
# and the return is recorded exactly once.
w8="$(newwt bot-builder-opus-8)"
jq -cn '{schema:"bot-run-log/1",station:"builder-opus",ref:"issue#41",result:"claimed",ws:"bot-builder-opus-8",note:""}' >>"$runs"
jq --argjson e "$(item 41 factory:building builder:opus)" '. + [$e]' "$FIX" >"$FIX.t" && mv "$FIX.t" "$FIX"
(cd "$w8" && FAIL_COMMENT=1 bash "$tmp/repo/factory/bin/claim.sh" return "$w8" >/dev/null 2>&1); rc=$?
check "K1b comment fails: exits 1" 1 "$rc"
check "K1b comment fails: label already moved" factory:ready "$(stage_of 41)"
cleanup "$w8"; rc=$?
check "K1b called again: exits 0" 0 "$rc"
check "K1b called again: the missing comment" 1 "$(grep -c '^issue#41 .*Back to \*\*ready\*\*' "$COMMENTS")"
check "K1b called again: the released line" ready "$(released issue#41 bot-builder-opus-8)"
w8b="$(newwt bot-builder-opus-8)"; cleanup "$w8b"
check "K1b a third call adds nothing" "1 1" "$(grep -c '^issue#41 ' "$COMMENTS") $(jq -s '[.[]|select(.ref=="issue#41" and .result=="released")]|length' "$runs")"

# #292: the return added factory:ready but removing factory:building failed → the retry finishes the move: exactly one stage,
# one comment, one released line.
w8c="$(newwt bot-builder-opus-8c)"
jq -cn '{schema:"bot-run-log/1",station:"builder-opus",ref:"issue#42",result:"claimed",ws:"bot-builder-opus-8c",note:""}' >>"$runs"
jq --argjson e "$(item 42 factory:building builder:opus)" '. + [$e]' "$FIX" >"$FIX.t" && mv "$FIX.t" "$FIX"
(cd "$w8c" && FAIL_DELETE=1 bash "$tmp/repo/factory/bin/claim.sh" return "$w8c" >/dev/null 2>&1); rc=$?
check "K1c removing building fails: exits 1" 1 "$rc"
check "K1c removing building fails: both labels left" "factory:building factory:ready" "$(stage_of 42 | sort | xargs)"
cleanup "$w8c"; rc=$?
check "K1c retry: exits 0" 0 "$rc"
check "K1c retry: exactly one stage, ready" factory:ready "$(stage_of 42 | xargs)"
check "K1c retry: one comment, one released line" "1 1" "$(grep -c '^issue#42 ' "$COMMENTS") $(jq -s '[.[]|select(.ref=="issue#42" and .result=="released")]|length' "$runs")"

# #292 K2: a rework claim whose stage write fails → the claim fails, prints no work, the PR stays at factory:rework.
jq --argjson e "$(pr 22 factory:rework builder:sonnet)" '. + [$e]' "$FIX" >"$FIX.t" && mv "$FIX.t" "$FIX"
w9="$(newwt bot-builder-sonnet-9)"
out="$(cd "$w9" && REWORK="22 factory/8-z ddd" REWORK_ISSUE=8 FAIL_POST=1 factory/bin/claim.sh sonnet 2>/dev/null)"; rc=$?
check "K2b stage write fails: claim exits 1" 1 "$rc"
check "K2b stage write fails: no MODE printed" "" "$(grep '^MODE=' <<<"$out")"
check "K2b stage write fails: PR stays at rework" factory:rework "$(stage_of 22)"
check "K2b stage write fails: no claim logged" 0 "$(jq -s '[.[]|select(.ref=="pr#22" and .result=="claimed-rework")]|length' "$runs")"

# #292 K3: the run pushed a commit after its gate (and after opening the PR) → claim.sh return exits 3 and says to rerun
# the gate; once the gate status is on that head, it exits 0.
w10="$(newwt bot-builder-opus-10)"
jq -cn '{schema:"bot-run-log/1",station:"builder-opus",ref:"pr#23",result:"opened",ws:"bot-builder-opus-10",note:""}' >>"$runs"
echo "eee success" >>"$STATUSES"; echo "23 fff" >>"$HEADS"
export CHECK='[{"number":23,"headRefOid":"eee","labels":[]}]'
check "K3c opened on a green head: the checker selects it" 23 "$(bash "$tmp/repo/factory/bin/next-pr.sh" check 2>/dev/null)"
export CHECK='[{"number":23,"headRefOid":"fff","labels":[]}]' # a commit pushed after the gate, before the builder's cleanup
bash "$tmp/repo/factory/bin/next-pr.sh" check >/dev/null 2>&1; check "K3c pushed head without its gate: the checker selects nothing" 1 "$?"
out="$(cd "$w10" && bash "$tmp/repo/factory/bin/claim.sh" return "$w10" 2>&1)"; rc=$?
check "K3b head without gate: exits 3" 3 "$rc"
case "$out" in *"PR #23: head fff"*"run factory/bin/gate.sh"*) ok=yes ;; *) ok=no ;; esac; check "K3b says to rerun the gate" yes "$ok"
echo "fff success" >>"$STATUSES"
check "K3c its own gate green: the checker selects it" 23 "$(bash "$tmp/repo/factory/bin/next-pr.sh" check 2>/dev/null)"
cleanup "$w10"; rc=$?
check "K3b gate green on the head: exits 0" 0 "$rc"

# #292 part 3: a stopped run left its local branch (with an unpushed commit) in its kept worktree. The next claim moves the
# branch aside, step 2 then makes the branch, and the old commit stays reachable under the name the run log gives.
item 50 factory:ready design:ok size:small builder:sonnet | jq -s . >"$FIX" # alone: earlier cases leave builds in flight (FACTORY_WIP_PRS)
w11="$(newwt bot-builder-sonnet-11)"
(cd "$w11" && git switch -q --no-track -c factory/50-task-50 origin/main && git commit -q --allow-empty -m "stopped work")
old="$(git -C "$w11" rev-parse HEAD)"
w12="$(newwt bot-builder-sonnet-12)"
out="$(cd "$w12" && factory/bin/claim.sh sonnet 2>/dev/null)"
br="$(sed -n 's/^BRANCH=//p' <<<"$out")"
check "P3 claims issue 50" factory/50-task-50 "$br"
(cd "$w12" && git switch -q --no-track -c "$br" origin/main 2>/dev/null); rc=$?
check "P3 step 2 makes the branch" 0 "$rc"
kept="$(jq -rs '[.[]|select(.ref=="issue#50" and .result=="kept")][-1].note // ""' "$runs" | grep -oE 'factory/kept/50-[0-9TZ]+')"
check "P3 run log names the kept branch, which holds the old commit" "$old" "$(git -C "$tmp/repo" rev-parse -q --verify "refs/heads/$kept")"
case "$(jq -rs '[.[]|select(.ref=="issue#50" and .result=="kept")][-1].note' "$runs")" in *"held by $w11"*) ok=yes ;; *) ok=no ;; esac
check "P3 run log names the worktree holding it" yes "$ok"
check "P3 claim is still the last line for the issue" claimed "$(jq -rs '[.[]|select(.ref=="issue#50")][-1].result' "$runs")"

# #4: an earlier run pushed checkpoints on factory/51-old-title and stopped. The next claim continues from that branch, under
# its name (the title changed since), and step 2 starts from it, so the checkpoint commit is the work's base.
item 51 factory:ready design:ok size:small builder:sonnet | jq -s . >"$FIX"
git -C "$tmp/repo" push -q origin "$(git -C "$tmp/repo" commit-tree -p main -m checkpoint main^{tree})":refs/heads/factory/51-old-title
cp_sha="$(git -C "$tmp/repo" ls-remote origin refs/heads/factory/51-old-title | cut -f1)"
echo "factory/51-old-title" >>"$BRANCHES"
w13="$(newwt bot-builder-sonnet-13)"
out="$(cd "$w13" && factory/bin/claim.sh sonnet 2>/dev/null)"
check "P4 claims issue 51 on the pushed branch" "factory/51-old-title origin/factory/51-old-title" "$(sed -n 's/^BRANCH=//p' <<<"$out") $(sed -n 's/^BASE=//p' <<<"$out")"
(cd "$w13" && git fetch -q origin && git switch -q --no-track -c factory/51-old-title origin/factory/51-old-title 2>/dev/null); rc=$?
check "P4 step 2 starts from the checkpoint" "0 $cp_sha" "$rc $(git -C "$w13" rev-parse HEAD)"
check "P4 claim comment says it continues" 1 "$(grep -c '^issue#51 .*continues from the pushed branch' "$COMMENTS")"
check "P4 run log says resumed" "resumed factory/51-old-title" "$(jq -rs '[.[]|select(.ref=="issue#51")][-1].note' "$runs")"
check "P4 cleanup keeps the claim (a pushed branch is work)" factory:building "$(cleanup "$w13" >/dev/null; stage_of 51)"
item 52 factory:ready design:ok size:small builder:sonnet | jq -s . >"$FIX"
out="$(cd "$(newwt bot-builder-sonnet-14)" && factory/bin/claim.sh sonnet 2>/dev/null)"
check "P4 no pushed branch: a new branch from main" "factory/52-task-52 origin/main" "$(sed -n 's/^BRANCH=//p' <<<"$out") $(sed -n 's/^BASE=//p' <<<"$out")"

[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
echo "all ok"
