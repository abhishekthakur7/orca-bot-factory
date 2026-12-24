#!/usr/bin/env bash
# Tests still-mine.sh and verdict.sh's stage guard with a fake gh, on a copy of factory/ in a temp repo.
# Run when either changes: bash factory/tests/still-mine-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export FACTORY_LEDGER_DIRECT=1 # test this copy of factory/bin, not origin/main (ledger.sh, #195)
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'rm -rf "$tmp"' EXIT
git init -q "$tmp/repo" && cp -R "$src" "$tmp/repo/factory" || { echo "setup failed: the throwaway repo" >&2; exit 2; }
bin="$tmp/repo/factory/bin"; runs="$tmp/repo/.git/factory/runs.jsonl"
export LABELS="$tmp/labels"   # the fake PR's labels, one per line
export COMMENTS="$tmp/comments"   # the fake PR's comments, appended
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails+1)); fi; }
# The fake gh keeps PR #7's labels in $LABELS (no linked issue, no comments); lib's --jq runs on real JSON, so fake the right shape.
export SHA=0123456789abcdef0123456789abcdef01234567
gh() { [ -z "${GH_FAIL:-}" ] || { echo "HTTP 401: Bad credentials" >&2; return 1; }
	local a=("$@") q="" l; while [ $# -gt 0 ]; do [ "$1" = --jq ] && q="$2"; shift; done; set -- "${a[@]}"
	case "$*" in
	"api repos/acme/app/issues/7/labels "*) jq -R '{name:.}' "$LABELS" | jq -s . | jq -r "$q" ;;
	"api -X POST repos/acme/app/issues/7/labels "*) for l in "$@"; do case "$l" in "labels[]="*) grep -qxF "${l#labels[]=}" "$LABELS" || echo "${l#labels[]=}" >>"$LABELS" ;; esac; done ;;
	"api -X DELETE repos/acme/app/issues/7/labels/"*) l="$(sed 's/%3A/:/g' <<<"${4##*/}")"
		grep -qxF "$l" "$LABELS" || return 1; grep -vxF "$l" "$LABELS" >"$LABELS.n"; mv "$LABELS.n" "$LABELS" ;;
	"pr view 7 "*) jq -R '{name:.}' "$LABELS" | jq -s --arg sha "$SHA" '{state:"OPEN",labels:.,headRefOid:$sha,comments:[]}' | jq -r "$q" ;;
	"pr comment 7 "*) printf '%s\n' "$@" >>"$COMMENTS" ;;
	"api graphql "*) ;;
	"api repos/acme/app/pulls/7/files "*) echo '[]' | jq -r "$q" ;;   # touches no protected path
	"api repos/acme/app/issues/7 "*) jq -R '{name:.}' "$LABELS" | jq -s --arg k "${KIND:-issue}" '{labels:.} + (if $k == "pr" then {pull_request:{}} else {} end)' | jq -r "$q" ;;
	"api --paginate repos/acme/app/issues/7/events?per_page=100 "*) jq -r "$q" "$EVENTS" ;;
	*) echo "fake gh: unknown '$*'" >&2; return 1 ;;
	esac; }
export -f gh
setlabels() { printf '%s\n' "$@" >"$LABELS"; }
mkdir -p "$(dirname "$runs")"; : >"$runs"

# K1: still at the stage → exit 0, silent, no log.
setlabels factory:review size:S
out="$("$bin/still-mine.sh" 7 review review 2>&1)"; check "K1 still in review: exits 0" 0 "$?"
check "K1 silent" "" "$out"; check "K1 no log" 0 "$(wc -l <"$runs" | tr -d ' ')"

# K2: moved to another stage → non-zero exit and a stale log "before a heavy step".
setlabels factory:qa size:S
out="$("$bin/still-mine.sh" 7 review review 2>&1)"; check "K2 moved to qa: exits 1" 1 "$?"
check "K2 logs stale before a heavy step" 1 "$(jq -s '[.[]|select(.result=="stale" and .station=="review" and .ref=="pr#7" and (.note|contains("before a heavy step")))]|length' "$runs")"
case "$out" in *"no longer review"*) ok=yes ;; *) ok=no ;; esac; check "K2 prints why" yes "$ok"

# K4: no factory:* label → non-zero exit, reason "no stage".
setlabels size:S
out="$("$bin/still-mine.sh" 7 qa qa 2>&1)"; check "K4 no stage: exits 1" 1 "$?"
case "$out" in *"no stage"*) ok=yes ;; *) ok=no ;; esac; check "K4 reason no stage" yes "$ok"

# K6 (#159): QA keeps a PR waiting for the mouse loan (as PR #80 was); other needs-human PRs and review/rework PRs are still refused.
: >"$runs"
setlabels factory:needs-human qa:needs-mouse qa:mouse-ok size:M
"$bin/still-mine.sh" 7 qa qa >/dev/null 2>&1; check "K6 needs-human + needs-mouse + mouse-ok: exits 0" 0 "$?"
check "K6 no stale log" 0 "$(wc -l <"$runs" | tr -d ' ')"
setlabels factory:needs-human qa:needs-mouse size:M
"$bin/still-mine.sh" 7 qa qa >/dev/null 2>&1; check "K6 needs-human without mouse-ok: exits 1" 1 "$?"
setlabels factory:needs-human qa:mouse-ok size:M
"$bin/still-mine.sh" 7 qa qa >/dev/null 2>&1; check "K6 needs-human for another reason: exits 1" 1 "$?"
setlabels factory:review qa:mouse-ok qa:needs-mouse
"$bin/still-mine.sh" 7 qa qa >/dev/null 2>&1; check "K6 review + mouse-ok: exits 1" 1 "$?"
setlabels factory:rework qa:mouse-ok
"$bin/still-mine.sh" 7 qa qa >/dev/null 2>&1; check "K6 rework + mouse-ok: exits 1" 1 "$?"
# K6b: after mouse.sh claim spent qa:mouse-ok, QA keeps the PR until its verdict, also after mouse.sh release (PLAYBOOK §QA 3a order).
mouse="$bin/mouse.sh"; lock="$tmp/repo/.git/factory/mouse.lock"
k6b() { # name release(yes|no) verdict
	: >"$runs"; setlabels factory:needs-human qa:needs-mouse qa:mouse-ok size:M
	"$mouse" claim 7 >/dev/null 2>&1; check "K6b $1: claim" 0 "$?"
	[ "$2" = no ] || "$mouse" release 7 >/dev/null 2>&1
	"$bin/still-mine.sh" 7 qa qa >/dev/null 2>&1; check "K6b $1: still-mine exits 0" 0 "$?"
	"$bin/verdict.sh" 7 qa "$3" /dev/null "$SHA" >/dev/null 2>&1; check "K6b $1: verdict $3 written" 0 "$?"
	check "K6b $1: no stale log" 0 "$(jq -s '[.[]|select(.result=="stale")]|length' "$runs")"
	check "K6b $1: lock free" free "$("$mouse" status)"
}
k6b "lock held at verdict" no pass
check "K6b lock held at verdict: approved" "factory:approved" "$(grep -x 'factory:[a-z-]*' "$LABELS")"
k6b "released before verdict" yes pass
k6b "released, needs-mouse" yes needs-mouse
check "K6b needs-mouse: back in needs-human + qa:needs-mouse" "factory:needs-human qa:needs-mouse" "$(grep -xE 'factory:[a-z-]*|qa:needs-mouse' "$LABELS" | sort | xargs)"
# The verdict ended the loan: the PR waiting again in needs-human + qa:needs-mouse is refused by both guards.
"$bin/still-mine.sh" 7 qa qa >/dev/null 2>&1; check "K6b after the verdict: still-mine exits 1" 1 "$?"
out="$("$bin/verdict.sh" 7 qa pass /dev/null "$SHA" 2>&1)"; case "$out" in *"another run already finished"*) ok=yes ;; *) ok=no ;; esac; check "K6b after the verdict: second verdict refused" yes "$ok"
# Another PR's loan does not count for this one.
setlabels factory:needs-human qa:needs-mouse size:M; mkdir -p "$lock"; echo "pr#8 now" >"$lock/owner"; : >"$tmp/repo/.git/factory/qa/mouse-used-8"
"$bin/still-mine.sh" 7 qa qa >/dev/null 2>&1; check "K6b another PR's loan: still-mine exits 1" 1 "$?"
out="$("$bin/verdict.sh" 7 qa pass /dev/null "$SHA" 2>&1)"; case "$out" in *"another run already finished"*) ok=yes ;; *) ok=no ;; esac; check "K6b another PR's loan: verdict refused" yes "$ok"
rm -rf "$lock"
: >"$runs"

# K4 (#265): HEAD moved during a mouse-loan run. No verdict; the PR is told the loan was used; the mouse and the loan's mark are freed.
: >"$COMMENTS"; setlabels factory:needs-human qa:needs-mouse qa:mouse-ok size:M
"$mouse" claim 7 >/dev/null 2>&1; check "K4 claim" 0 "$?"
"$bin/verdict.sh" 7 qa pass /dev/null "${SHA%?}f" >/dev/null 2>&1; check "K4 stale-sha: no verdict" 1 "$?"
case "$(cat "$COMMENTS")" in *"no verdict was written and the loan is used up"*) ok=yes ;; *) ok=no ;; esac; check "K4 the PR says the loan was used" yes "$ok"
case "$(cat "$COMMENTS")" in *"factory:qa:"*) ok=yes ;; *) ok=no ;; esac; check "K4 no verdict comment" no "$ok"
check "K4 lock free" free "$("$mouse" status)"
check "K4 loan mark gone" no "$([ -f "$tmp/repo/.git/factory/qa/mouse-used-7" ] && echo yes || echo no)"
check "K4 still waiting for a new loan" "factory:needs-human qa:needs-mouse" "$(grep -xE 'factory:[a-z-]*|qa:[a-z-]*' "$LABELS" | sort | xargs)"
# Without a loan, a stale-sha QA verdict posts nothing.
: >"$COMMENTS"; setlabels factory:qa size:M
"$bin/verdict.sh" 7 qa pass /dev/null "${SHA%?}f" >/dev/null 2>&1; check "K4 no loan: no verdict" 1 "$?"
check "K4 no loan: no comment" 0 "$(wc -l <"$COMMENTS" | tr -d ' ')"
: >"$runs"

# K3: verdict.sh still refuses when the PR left the stage, with its message and log line.
setlabels factory:qa
: >"$runs"
out="$("$bin/verdict.sh" 7 review pass 2>&1)"; check "K3 verdict refuses" 1 "$?"
case "$out" in *"PR #7 is at 'qa', no longer review: another run already finished it. No verdict written; stopping this run."*) ok=yes ;; *) ok=no ;; esac
check "K3 message" yes "$ok"
check "K3 stale log" "PR is at 'qa', no longer review" "$(jq -s -r '.[0]|select(.result=="stale")|.note' "$runs")"

# K5: labels unreadable (gh fails) → exit 2, report "could not read the stage", no stale log.
: >"$runs"
out="$(GH_FAIL=1 "$bin/still-mine.sh" 7 review review 2>&1)"; check "K5 gh fails: exits 2" 2 "$?"
case "$out" in *"could not read the stage"*) ok=yes ;; *) ok=no ;; esac; check "K5 reports could not read the stage" yes "$ok"
check "K5 no log" 0 "$(wc -l <"$runs" | tr -d ' ')"

# Builder (#267): still-mine.sh <n> building builder-<lane>, from the run's own worktree (#292), made here like a run's
# worktree before its claim; $EVENTS holds the item's events, a claim being a "labeled factory:building" event.
export EVENTS="$tmp/events"
git -C "$tmp/repo" add -A && git -C "$tmp/repo" -c user.email=t@t -c user.name=t commit -qm base
git -C "$tmp/repo" worktree add -q --detach "$tmp/repo-wt/bot-builder-opus-1" && git -C "$tmp/repo" worktree add -q --detach "$tmp/repo-wt/bot-review-1"
export FACTORY_REPO_ROOT="$tmp/repo-wt/bot-builder-opus-1"
# claims <offset>…: one event per offset from now (date -v), in order; a "u" prefix (u-10S) makes it the label's removal.
claims() { local t e; for t in "$@"; do e=labeled; [ "${t#u}" = "$t" ] || { e=unlabeled; t="${t#u}"; }
	echo "$e $(date -u -v"$t" +%Y-%m-%dT%H:%M:%SZ)"; done | jq -R 'split(" ") | {event:.[0],label:{name:"factory:building"},created_at:.[1]}' | jq -s . >"$EVENTS"; }
# fresh [ws…]: an empty run log but for the claims of #7 (issue and rework PR) that claim.sh logs from each run's worktree.
fresh() { local r w; : >"$runs"; for w in "${@:-bot-builder-opus-1}"; do for r in issue#7 pr#7; do
	jq -cn --arg r "$r" --arg w "$w" '{schema:"bot-run-log/1",station:"builder-opus",ref:$r,result:"claimed",ws:$w,note:""}' >>"$runs"; done; done; }
logged() { jq -s '[.[]|select(.result!="claimed")]|length' "$runs"; }
stale_ref() { jq -s -r '[.[]|select(.result=="stale" and .station=="builder-opus")][-1].ref // empty' "$runs"; }
# B3: the item is at building and the only claim since the worktree was made is this run's → exit 0, silent, no log.
fresh; setlabels factory:building builder:opus; claims -2H +0S
out="$("$bin/still-mine.sh" 7 building builder-opus 2>&1)"; check "B3 still its claim: exits 0" 0 "$?"
check "B3 silent" "" "$out"; check "B3 no log" 0 "$(logged)"
# B1: returned and claimed again by another run while this one was paused → exit 1, why printed and logged.
claims -2H +0S +1S
out="$("$bin/still-mine.sh" 7 building builder-opus 2>&1)"; check "B1 claimed again: exits 1" 1 "$?"
case "$out" in *"claimed again by another run"*"push nothing, change no label"*) ok=yes ;; *) ok=no ;; esac; check "B1 prints why" yes "$ok"
check "B1 stale log on issue#7" "issue#7" "$(stale_ref)"
# B2: returned and waiting unclaimed → exit 1; the run does not take it back.
fresh; setlabels factory:ready builder:opus; claims +0S
out="$("$bin/still-mine.sh" 7 building builder-opus 2>&1)"; check "B2 returned, unclaimed: exits 1" 1 "$?"
case "$out" in *"claim was returned: it is at 'ready'"*) ok=yes ;; *) ok=no ;; esac; check "B2 prints why" yes "$ok"
check "B2 stale log" "issue#7" "$(stale_ref)"
check "B2 labels unchanged" "factory:ready builder:opus" "$(xargs <"$LABELS")"
# B4: the same for a rework claim on a PR.
fresh; setlabels factory:building builder:opus; claims -5H +0S
KIND=pr "$bin/still-mine.sh" 7 building builder-opus >/dev/null 2>&1; check "B4 rework PR still its claim: exits 0" 0 "$?"
setlabels factory:rework builder:opus
KIND=pr "$bin/still-mine.sh" 7 building builder-opus >/dev/null 2>&1; check "B4 rework PR returned: exits 1" 1 "$?"
check "B4 stale log on pr#7" "pr#7" "$(stale_ref)"
setlabels factory:building builder:opus; claims +0S +1S
KIND=pr "$bin/still-mine.sh" 7 building builder-opus >/dev/null 2>&1; check "B4 rework PR claimed again: exits 1" 1 "$?"
# B5: at building, but no claim since the worktree was made (only an older one) → exit 1, never taken as its own.
claims -3H
out="$("$bin/still-mine.sh" 7 building builder-opus 2>&1)"; check "B5 no claim of this run: exits 1" 1 "$?"
case "$out" in *"no claim by this run"*) ok=yes ;; *) ok=no ;; esac; check "B5 prints why" yes "$ok"
# B7: a previous run's claim added and given back within the minute before this worktree was made (#268 cleanup, then the
# next tick), then this run's claim → still its own (exit 0, no log), for an issue and a rework PR. Returned after the worktree
# was made and claimed again → another run's claim (exit 1).
fresh; setlabels factory:building builder:opus; claims -20S u-10S +1S
"$bin/still-mine.sh" 7 building builder-opus >/dev/null 2>&1; check "B7 quick handoff, issue: exits 0" 0 "$?"
KIND=pr "$bin/still-mine.sh" 7 building builder-opus >/dev/null 2>&1; check "B7 quick handoff, PR: exits 0" 0 "$?"
check "B7 no log" 0 "$(logged)"
claims -20S u-10S +1S u+2S +3S
"$bin/still-mine.sh" 7 building builder-opus >/dev/null 2>&1; check "B7 then returned and claimed again: exits 1" 1 "$?"
# B6: gh fails → exit 2, no stale log.
fresh
GH_FAIL=1 "$bin/still-mine.sh" 7 building builder-opus >/dev/null 2>&1; check "B6 gh fails: exits 2" 2 "$?"
check "B6 no log" 0 "$(logged)"

# #292 part 2. R1: started from the main checkout on an item with earlier rounds (two past claims, like PR #252) → exit 3,
# says where to start it, counts no claim and logs nothing.
fresh; setlabels factory:building builder:opus; claims -5H u-4H -3H u-2H +0S
out="$(FACTORY_REPO_ROOT="$tmp/repo" "$bin/still-mine.sh" 7 building builder-opus 2>&1)"; check "R1 main checkout: exits 3" 3 "$?"
case "$out" in *"must be started from this run's worktree"*) ok=yes ;; *) ok=no ;; esac; check "R1 says where to start it" yes "$ok"
case "$out" in *"claimed again"*) ok=no ;; *) ok=yes ;; esac; check "R1 does not say claimed again" yes "$ok"
check "R1 no log" 0 "$(logged)"
# R2: another station's worktree is not this run's either → exit 3.
FACTORY_REPO_ROOT="$tmp/repo-wt/bot-review-1" "$bin/still-mine.sh" 7 building builder-opus >/dev/null 2>&1; check "R2 other station's worktree: exits 3" 3 "$?"
# R3: from its own worktree, the same item with earlier rounds → still mine.
"$bin/still-mine.sh" 7 building builder-opus >/dev/null 2>&1; check "R3 own worktree, earlier rounds: exits 0" 0 "$?"
# R4: a second live worktree of the same lane that never claimed #7 → exit 3 (not 0 from the label count), nothing logged.
git -C "$tmp/repo" worktree add -q --detach "$tmp/repo-wt/bot-builder-opus-2"
fresh; setlabels factory:building builder:opus; claims -5H +0S
out="$(FACTORY_REPO_ROOT="$tmp/repo-wt/bot-builder-opus-2" "$bin/still-mine.sh" 7 building builder-opus 2>&1)"; check "R4 same lane, no claim of its own: exits 3" 3 "$?"
case "$out" in *"holds no claim of issue #7"*) ok=yes ;; *) ok=no ;; esac; check "R4 says it holds no claim" yes "$ok"
check "R4 no log" 0 "$(logged)"
"$bin/still-mine.sh" 7 building builder-opus >/dev/null 2>&1; check "R4 the claiming worktree: exits 0" 0 "$?"
# R5: both live worktrees claimed #7 and the second claim is the last (one factory:building event, the label was already on)
# → the first run is stale, the second still owns it.
fresh bot-builder-opus-1 bot-builder-opus-2; claims +0S
out="$("$bin/still-mine.sh" 7 building builder-opus 2>&1)"; check "R5 earlier claimer: exits 1" 1 "$?"
case "$out" in *"claimed again by another run (bot-builder-opus-2)"*) ok=yes ;; *) ok=no ;; esac; check "R5 names the other run" yes "$ok"
FACTORY_REPO_ROOT="$tmp/repo-wt/bot-builder-opus-2" "$bin/still-mine.sh" 7 building builder-opus >/dev/null 2>&1; check "R5 last claimer: exits 0" 0 "$?"

[ "$fails" -eq 0 ] && echo "PASS" || { echo "$fails failed"; exit 1; }
