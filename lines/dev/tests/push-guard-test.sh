#!/usr/bin/env bash
# Tests push_branch (lib.sh, #367): a factory push names its destination, so it never depends on push.default, and it refuses
# main and any branch that tracks main. Everything runs against a throwaway local bare remote; it never touches the real origin.
# Run when push_branch or a script that pushes changes: bash factory/tests/push-guard-test.sh
# Fail closed (#368 R1): any failed setup step stops the script before it can run a git write in the caller's checkout.
set -euo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "setup failed: mktemp -d" >&2; exit 2; }
tmp="$(cd "$tmp" && pwd -P)"; trap 'rm -rf "$tmp"' EXIT
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails+1)); fi; }
gh() { return 0; }; export -f gh

git init -q --bare "$tmp/remote.git"
git clone -q "$tmp/remote.git" "$tmp/repo" 2>/dev/null
cd "$tmp/repo"
# Refuse to go on unless this is the throwaway clone of the throwaway bare remote: no git write below runs anywhere else.
[ "$(pwd -P)" = "$tmp/repo" ] && [ "$(git rev-parse --show-toplevel)" = "$tmp/repo" ] \
	&& [ "$(git remote get-url origin)" = "$tmp/remote.git" ] || { echo "setup failed: not inside the throwaway repo; nothing was written" >&2; exit 2; }
git config user.email t@t && git config user.name t && git checkout -q -b main
cp -R "$src" factory
git add -A && git commit -qm base && git push -q origin main
main_sha="$(git rev-parse HEAD)"
remote() { git --git-dir="$tmp/remote.git" rev-parse -q --verify "$1" 2>/dev/null || echo none; }
# push_branch from lib.sh, in a subshell so die() ends only that call.
push() { (. factory/bin/lib.sh && push_branch "$@") >"$tmp/out" 2>&1; echo $?; }

for pd in upstream simple unset; do
	if [ "$pd" = unset ]; then git config --unset push.default || true; else git config push.default "$pd"; fi
	br="factory/t-$pd"
	# K1: a branch made the way the Builder's step 2 says (--no-track from origin/main).
	git switch -q --no-track -c "$br" origin/main && echo "$pd" >"f-$pd" && git add -A && git commit -qm "work $pd"
	check "K1 $pd: push ok" 0 "$(push "$br")"
	check "K1 $pd: branch arrives" "$(git rev-parse HEAD)" "$(remote "refs/heads/$br")"
	check "K1 $pd: main unchanged" "$main_sha" "$(remote refs/heads/main)"
	check "K1 $pd: upstream is the same-named branch" "origin/$br" "$(git rev-parse --abbrev-ref "$br@{upstream}")"
	# K4: the old way (tracks main) is refused, and nothing moves.
	bad="factory/bad-$pd"
	git switch -q -c "$bad" origin/main && git branch -q --set-upstream-to=origin/main "$bad" && echo x >"g-$pd" && git add -A && git commit -qm "bad $pd"
	check "K4 $pd: tracks main, refused" 1 "$(push "$bad")"
	check "K4 $pd: message names the cause" 1 "$(grep -c 'tracks origin/main' "$tmp/out")"
	check "K4 $pd: main unchanged" "$main_sha" "$(remote refs/heads/main)"
	check "K4 $pd: bad branch not pushed" none "$(remote "refs/heads/$bad")"
	# K4: main itself is refused.
	git switch -q main
	check "K4 $pd: main refused" 1 "$(push main)"
	check "K4 $pd: main still unchanged" "$main_sha" "$(remote refs/heads/main)"
done
# Without a name it pushes the current branch (as gate.sh and escalate.sh call it).
git switch -q --no-track -c factory/t-cur origin/main && echo c >cur && git add -A && git commit -qm cur
check "current branch push ok" 0 "$(push)"
check "current branch arrives" "$(git rev-parse HEAD)" "$(remote refs/heads/factory/t-cur)"
git switch -q --detach && check "detached HEAD refused" 1 "$(push)"
# R1 (#368): when setup fails, this test must touch nothing of the caller's. Run it from a sandbox checkout (own bare "real"
# remote, local main one commit ahead, on a work branch) with a failing mktemp, then with a failing clone: it must exit non-zero,
# and the remote's main, HEAD, the branch list and push.default must be as they were.
sb="$tmp/sandbox"; mkdir -p "$sb/shim"; git init -q --bare "$sb/real.git"
git clone -q "$sb/real.git" "$sb/work" 2>/dev/null
( cd "$sb/work" && git config user.email t@t && git config user.name t && git checkout -q -b main && cp -R "$src" factory \
	&& git add -A && git commit -qm base && git push -q origin main && git switch -q -c factory/in-flight && git switch -q main \
	&& echo ahead >ahead && git add ahead && git commit -qm "local main, never reviewed" && git switch -q factory/in-flight \
	&& git config push.default upstream )
state() { git -C "$sb/work" for-each-ref --format='%(refname) %(objectname)'; git --git-dir="$sb/real.git" for-each-ref
	git -C "$sb/work" symbolic-ref HEAD; git -C "$sb/work" config push.default; git -C "$sb/work" status --porcelain; }
want="$(state)"
real_git="$(command -v git)"
printf '#!/bin/sh\nexit 1\n' >"$sb/shim/mktemp"
printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = clone ] && exit 1; done\nexec %s "$@"\n' "$real_git" >"$sb/shim/git"
chmod +x "$sb/shim/mktemp" "$sb/shim/git"
for what in mktemp clone; do
	if [ "$what" = mktemp ]; then shimdir="$sb/shim-mk"; mkdir -p "$shimdir"; cp "$sb/shim/mktemp" "$shimdir/"
	else shimdir="$sb/shim-cl"; mkdir -p "$shimdir"; cp "$sb/shim/git" "$shimdir/"; fi
	rc=0; (cd "$sb/work" && PATH="$shimdir:$PATH" bash factory/tests/push-guard-test.sh >/dev/null 2>&1) || rc=$?
	check "R1 failing $what: test exits non-zero" 1 "$([ "$rc" -ne 0 ] && echo 1 || echo 0)"
	check "R1 failing $what: remote, HEAD, branches, push.default unchanged" "$want" "$(state)"
done
[ "$fails" -eq 0 ] && echo "ALL OK" || { echo "$fails FAILED"; exit 1; }
