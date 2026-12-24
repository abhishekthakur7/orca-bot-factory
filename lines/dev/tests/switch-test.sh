#!/usr/bin/env bash
# Tests switch-lean.sh (lean flow, Task 6) with a fake gh: the dry run changes nothing; --apply creates the new labels,
# moves PRs at review/qa to check and PRs waiting on the owner to parked, adds size:small/large next to size:S/M, never adds
# design:ok, and writes the design batch for the owner.
# Run when switch-lean.sh changes: bash factory/tests/switch-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export FACTORY_LEDGER_DIRECT=1
src="$(cd "$(dirname "$0")/.." && pwd -P)"
export T; T="$(mktemp -d)" && [ -n "$T" ] && [ -d "$T" ] || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'rm -rf "$T"' EXIT
git init -q "$T/repo" && cp -R "$src" "$T/repo/factory" && cd "$T/repo" || { echo "setup failed: the throwaway repo" >&2; exit 2; }
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails+1)); fi; }
cat >"$T/prs.json" <<'J'
[{"number":429,"title":"Right-click menu","labels":[{"name":"factory:review"},{"name":"size:M"}]},
 {"number":420,"title":"Sounds","labels":[{"name":"factory:qa"},{"name":"size:S"}]},
 {"number":399,"title":"Leases","labels":[{"name":"factory:approved"},{"name":"size:M"}]},
 {"number":389,"title":"Listening","labels":[{"name":"factory:needs-human"},{"name":"size:M"}]}]
J
cat >"$T/issues.json" <<'J'
[{"number":300,"title":"Store page","labels":[{"name":"factory:ready"},{"name":"size:S"}],"milestone":{"title":"G1 · Store page"}},
 {"number":301,"title":"Gift box","labels":[{"name":"factory:design"},{"name":"size:M"}],"milestone":null},
 {"number":302,"title":"Old idea","labels":[{"name":"factory:idea"},{"name":"size:S"}],"milestone":null},
 {"number":303,"title":"Already sized","labels":[{"name":"factory:ready"},{"name":"size:S"},{"name":"size:chore"}],"milestone":null}]
J
gh() {
	echo "gh $*" >>"$T/calls.log"
	case "$1 ${2:-}" in
	"pr list") cat "$T/prs.json" ;;
	"issue list") cat "$T/issues.json" ;;
	"api graphql") case "$*" in *n=429*) echo 29 ;; *n=420*) echo 20 ;; *n=389*) echo 89 ;; esac ;;
	*) ;;
	esac
}
export -f gh
moved() { grep -c "issues/$1/labels -f labels\[\]=factory:$2\$" "$T/calls.log"; }
added() { grep -c "issues/$1/labels -f labels\[\]=$2\$" "$T/calls.log"; }

: >"$T/calls.log"; out="$(factory/bin/switch-lean.sh 2>&1)"; rc=$?
check dry_run_exit 0 "$rc"
check dry_run_changes_nothing 0 "$(grep -cE 'api -X|label create' "$T/calls.log")"
check dry_run_says_what 1 "$(grep -c 'would move PR #429 review → check' <<<"$out")"

: >"$T/calls.log"; factory/bin/switch-lean.sh --apply >/dev/null 2>&1; check apply_exit 0 $?
check creates_check_label 1 "$(grep -c 'label create factory:check' "$T/calls.log")"
check creates_size_labels 3 "$(grep -cE 'label create size:(chore|small|large) ' "$T/calls.log")"
check review_to_check "1 1" "$(moved 429 check) $(moved 29 check)"
check qa_to_check 1 "$(moved 420 check)"
check approved_stays 0 "$(grep -c 'issues/399/labels -f labels\[\]=factory:' "$T/calls.log")"
check needs_human_pr_parked "1 1" "$(moved 389 parked) $(moved 89 parked)"
check size_M_large "1 1" "$(added 429 size:large) $(added 301 size:large)"
check size_S_small "1 1" "$(added 420 size:small) $(added 300 size:small)"
check keeps_existing_new_size 0 "$(added 303 size:small)"
check never_design_ok 0 "$(grep -c 'labels\[\]=design:ok' "$T/calls.log")"
b="$(git rev-parse --git-common-dir)/factory/switch/design-batch.md"
check batch_lists_ready_and_design "1 1 0" "$(grep -c '#300 .*small.*G1 · Store page' "$b") $(grep -c '#301 .*large' "$b") $(grep -c '#302' "$b")"

[ "$fails" -eq 0 ] && echo "switch-test: all ok" || { echo "switch-test: $fails failed"; exit 1; }
