#!/usr/bin/env bash
# Tests the lean-flow queue (lean flow, Task 2) with a fake gh: only approved designs (design:ok) with a size are claimed,
# the lane comes from the size, at most FACTORY_WIP_PRS PRs are in flight, and a blocked issue writes no skipped line.
# Run when ready_issues, size_of, has-work.sh or claim.sh change: bash factory/tests/size-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export FACTORY_LEDGER_DIRECT=1
src="$(cd "$(dirname "$0")/.." && pwd -P)"
export T; T="$(mktemp -d)" && [ -n "$T" ] && [ -d "$T" ] || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'rm -rf "$T"' EXIT
git init -q "$T/repo" && cp -R "$src" "$T/repo/factory" && cd "$T/repo" || { echo "setup failed: the throwaway repo" >&2; exit 2; }
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails+1)); fi; }

# Issues: 20 approved small, 21 small without design:ok, 22 approved without a size, 23 approved large,
# 24 approved chore that depends on open #30, 30 open (no labels that matter).
cat >"$T/issues.json" <<'J'
[
 {"number":20,"labels":[{"name":"factory:ready"},{"name":"design:ok"},{"name":"size:small"}],"milestone":null},
 {"number":21,"labels":[{"name":"factory:ready"},{"name":"size:small"}],"milestone":null},
 {"number":22,"labels":[{"name":"factory:ready"},{"name":"design:ok"}],"milestone":null},
 {"number":23,"labels":[{"name":"factory:ready"},{"name":"design:ok"},{"name":"size:large"}],"milestone":null},
 {"number":24,"labels":[{"name":"factory:ready"},{"name":"design:ok"},{"name":"size:chore"}],"milestone":null}
]
J
echo '[]' >"$T/prs.json"
# Fake gh: issue/pr lists from the JSON files above (filtered by every --label given), bodies, states, labels of one issue.
cat >"$T/gh" <<'EOF'
#!/bin/bash
echo "$*" >>"$T/gh.log"
args=("$@"); q="."; labels=()
for ((i=0; i<${#args[@]}; i++)); do
	case "${args[i]}" in --jq) q="${args[i+1]}" ;; --label) labels+=("${args[i+1]}") ;; esac
done
filter() { local f; f="$(cat)"; for l in "${labels[@]}"; do f="$(jq --arg l "$l" '[.[]|select(any(.labels[];.name==$l))]' <<<"$f")"; done; jq -r "$q" <<<"$f"; }
case "$1 $2" in
"issue list") filter <"$T/issues.json" ;;
"pr list") filter <"$T/prs.json" ;;
"issue view")
	case "$*" in
	*"--json body"*) [ "$3" = 24 ] && echo 'Depends on: #30' || echo 'No dependency' ;;
	*"--json state"*) [ "$3" = 30 ] && echo OPEN || echo CLOSED ;;
	*"--json labels"*) jq --argjson n "$3" '.[]|select(.number==$n)' "$T/issues.json" | jq -r "$q" ;;
	*"--json title"*) echo "Issue $3" ;;
	esac ;;
"api repos/"*) echo 0 ;;
*) exit 0 ;;
esac
EOF
chmod +x "$T/gh"
# A function, not a PATH entry: lib.sh puts Homebrew first in PATH, which would reach the real gh.
gh() { "$T/gh" "$@"; }; export -f gh

# size_of_reads_label: the size label of an issue, without its prefix; nothing when it has none.
check size_of_reads_label "small" "$(bash -c '. factory/bin/lib.sh; size_of issue 20')"
check size_of_none "" "$(bash -c '. factory/bin/lib.sh; size_of issue 22')"

# ready_needs_design_ok / ready_needs_size: only approved designs with a size are listed; the lane comes from the size.
sonnet="$(bash -c '. factory/bin/lib.sh; ready_issues sonnet' | paste -sd' ' -)"
opus="$(bash -c '. factory/bin/lib.sh; ready_issues opus' | paste -sd' ' -)"
case " $sonnet " in *" 21 "*) check ready_needs_design_ok "no 21" "21 listed" ;; *) check ready_needs_design_ok "no 21" "no 21" ;; esac
case " $sonnet $opus " in *" 22 "*) check ready_needs_size "no 22" "22 listed" ;; *) check ready_needs_size "no 22" "no 22" ;; esac
check lane_small_chore_sonnet "20 24" "$sonnet"
check lane_large_opus "23" "$opus"

# wip_prs_full: 3 open PRs at a factory stage other than approved fill every slot; approved and parked PRs do not count.
cat >"$T/prs.json" <<'J'
[
 {"number":40,"labels":[{"name":"factory:building"}]},
 {"number":41,"labels":[{"name":"factory:review"}]},
 {"number":42,"labels":[{"name":"factory:approved"}]},
 {"number":43,"labels":[{"name":"factory:parked"}]},
 {"number":44,"labels":[{"name":"dependencies"}]}
]
J
factory/bin/has-work.sh sonnet >/dev/null 2>&1; check wip_prs_room 0 $?
jq '. + [{"number":45,"labels":[{"name":"factory:check"}]}]' "$T/prs.json" >"$T/p" && mv "$T/p" "$T/prs.json"
factory/bin/has-work.sh sonnet >/dev/null 2>&1; check wip_prs_full 1 $?
CLAIM_LOCKED=1 factory/bin/claim.sh sonnet >/dev/null 2>&1; check claim_wip_prs_full 1 $?
# wip_counts_new_builds: a build that has no PR yet (issue at factory:building) takes a slot too; an issue at building
# whose PR is open (a rework) is counted once, by its PR.
cp "$T/issues.json" "$T/issues.keep"
cat >"$T/prs.json" <<'J'
[{"number":41,"headRefName":"factory/31-a","labels":[{"name":"factory:check"}]},
 {"number":46,"headRefName":"factory/51-b","labels":[{"name":"factory:rework"}]}]
J
cat >"$T/issues.json" <<'J'
[{"number":51,"labels":[{"name":"factory:building"}],"milestone":null},
 {"number":20,"labels":[{"name":"factory:ready"},{"name":"design:ok"},{"name":"size:small"}],"milestone":null}]
J
factory/bin/has-work.sh sonnet >/dev/null 2>&1; check wip_rework_counted_once 0 $?
jq '. + [{"number":50,"labels":[{"name":"factory:building"}],"milestone":null}]' "$T/issues.json" >"$T/i" && mv "$T/i" "$T/issues.json"
factory/bin/has-work.sh sonnet >/dev/null 2>&1; check wip_counts_new_builds 1 $?
mv "$T/issues.keep" "$T/issues.json"; echo '[]' >"$T/prs.json"
# fresh_dispatch: a build lease dispatched within the claim window takes a slot (its run has not claimed yet); an old one does not.
N=.git/factory/nhip; mkdir -p "$N"
cat >"$T/prs.json" <<'J'
[{"number":41,"labels":[{"name":"factory:check"}]},{"number":42,"labels":[{"name":"factory:check"}]}]
J
factory/bin/has-work.sh sonnet >/dev/null 2>&1; check fresh_none_one_slot_free 0 $?
echo "{\"at\":$(($(date +%s) - 60))}" >"$N/build-opus.lease"
factory/bin/has-work.sh sonnet >/dev/null 2>&1; check fresh_dispatch_takes_last_slot 1 $?
echo "{\"at\":$(($(date +%s) - 3600))}" >"$N/build-opus.lease"
factory/bin/has-work.sh sonnet >/dev/null 2>&1; check old_lease_already_counted_by_board 0 $?
# fresh_rework: one rework PR sends one lane; the second lane sees the first one's fresh lease.
echo '[{"number":47,"labels":[{"name":"factory:rework"},{"name":"builder:opus"}]}]' >"$T/prs.json"
cp "$T/issues.json" "$T/issues.keep"; echo '[]' >"$T/issues.json" # no new issue to claim: only the rework is work
rm -f "$N"/*.lease
factory/bin/has-work.sh opus >/dev/null 2>&1; check rework_first_lane 0 $?
echo "{\"at\":$(($(date +%s) - 30))}" >"$N/build-opus.lease"
factory/bin/has-work.sh opus >/dev/null 2>&1; check rework_second_lane_waits 1 $?
rm -f "$N"/*.lease; echo '[]' >"$T/prs.json"; mv "$T/issues.keep" "$T/issues.json"

# claim_one_lock: every lane claims under one lock, so the PR cap is checked atomically across lanes.
lockf -k .git/factory/claim.lock sleep 3 & sleep 0.5
FACTORY_CLAIM_LOCK_WAIT=0 factory/bin/claim.sh opus >/dev/null 2>&1; check claim_one_lock 75 $?
wait

# no_skipped_deps_lines: an issue waiting on an open dependency is passed over without a run-log line.
jq '[.[]|select(.number==24)]' "$T/issues.json" >"$T/i" && mv "$T/i" "$T/issues.json"
CLAIM_LOCKED=1 factory/bin/claim.sh sonnet >/dev/null 2>&1
check no_skipped_deps_lines 0 "$(grep -rhs 'skipped-deps' .git/factory | wc -l | tr -d ' ')"

# claim_sets_lane: a claimed issue carries the builder label of its lane, so a rework of its PR comes back to the same lane.
cat >"$T/issues.json" <<'J'
[{"number":23,"labels":[{"name":"factory:ready"},{"name":"design:ok"},{"name":"size:large"}],"milestone":null}]
J
: >"$T/gh.log"
CLAIM_LOCKED=1 factory/bin/claim.sh opus >"$T/claim.out" 2>&1
check claim_picks_large "ISSUE=23" "$(grep '^ISSUE=' "$T/claim.out")"
check claim_sets_lane yes "$(grep -q 'issue edit 23 .*--add-label builder:opus' "$T/gh.log" && echo yes || echo no)"

[ "$fails" -eq 0 ] && echo "size-test: all ok" || { echo "size-test: $fails failed"; exit 1; }
