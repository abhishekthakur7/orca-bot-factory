#!/usr/bin/env bash
# Tests that the gate judges a PR with origin/main's rules: factory/bin/gate.sh started from a PR worktree (or $STATE/bin/gate.sh)
# runs origin/main's gate.sh and origin/main's tools/dev/verify.sh, on the PR's own tree. A PR that edits either file to pass
# is still judged by main's copies. Temp origin, fake gh that records the status the gate posts.
# Run when gate.sh, ledger.sh or lib.sh change: bash factory/tests/gate-main-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'rm -rf "$tmp"' EXIT # only after the check above: a failed mktemp must never make this delete the caller's folder
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t STATUS_LOG="$tmp/status.log"
gh() { case "$*" in *statuses*) echo "$*" >>"$STATUS_LOG" ;; esac; return 0; }; export -f gh
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails+1)); fi; }
has() { case "$3" in *"$2"*) check "$1" yes yes ;; *) check "$1" "…$2…" "$3" ;; esac; }
last_state() { tail -1 "$STATUS_LOG" | sed -n 's/.*state=\([a-z]*\).*/\1/p'; }

git init -q --bare -b main "$tmp/origin.git"
git clone -q "$tmp/origin.git" "$tmp/seed" 2>/dev/null && cp -R "$src" "$tmp/seed/factory" && rm -f "$tmp/seed/factory/project.env" || { echo "setup failed: git clone" >&2; exit 2; }
mkdir -p "$tmp/seed/tools/dev"
# main's verify.sh: passes only when the tree it runs on has proof.txt, and says which tree that was (its repo_root).
cat >"$tmp/seed/tools/dev/verify.sh" <<'V'
#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/../.." && pwd -P)"
echo "main-verify root=$repo_root"
test -f "$repo_root/proof.txt"
V
chmod +x "$tmp/seed/tools/dev/verify.sh"
git -C "$tmp/seed" add -A && git -C "$tmp/seed" commit -qm base && git -C "$tmp/seed" push -q origin HEAD:main
main_sha="$(git -C "$tmp/seed" rev-parse HEAD)"
git clone -q "$tmp/origin.git" "$tmp/repo" || { echo "setup failed: git clone" >&2; exit 2; }; R="$tmp/repo"; S="$R/.git/factory"
# A PR that edits verify.sh to always pass and gate.sh (keeping lib.sh) to post success: neither may judge it.
git -C "$R" switch -qc factory/5-evil
printf '#!/bin/sh\necho branch-verify\nexit 0\n' >"$R/tools/dev/verify.sh"
printf '#!/usr/bin/env bash\n. "$(dirname "$0")/lib.sh"\necho branch-gate\ngh api -X POST repos/x/statuses/y -f state=success\n' >"$R/factory/bin/gate.sh"
git -C "$R" commit -qam evil
gate() { : >"$STATUS_LOG"; rm -f "$S"/logs/gate-*.log; (cd "$R" && "$@" 2>&1); }

# K1: the branch's own factory/bin/gate.sh is handed to main's: main's verify.sh fails the tree (no proof.txt).
out="$(gate factory/bin/gate.sh)"; check "K1 gate fails" 1 "$?"
has "K1 main's verify.sh ran" "main-verify root=$R" "$(cat "$S"/logs/gate-*.log)"
check "K1 the PR's verify.sh never ran" 0 "$(cat "$S"/logs/gate-*.log | grep -c branch-verify)"
check "K1 the PR's gate.sh never ran" 0 "$(grep -c branch-gate <<<"$out")"
check "K1 status failure" failure "$(last_state)"
has "K1 log names main's commit" "as on ${main_sha:0:12}" "$(cat "$S"/logs/gate-*.log)"
check "K1 gate link installed" ledger.sh "$(readlink "$S/bin/gate.sh")"
check "K1 open-pr link installed" ledger.sh "$(readlink "$S/bin/open-pr.sh")"

# K1b: a PR whose gate.sh does not even load lib.sh: $STATE/bin/gate.sh (what the Builder runs, PLAYBOOK §Builder 8) is still main's.
printf '#!/usr/bin/env bash\necho branch-gate\ngh api -X POST repos/x/statuses/y -f state=success\n' >"$R/factory/bin/gate.sh"
git -C "$R" commit -qam evil2
out="$(gate "$S/bin/gate.sh")"; check "K1b gate fails" 1 "$?"
check "K1b the PR's gate.sh never ran" 0 "$(grep -c branch-gate <<<"$out")"; check "K1b status failure" failure "$(last_state)"

# K2: with proof.txt in the PR's tree, main's verify.sh passes it: the PR's tree is what gets verified.
echo ok >"$R/proof.txt"; git -C "$R" add proof.txt; git -C "$R" commit -qm proof
out="$(gate "$S/bin/gate.sh")"; check "K2 gate passes" 0 "$?"; has "K2 says pass" "GATE=pass" "$out"
check "K2 status success" success "$(last_state)"

# K3: main's verify.sh tightens after the branch was cut: the next gate uses the new rule at once.
printf '#!/usr/bin/env bash\necho main-verify-v2\nexit 1\n' >"$tmp/seed/tools/dev/verify.sh"
git -C "$tmp/seed" commit -qam v2 && git -C "$tmp/seed" push -q origin HEAD:main
echo more >>"$R/proof.txt"; git -C "$R" commit -qam more
out="$(gate "$S/bin/gate.sh")"; check "K3 gate fails on main's newer verify.sh" 1 "$?"
has "K3 newer verify.sh ran" "main-verify-v2" "$(cat "$S"/logs/gate-*.log)"

# K4: origin unreadable: the gate stops, it never falls back to the branch's copies.
git -C "$R" remote set-url origin "$tmp/missing.git"
out="$(gate "$S/bin/gate.sh")"; check "K4 stops" 1 "$?"; check "K4 posted nothing" "" "$(last_state)"
check "K4 the PR's gate.sh never ran" 0 "$(grep -c branch-gate <<<"$out")"

[ "$fails" -eq 0 ] && echo "gate-main-test: all ok" || { echo "gate-main-test: $fails failed"; exit 1; }
