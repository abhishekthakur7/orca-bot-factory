#!/usr/bin/env bash
# Tests the shared build pool (bot-workspace.sh → build-slot.sh, owner 2026-12-07): every station takes slots from one pool
# <repo>-wt/.targets/pool.<n>, two runs at once never share a build folder (#192), and a run alone reuses the last build,
# whichever station made it. Reproduces the PR #191 incident: a crate embedding env!(CARGO_MANIFEST_DIR), built by
# a newer worktree, made the older worktree's run print (and use) the newer worktree's path.
# Run when bot-workspace.sh or build-slot.sh changes: bash factory/tests/build-slots-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
unset CARGO_TARGET_DIR
export FACTORY_LEDGER_DIRECT=1
gh() { return 0; }; export -f gh   # lib.sh puts Homebrew first on PATH, so a fake gh must be a function
export AUTH_TIMEOUT_CMD=   # so the fake gh (a shell function) can run, not wrapped by timeout
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'rm -rf "$tmp"' EXIT # only after the check above: a failed mktemp must never make this delete the caller's folder
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails+1)); fi; }

git init -q --bare "$tmp/remote.git" \
	&& git clone -q "$tmp/remote.git" "$tmp/repo" 2>/dev/null || { echo "setup failed: git init or clone" >&2; exit 2; }
cd "$tmp/repo" && [ "$(git rev-parse --show-toplevel)" = "$tmp/repo" ] || { echo "setup failed: not inside the throwaway repo; nothing was written" >&2; exit 2; }
git config user.email t@t && git config user.name t && git checkout -q -b main
cp -R "$src" factory; echo "FACTORY_MAIN_CHECKOUT=\"$tmp/repo\"" >>factory/config.sh
mkdir src && printf '[package]\nname = "probe"\nversion = "0.1.0"\nedition = "2021"\n' >Cargo.toml
echo 'fn main() { println!("{}", env!("CARGO_MANIFEST_DIR")); }' >src/main.rs
printf '/target\nCargo.lock\n' >.gitignore
git add -A && git commit -qm base && git push -q origin main
ws() { (cd "$tmp" && bash "$tmp/repo/factory/bin/bot-workspace.sh" "${1:-test}" 2>/dev/null); }
done_run() { (cd "$tmp" && FACTORY_CLEANUP_MAIN="$tmp/repo" bash "$tmp/repo/factory/bin/bot-cleanup.sh" "$@" >/dev/null 2>&1); }
probe() { (cd "$1" && cargo run -q --offline 2>/dev/null); }
slots="$tmp/repo-wt/.targets"

# K1, the #191 incident: run A starts, run B starts later; B builds, then A builds and runs. A must run its own code.
a="$(ws)"; b="$(ws)"
check "two runs at once: different build folders" yes "$([ "$(readlink "$a/target")" != "$(readlink "$b/target")" ] && echo yes || echo no)"
probe "$b" >/dev/null
check "older run runs its own build, not the newer run's" "$a" "$(probe "$a")"
check "newer run still runs its own build" "$b" "$(probe "$b")"

# K2: a run alone reuses the last build, also when another station made it (one pool for every station).
done_run "$a" "$b"
touch -t 202001010000 "$(readlink "$a/target" 2>/dev/null || echo "$slots/pool.1")"
c="$(ws other)"
check "run alone: takes the slot used last" "$slots/pool.2" "$(readlink "$c/target")"
check "run alone: the last build is still there" yes "$([ -e "$slots/pool.2/debug/probe" ] && echo yes || echo no)"
check "run alone: runs its own code" "$c" "$(probe "$c")"
done_run "$c"

# A third run while two are live (e.g. one died before cleanup) gets its own slot rather than sharing.
x1="$(ws)"; x2="$(ws other)"; x3="$(ws)"
check "three live runs: three different folders" 3 "$(for w in "$x1" "$x2" "$x3"; do readlink "$w/target"; done | sort -u | wc -l | tr -d ' ')"
check "three live runs: slots 1-3" "pool.1 pool.2 pool.3" "$(ls "$slots" | sort | xargs)"

# K3: once free, slots past FACTORY_BUILD_SLOTS are removed by the next run, the ones used longest ago first.
done_run "$x1" "$x2" "$x3"
touch -t 202001010000 "$slots/pool.1"; touch -t 202101010000 "$slots/pool.2"
echo "FACTORY_BUILD_SLOTS=2" >>"$tmp/repo/factory/config.sh"
d="$(ws)"
check "after the crowd: next run takes the slot used last" "$slots/pool.3" "$(readlink "$d/target")"
check "after the crowd: the oldest free slot is removed" "pool.2 pool.3" "$(ls "$slots" | sort | xargs)"

# K3: a free slot over the cap is wiped before reuse; a slot held by a live run is never wiped.
echo b >"$slots/pool.2/big"; echo h >"$slots/pool.3/held"
echo "FACTORY_TARGET_MAX_GB=0" >>"$tmp/repo/factory/config.sh"
e="$(ws)"
check "over the cap: the free slot is taken" "$slots/pool.2" "$(readlink "$e/target")"
check "over the cap: the free slot is wiped" 0 "$(ls -A "$slots/pool.2" | wc -l | tr -d ' ')"
check "over the cap: the held slot is not wiped" yes "$([ -e "$slots/pool.3/held" ] && echo yes || echo no)"
echo "FACTORY_TARGET_MAX_GB=8" >>"$tmp/repo/factory/config.sh"; echo "FACTORY_BUILD_SLOTS=6" >>"$tmp/repo/factory/config.sh"

# #164 K1/K3: two runs of one station started at the same instant each get their own worktree.
done_run "$d" "$e"
for i in 1 2 3 4; do (cd "$tmp" && bash "$tmp/repo/factory/bin/bot-workspace.sh" test >"$tmp/p$i.out" 2>/dev/null) & done; wait
check "parallel runs: four different worktrees" 4 "$(cat "$tmp"/p?.out | grep -c . | tr -d ' ')"
check "parallel runs: all names distinct" 4 "$(cat "$tmp"/p?.out | sort -u | grep -c .)"
check "parallel runs: all exist" 4 "$(for w in $(cat "$tmp"/p?.out); do [ -d "$w" ] && echo y; done | wc -l | tr -d ' ')"
check "parallel runs: four different build slots" 4 "$(for w in $(cat "$tmp"/p?.out); do readlink "$w/target"; done | sort -u | grep -c .)"

# #164 K2: cleanup removes a worktree with the new name and one with the old name.
old="$tmp/repo-wt/bot-test-20200101T000000"; git -C "$tmp/repo" worktree add -q --detach "$old" origin/main
touch -t 202001010000 "$old" "$(cat "$tmp"/p1.out)"
(cd "$tmp" && FACTORY_CLEANUP_MAIN="$tmp/repo" bash "$tmp/repo/factory/bin/bot-cleanup.sh" >/dev/null 2>&1)
check "cleanup: old-style name removed" no "$([ -d "$old" ] && echo yes || echo no)"
check "cleanup: new-style name removed when old enough" no "$([ -d "$(cat "$tmp"/p1.out)" ] && echo yes || echo no)"

# #213: the sweep at a run's start never frees the slot of a worktree it keeps (a paused run is not told from a dead one).
for w in $(cat "$tmp"/p?.out); do [ -d "$w" ] && done_run "$w"; done
sweep() { (cd "$tmp" && FACTORY_CLEANUP_MAIN="$tmp/repo" bash "$tmp/repo/factory/bin/bot-cleanup.sh" >/dev/null 2>&1); }
f="$(ws)"; echo wip >"$f/wip.txt"; touch -t 202001010000 "$f"
fs="$(readlink "$f/target")"
check "K1 the old dirty run holds a pool slot" yes "$([[ "$fs" == "$slots"/pool.* ]] && echo yes || echo no)"
g="$(ws)"   # its start sweeps
gs="$(readlink "$g/target")"
check "K1 the old dirty run keeps its link" "$fs" "$(readlink "$f/target" 2>/dev/null)"
check "K1 the new run gets another slot" yes "$([ -n "$gs" ] && [ "$gs" != "$fs" ] && echo yes || echo no)"
check "K1 the old dirty worktree is kept" yes "$([ -f "$f/wip.txt" ] && echo yes || echo no)"
# The run's own end (RUN.md step 5) still drops the link of its kept worktree, so the slot is free again.
done_run "$f"
check "K1 end of run: kept, slot link dropped" "yes no" "$([ -f "$f/wip.txt" ] && echo yes || echo no) $([ -L "$f/target" ] && echo yes || echo no)"
# K2: a clean, pushed worktree older than the max age is removed by the sweep and its slot is free again.
touch -t 202001010000 "$g"; sweep
check "K2 old clean worktree removed" no "$([ -d "$g" ] && echo yes || echo no)"
h="$(ws)"
check "K2 its slot is free again (and used last, so taken)" "$gs" "$(readlink "$h/target")"
# K3: as before #211, an old dirty worktree with a real target/ folder loses that folder and nothing else.
rm "$h/target"; mkdir -p "$h/target/debug"; echo keep >"$gs/marker"; echo wip >"$h/wip.txt"; touch -t 202001010000 "$h"; sweep
check "K3 real target/ removed, worktree kept" "no yes" "$([ -e "$h/target" ] && echo yes || echo no) $([ -f "$h/wip.txt" ] && echo yes || echo no)"
check "K3 the slots themselves are untouched" yes "$([ -e "$gs/marker" ] && echo yes || echo no)"

# The old per-station folders go once free; one a live worktree still holds stays until that run ends.
i="$(ws)"; mkdir -p "$slots/builder-opus/debug" "$slots/qa.2"; rm "$i/target"; ln -s "$slots/builder-opus" "$i/target"
j="$(ws)"
check "old per-station slots: the free one is removed, the held one stays" "no yes" "$([ -d "$slots/qa.2" ] && echo yes || echo no) $([ -d "$slots/builder-opus" ] && echo yes || echo no)"
done_run "$i"; k="$(ws)"
check "old per-station slots: removed once free" no "$([ -d "$slots/builder-opus" ] && echo yes || echo no)"
check "only pool slots are left" "" "$(ls "$slots" | grep -v '^pool\.[0-9]*$')"

# Lean builds: the cargo config above every worktree is written, and an owner's own file (no marker line) is left alone.
cfg="$tmp/repo-wt/.cargo/config.toml"
check "lean config: written" "yes yes" "$(grep -q 'incremental = false' "$cfg" && echo yes) $(grep -q 'debug = false' "$cfg" && echo yes)"
echo "# mine" >"$cfg"; l="$(ws)"
check "lean config: an owner's own file is kept" "# mine" "$(cat "$cfg")"
rm "$cfg"

[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
echo "all ok"
