#!/usr/bin/env bash
# Tests gate.sh's secret scan: it must run BEFORE the push, stop on a scanner error or a found secret,
# and never leak the marker into stdout/stderr/log. Uses a temp Git remote, a fake gh, a fake marker.
# Run when gate.sh changes: bash factory/tests/gate-scan-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export FACTORY_LEDGER_DIRECT=1   # the copy under test runs itself; gate-main-test.sh covers the hand-off to main's copy
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'rm -rf "$tmp"' EXIT
marker="sk-$(printf 'Q%.0s' {1..24})"   # built at run time so this file holds no fake secret itself
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails+1)); fi; }
gh() { [ "$1 ${2:-}" != "pr list" ] || [ -z "${GH_OPEN_PR:-}" ] || echo "$GH_OPEN_PR"; return 0; }; export -f gh

git init -q --bare "$tmp/remote.git" \
	&& git clone -q "$tmp/remote.git" "$tmp/repo" 2>/dev/null || { echo "setup failed: git init or clone" >&2; exit 2; }
cd "$tmp/repo" && [ "$(git rev-parse --show-toplevel)" = "$tmp/repo" ] || { echo "setup failed: not inside the throwaway repo; nothing was written" >&2; exit 2; }
git config user.email t@t && git config user.name t && git checkout -q -b main
cp -R "$src" factory; mkdir -p tools/dev; printf '#!/bin/sh\nexit 0\n' >tools/dev/verify.sh; chmod +x tools/dev/verify.sh
git add -A && git commit -qm base && git push -q origin main
git checkout -q -b factory/test
echo "token = \"$marker\"" >leak.txt; git add leak.txt; git commit -qm leak
fakebin="$tmp/fakebin"; mkdir -p "$fakebin"
run() { # name -> run the gate, collect stdout+stderr in $tmp/out
	PATH="$fakebin:$PATH" bash factory/bin/gate.sh >"$tmp/out" 2>&1; echo $?; }
remote_has() { git --git-dir="$tmp/remote.git" rev-parse -q --verify refs/heads/factory/test >/dev/null && echo yes || echo no; }
clean_check() { # name
	check "$1: no marker in stdout/stderr" 0 "$(grep -c "$marker" "$tmp/out")"
	check "$1: no marker in the log" 0 "$(cat "$tmp"/repo/.git/factory/logs/gate-*.log 2>/dev/null | grep -c "$marker")"
	check "$1: remote untouched" no "$(remote_has)"; }
last_note() { tail -1 "$tmp/repo/.git/factory/runs.jsonl" | jq -r .note | cut -d' ' -f1; }
names() { # name rule file -> the kept log names the finding's rule, file and commit (#272)
	local kept; kept="$(sed -n 's/^GATE=.* LOG=//p' "$tmp/out")"
	check "$1: log names the rule" yes "$(grep -qE "^ *RuleID: +$2\$" "$kept" && echo yes || echo no)"
	check "$1: log names the file" yes "$(grep -qE "^ *File: +$3\$" "$kept" && echo yes || echo no)"
	check "$1: log names the commit" yes "$(grep -qE "^ *Commit: +$(git rev-parse --short HEAD)\$" "$kept" && echo yes || echo no)"; }

# 1. Fallback path (no gitleaks), secret found.
check "fallback finds secret: gate fails" 1 "$(run)"; clean_check "fallback/secret"
check "fallback: output says gitleaks is missing" 1 "$(grep -c 'gitleaks is not installed' "$tmp/out")"
check "fallback: run log names the scanner" scanner=builtin "$(last_note)"
names fallback/secret key-assignment leak.txt
# 1b. Fallback: a non-ASCII file name is logged as its repository path, not Git's quoted diff header (#272).
echo "token = \"$marker\"" >"ghi chú.txt"; git add "ghi chú.txt"; git commit -qm "leak non-ASCII"
check "fallback non-ASCII name: gate fails" 1 "$(run)"; clean_check "fallback/non-ASCII"
names fallback/non-ASCII key-assignment "ghi chú.txt"
git reset -q --hard HEAD~1
# 1c. Fallback: a path containing " b/" is logged whole, not cut at the last " b/" of the diff header (#272 K3).
mkdir -p "notes b"; echo "token = \"$marker\"" >"notes b/fixture.txt"; git add "notes b"; git commit -qm "leak spaced path"
check "fallback spaced path: gate fails" 1 "$(run)"; clean_check "fallback/spaced path"
names "fallback/spaced path" key-assignment "notes b/fixture.txt"
git reset -q --hard HEAD~1
# 2. Fallback path, scanner error (cannot fetch origin).
git remote set-url origin "$tmp/missing.git"
check "fallback scanner error: gate fails" 1 "$(run)"; clean_check "fallback/error"
check "fallback scanner error: run log names no scanner" scanner=none "$(last_note)"
git remote set-url origin "$tmp/remote.git"
# 3. Fake gitleaks: secret found (code 1, prints the marker if anything leaks; like gitleaks, prints findings only with -v).
printf '#!/bin/sh\ncase " $* " in *" -v "*) echo "RuleID:      generic"; echo "File:        leak.txt"; echo "Commit:      %s";; esac\necho "Line: token = %s"\nexit 1\n' "$(git rev-parse --short HEAD)" "$marker" >"$fakebin/gitleaks"; chmod +x "$fakebin/gitleaks"
check "gitleaks finds secret: gate fails" 1 "$(run)"; clean_check "gitleaks/secret"
check "gitleaks: no missing-scanner warning" 0 "$(grep -c 'gitleaks is not installed' "$tmp/out")"
check "gitleaks: run log names only the scanner that ran" scanner=gitleaks "$(last_note)"
names gitleaks/secret generic leak.txt
# 4. Fake gitleaks: error (code 2, prints the marker to stderr).
printf '#!/bin/sh\necho "boom %s" >&2\nexit 2\n' "$marker" >"$fakebin/gitleaks"
check "gitleaks error: gate fails" 1 "$(run)"; clean_check "gitleaks/error"
check "gitleaks error: run log names only the scanner that ran" scanner=gitleaks "$(last_note)"
rm "$fakebin/gitleaks"
# 5. Fallback: marker on the first line, then over 64 KB of added lines (grep -q in a pipe once missed it through SIGPIPE).
{ echo "token = \"$marker\""; for i in $(seq 2000); do echo "added line number $i, long enough to overflow the pipe buffer"; done; } >big.txt
git add big.txt; git commit -qm big
check "fallback, large diff: gate fails" 1 "$(run)"; clean_check "fallback/large diff"
git --git-dir="$tmp/remote.git" update-ref -d refs/heads/factory/test 2>/dev/null; git reset -q --hard HEAD~2
# 6. Fallback: the marker only lives in a merge commit (git log -p skips merge diffs by default).
git checkout -q -b side main; echo side >side.txt; git add side.txt; git commit -qm side
git checkout -q factory/test; git merge -q --no-ff --no-commit side >/dev/null 2>&1
echo "token = \"$marker\"" >evil.txt; git add evil.txt; git commit -qm merge
check "fallback, merge commit: gate fails" 1 "$(run)"; clean_check "fallback/merge"
git --git-dir="$tmp/remote.git" update-ref -d refs/heads/factory/test 2>/dev/null; git reset -q --hard main
# 6b. Fallback: marker added in a merge commit, removed in a later commit (the combined diff with base no longer shows it; needs git log -p -m).
git checkout -q -b side2 main; echo side2 >side2.txt; git add side2.txt; git commit -qm side2
git checkout -q factory/test; git merge -q --no-ff --no-commit side2 >/dev/null 2>&1
echo "token = \"$marker\"" >evil2.txt; git add evil2.txt; git commit -qm merge2
git rm -q evil2.txt; git commit -qm remove
check "fallback, merge then removed: gate fails" 1 "$(run)"; clean_check "fallback/merge-removed"
git --git-dir="$tmp/remote.git" update-ref -d refs/heads/factory/test 2>/dev/null; git reset -q --hard main
# 6c. Fallback: marker after a non-UTF-8 byte on the same line (grep in a UTF-8 locale drops the line).
{ printf '\377'; echo "token = \"$marker\""; } >bin.txt; git add bin.txt; git commit -qm bin
check "fallback, non-UTF-8 byte: gate fails" 1 "$(LC_ALL=en_US.UTF-8 run)"; clean_check "fallback/odd byte"
git --git-dir="$tmp/remote.git" update-ref -d refs/heads/factory/test 2>/dev/null; git reset -q --hard main
# 6d. Fallback: the project's key-file line (tools/dev/export-keychain-to-env.sh) and current key shapes, each in the key file and on a line of its own (#261).
# Fake values are built at run time so this file holds none itself.
rep() { printf "$1%.0s" $(seq "$2"); }
key_line() { printf "PUFF_%s__X__Y='%s'\n" SECRET "$1"; }
for v in "$(rep 0123456789abcdef 2)" "gh""p_$(rep A 36)" "AI""za$(rep B 35)" "sk-""proj-$(rep C 40)" "sk-""ant-api03-$(rep D 40)" "lin_""api_$(rep E 40)"; do
	for form in key own; do
		case "$v" in [0-9]*) [ "$form" = own ] && continue ;; esac   # a bare hex value is only a secret in the key file (K1)
		name="${v:0:7}…/$form"; marker="$v"
		if [ "$form" = key ]; then key_line "$v"; else echo "$v"; fi >keys.txt
		git add keys.txt; git commit -qm keys
		check "$name: gate fails" 1 "$(run)"; check "$name: reason=secret" 1 "$(grep -c 'GATE=fail:secret' "$tmp/out")"; clean_check "$name"
		git reset -q --hard main
	done
done
# 6e. Stand-in gitleaks that reports nothing: a key-file line is still stopped by the built-in patterns (#272 K1, K6).
printf '#!/bin/sh\nexit 0\n' >"$fakebin/gitleaks"; chmod +x "$fakebin/gitleaks"
marker="$(rep 0123456789abcdef 2)"; key_line "$marker" >keys.txt; git add keys.txt; git commit -qm keys
check "clean gitleaks, key file: gate fails" 1 "$(run)"; check "clean gitleaks, key file: reason=secret" 1 "$(grep -c 'GATE=fail:secret' "$tmp/out")"; clean_check "clean gitleaks/key file"
check "clean gitleaks: run log names the scanners" scanner=gitleaks+builtin "$(last_note)"
names "clean gitleaks/key file" puff-key-file keys.txt
# 6f. Fetch error with gitleaks installed: the gate stops before either scanner, and the run log says none ran (#272 K5).
git remote set-url origin "$tmp/missing.git"
check "gitleaks, fetch error: gate fails" 1 "$(run)"; check "gitleaks, fetch error: reason=scanner" 1 "$(grep -c 'GATE=fail:scanner' "$tmp/out")"
check "gitleaks, fetch error: run log names no scanner" scanner=none "$(last_note)"
git remote set-url origin "$tmp/remote.git"
git reset -q --hard main
marker="sk-$(rep Q 24)"
# 7. Clean: push and pass the gate. Key-file names without values (.env.example) pass.
printf 'PUFF_%s__TOBI_FISH_AUDIO__TOBI=\n' SECRET >.env.example; git add -f .env.example; git commit -qm names
check "clean branch, clean gitleaks: gate passes" 0 "$(run)"
rm "$fakebin/gitleaks" "$tmp/repo/.git/factory/logs/errors.log" 2>/dev/null || true
check "clean branch: gate passes" 0 "$(run)"
check "clean branch: no false error lines in errors.log" 0 "$(cat "$tmp/repo/.git/factory/logs/errors.log" 2>/dev/null | grep -c gate.sh)"
check "clean branch: remote has the branch" yes "$(remote_has)"
# 8. A merge of main brings in main's own lines, here a fixture with a fake key that main already has: not a finding, only
# what the merge itself adds counts (#1, a branch that merges main or upstream history used to fail on it).
git --git-dir="$tmp/remote.git" update-ref -d refs/heads/factory/test 2>/dev/null
git checkout -q main; echo "token = \"$marker\"" >fixture.txt; git add fixture.txt; git commit -qm "fixture on main"; git push -q origin main 2>/dev/null
git checkout -q factory/test; echo own >own.txt; git add own.txt; git commit -qm own; git merge -q --no-edit main
check "merge of main with its fixture: gate passes" 0 "$(run)"
check "merge of main with its fixture: no finding in the output" 0 "$(grep -c 'secret found' "$tmp/out")"
# 8b. The same merge with a key added by hand in the merge commit is still stopped.
git --git-dir="$tmp/remote.git" update-ref -d refs/heads/factory/test 2>/dev/null; git reset -q --hard HEAD~1
git merge -q --no-ff --no-commit main >/dev/null 2>&1; echo "token = \"$marker\"" >evil3.txt; git add evil3.txt; git commit -qm "merge main, hand edit"
check "merge of main with a hand-added key: gate fails" 1 "$(run)"; clean_check "merge of main/hand edit"
names "merge of main/hand edit" key-assignment evil3.txt
# 8c. A git without --remerge-diff (before 2.36) falls back to -m: it says so, and still stops the hand-added key.
printf '#!/bin/sh
for a in "$@"; do [ "$a" != --remerge-diff ] || { echo "fatal: unrecognized argument: --remerge-diff" >&2; exit 128; }; done
exec %s "$@"
' "$(command -v git)" >"$fakebin/git"; chmod +x "$fakebin/git"
check "old git, hand-added key: gate fails" 1 "$(run)"; clean_check "old git/hand edit"
check "old git: the scan log says -m is used" 1 "$(grep -c 'has no --remerge-diff' "$(sed -n 's/^GATE=.* LOG=//p' "$tmp/out")")"
rm "$fakebin/git"
# 9. Checkpoints (#4): gate.sh --checkpoint scans and pushes a builder's work in progress, with no verify.sh and no status.
run_cp() { PATH="$fakebin:$PATH" bash factory/bin/gate.sh --checkpoint >"$tmp/out" 2>&1; echo $?; }
git --git-dir="$tmp/remote.git" update-ref -d refs/heads/factory/test 2>/dev/null; git reset -q --hard main
echo "step one" >wip.txt; git add wip.txt; git commit -qm "step one"
check "checkpoint, clean: exits 0" 0 "$(run_cp)"
check "checkpoint: says it pushed" 1 "$(grep -c '^CHECKPOINT=pushed factory/test' "$tmp/out")"
check "checkpoint: remote has the work" "$(git rev-parse HEAD)" "$(git --git-dir="$tmp/remote.git" rev-parse -q --verify refs/heads/factory/test)"
check "checkpoint: verify.sh not run, no gate status" "0 0" "$(grep -c 'tools/dev/verify.sh' "$tmp"/repo/.git/factory/logs/gate-"$(git rev-parse --short=12 HEAD)".log) $(grep -c '^GATE=' "$tmp/out")"
check "checkpoint: run log line" checkpoint "$(tail -1 "$tmp/repo/.git/factory/runs.jsonl" | jq -r .result)"
echo "token = \"$marker\"" >leak2.txt; git add leak2.txt; git commit -qm "step two, with a key"
check "checkpoint with a key: exits 1" 1 "$(run_cp)"
check "checkpoint with a key: remote keeps the earlier step" "$(git rev-parse HEAD~1)" "$(git --git-dir="$tmp/remote.git" rev-parse -q --verify refs/heads/factory/test)"
check "checkpoint with a key: no marker in the output" 0 "$(grep -c "$marker" "$tmp/out")"
git reset -q --hard HEAD~1; echo "step two" >>wip.txt; git commit -qam "step two"
check "checkpoint once a PR is open: refused" 1 "$(export GH_OPEN_PR=42; run_cp)"
check "...says to run the whole gate" 1 "$(grep -c 'PR #42 is open' "$tmp/out")"
check "...nothing pushed" "$(git rev-parse HEAD~1)" "$(git --git-dir="$tmp/remote.git" rev-parse -q --verify refs/heads/factory/test)"
[ "$fails" -eq 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
