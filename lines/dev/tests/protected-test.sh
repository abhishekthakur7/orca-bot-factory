#!/usr/bin/env bash
# Tests protected paths (config.sh FACTORY_PROTECTED_PATHS) with a fake gh: a PR touching one never reaches approved by bots
# alone. open-pr.sh sends such a chore to check instead of approved; a pass from verdict.sh parks it for the owner with a comment.
# A PR whose file list cannot be read counts as protected (fail closed); a PR touching none is approved as before.
# Run when open-pr.sh, verdict.sh or protected_files in lib.sh change: bash factory/tests/protected-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export FACTORY_LEDGER_DIRECT=1
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'rm -rf "$tmp"' EXIT
git init -q "$tmp/repo" && cp -R "$src" "$tmp/repo/factory"
git -C "$tmp/repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m base
git -C "$tmp/repo" checkout -q -b factory/9-thing
bin="$tmp/repo/factory/bin"
export LOG="$tmp/calls.log" HEAD_FILE="$tmp/head" PR_LABELS="$tmp/prlabels" ISSUE_LABELS="$tmp/issuelabels" COMMENTS_FILE="$tmp/comments" \
	FILES_FILE="$tmp/files" FILES_FAIL="$tmp/files-fail"
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails+1)); fi; }
A="$(printf 'a%.0s' {1..40})"

# Fake gh: one PR (#7) closing one issue (#9); the PR's changed files come from FILES_FILE ("new" or "new<TAB>old" per line).
gh() {
	echo "$*" >>"$LOG"
	local q="." body="" a prev=""
	for a in "$@"; do case "$prev" in --jq) q="$a" ;; --body) body="$a" ;; esac; prev="$a"; done
	labels_json() { jq -R '{name:.}' "$1" | jq -s .; }
	case "$1 ${2:-}" in
	"pr list") echo 7 ;;
	"pr view") jq -n --arg h "$(cat "$HEAD_FILE")" --slurpfile c "$COMMENTS_FILE" --argjson l "$(labels_json "$PR_LABELS")" \
		'{headRefOid:$h, comments:$c, labels:$l}' | jq -r "$q" ;;
	"pr comment") jq -Rsc '{body:.}' <<<"$body" >>"$COMMENTS_FILE" ;;
	"issue view") jq -n --argjson l "$(labels_json "$ISSUE_LABELS")" '{labels:$l, title:"Thing"}' | jq -r "$q" ;;
	"api graphql") echo 9 ;;
	"api repos/"*) case "$*" in
		*statuses*) echo success ;;
		*/pulls/7/files*) [ ! -f "$FILES_FAIL" ] || return 1
			jq -R 'split("\t") | {filename:.[0]} + (if .[1] then {previous_filename:.[1]} else {} end)' "$FILES_FILE" | jq -s . | jq -r "$q" ;;
		*/issues/7/labels*) labels_json "$PR_LABELS" | jq -r "$q" ;;
		*/issues/9/labels*) labels_json "$ISSUE_LABELS" | jq -r "$q" ;;
		esac ;;
	*) ;;
	esac
}
export -f gh
reset() { : >"$LOG"; : >"$COMMENTS_FILE"; rm -f "$FILES_FAIL"; echo "$A" >"$HEAD_FILE"; printf '%s\n' "$1" >"$PR_LABELS"; printf '%s\n' "$2" >"$ISSUE_LABELS"; printf '%b\n' "$3" >"$FILES_FILE"; }
moved_to() { grep -c "issues/7/labels -f labels\[\]=factory:$1\$" "$LOG"; }
openpr() { (cd "$tmp/repo" && "$bin/open-pr.sh" 9 >/dev/null 2>&1); }
comment_has() { jq -r .body "$COMMENTS_FILE" | grep -cF -- "$1"; }

# config_lists_paths: the list holds at least the factory, the verify script, the GitHub settings and the files every agent run obeys.
( . "$src/config.sh"; for p in factory/ tools/dev/verify.sh .github/ AGENTS.md CLAUDE.md .claude/ .codex/ .cursor/ .cursorrules .agents/ .vscode/ .mcp.json; do case " $FACTORY_PROTECTED_PATHS " in *" $p "*) ;; *) exit 1 ;; esac; done )
check config_lists_paths 0 "$?"

# chore_plain_approved: a chore touching nothing protected still goes straight to approved.
reset factory:building $'size:chore\nfactory:building' 'docs/notes.md'; openpr
check chore_plain_approved "1 0" "$(moved_to approved) $(moved_to check)"
# chore_protected_to_check: a chore that edits the factory goes to check, never straight to approved.
reset factory:building $'size:chore\nfactory:building' 'docs/notes.md\nfactory/bin/gate.sh'; openpr
check chore_protected_to_check "0 1" "$(moved_to approved) $(moved_to check)"
# chore_unreadable_to_check: a file list that cannot be read counts as protected.
reset factory:building $'size:chore\nfactory:building' ''; touch "$FILES_FAIL"; openpr
check chore_unreadable_to_check "0 1" "$(moved_to approved) $(moved_to check)"

# pass_plain_approved: a check pass on a PR touching nothing protected approves it, as before.
reset factory:check size:small 'src/main.rs'
"$bin/verdict.sh" 7 check pass "" "$A" >/dev/null 2>&1; check pass_plain_approved "0 1 0" "$? $(moved_to approved) $(moved_to parked)"
# pass_protected_parks: each protected path parks the PR on pass (verify.sh, .github/, factory/, Cursor's hooks and rules), with the owner's comment.
# A name a Mac's disk treats as the same file parks the PR too: another letter case (.Cursor/hooks.json, claude.md), a look-alike
# letter (.curſor/, long s) or an invisible one (.cur​sor/); and so does a file named as a protected folder (a symlink .cursor).
for f in tools/dev/verify.sh .github/workflows/ci.yml factory/PLAYBOOK.md .cursor/hooks.json .cursorrules .agents/skills/x/SKILL.md \
	.vscode/tasks.json .Cursor/hooks.json .CLAUDE/settings.json claude.md Factory/bin/gate.sh .curſor/hooks.json .cur​sor/hooks.json \
	.cursor .claude factory; do
	reset factory:check size:large "src/main.rs\n$f"
	out="$("$bin/verdict.sh" 7 check pass "" "$A" 2>&1)"
	check "pass_protected_parks $f" "0 1 0" "$? $(moved_to parked) $(moved_to approved)"
	check "pass_protected_names_file $f" 1 "$(comment_has "\`$f\`")"
	check "pass_protected_tells_owner $f" 1 "$(comment_has "stage.sh pr 7 approved")"
	check "pass_protected_keeps_pass_mark $f" 1 "$(jq -r .body "$COMMENTS_FILE" | grep -c "^<!-- factory:check:pass sha=$A -->")"
	check "pass_protected_says_so $f" 1 "$(grep -c 'VERDICT=parked:protected' <<<"$out")"
done
# near_names_approved: a path is matched from the root, as written: a name that only resembles a protected one is not held back.
for f in docs/.cursor/notes.md src/factory/widget.rs .cursorignore .cursor-notes.md docs/CLAUDE.md; do
	reset factory:check size:small "src/main.rs\n$f"
	"$bin/verdict.sh" 7 check pass "" "$A" >/dev/null 2>&1; check "near_names_approved $f" "0 1 0" "$? $(moved_to approved) $(moved_to parked)"
done
# compare_failed_parks: when the names cannot be compared (python3 missing or failing), the PR counts as protected (fail closed).
reset factory:check size:small 'src/main.rs'
(python3() { return 127; }; export -f python3; "$bin/verdict.sh" 7 check pass "" "$A" >/dev/null 2>&1)
check compare_failed_parks "1 0" "$(moved_to parked) $(moved_to approved)"
# pattern_entry_parks: an entry of the list may be a pattern; a file it matches parks the PR, another one does not.
printf '\nFACTORY_PROTECTED_PATHS="$FACTORY_PROTECTED_PATHS config/*.yml deploy/[ab]/"\n' >>"$tmp/repo/factory/config.sh"
for f in config/prod.yml config/sub/Prod.YML deploy/a/run.sh; do
	reset factory:check size:small "src/main.rs\n$f"
	"$bin/verdict.sh" 7 check pass "" "$A" >/dev/null 2>&1; check "pattern_entry_parks $f" "1 0" "$(moved_to parked) $(moved_to approved)"
done
for f in config/prod.json deploy/c/run.sh; do
	reset factory:check size:small "src/main.rs\n$f"
	"$bin/verdict.sh" 7 check pass "" "$A" >/dev/null 2>&1; check "pattern_entry_other_approved $f" "1 0" "$(moved_to approved) $(moved_to parked)"
done
# too_many_files_parks: GitHub lists at most 3000 files of a PR, so at 3000 the list may be cut short: the PR counts as protected.
reset factory:check size:small "$(i=0; while [ $i -lt 2999 ]; do printf 'src/f%s.rs\\n' "$i"; i=$((i + 1)); done)src/last.rs"
"$bin/verdict.sh" 7 check pass "" "$A" >/dev/null 2>&1; check too_many_files_parks "1 0" "$(moved_to parked) $(moved_to approved)"
reset factory:check size:small "$(i=0; while [ $i -lt 2998 ]; do printf 'src/f%s.rs\\n' "$i"; i=$((i + 1)); done)src/last.rs"
"$bin/verdict.sh" 7 check pass "" "$A" >/dev/null 2>&1; check many_files_still_approved "1 0" "$(moved_to approved) $(moved_to parked)"
# rename_out_counts: moving a file out of a protected folder touches it too (the old name counts).
reset factory:check size:large 'tools/gate-old.sh\tfactory/bin/gate.sh'
"$bin/verdict.sh" 7 check pass "" "$A" >/dev/null 2>&1; check rename_out_counts "1 0" "$(moved_to parked) $(moved_to approved)"
# lookalike_not_protected: a path that only starts like a protected folder name is not under it.
reset factory:check size:small 'factory-notes/readme.md\ndocs/factory/x.md'
"$bin/verdict.sh" 7 check pass "" "$A" >/dev/null 2>&1; check lookalike_not_protected "1 0" "$(moved_to approved) $(moved_to parked)"
# pass_unreadable_parks: a pass on a PR whose file list cannot be read parks it (fail closed).
reset factory:check size:small ''; touch "$FILES_FAIL"
"$bin/verdict.sh" 7 check pass "" "$A" >/dev/null 2>&1; check pass_unreadable_parks "1 0" "$(moved_to parked) $(moved_to approved)"
check pass_unreadable_says_why 1 "$(comment_has "could not be read")"
# review_pass_parks_too: the older stations cannot approve a protected PR either.
reset factory:qa size:large 'factory/bin/ship.sh'
"$bin/verdict.sh" 7 qa pass "" "$A" >/dev/null 2>&1; check review_pass_parks_too "1 0" "$(moved_to parked) $(moved_to approved)"
# changes_unaffected: a send-back is not touched by the protected check.
reset factory:check size:small 'factory/bin/gate.sh'
"$bin/verdict.sh" 7 check changes "" "$A" >/dev/null 2>&1; check changes_unaffected "1 0" "$(moved_to rework) $(moved_to parked)"

[ "$fails" -eq 0 ] && echo "protected-test: all ok" || { echo "protected-test: $fails failed"; exit 1; }
