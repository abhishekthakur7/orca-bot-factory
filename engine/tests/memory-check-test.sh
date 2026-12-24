#!/usr/bin/env bash
# Tests memory-check.sh (#7): project-specific lines in the bots' shared memory are flagged, project folders are not read.
#   bash factory/tests/memory-check-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
src="$(cd "$(dirname "$0")/.." && pwd -P)"
T="$(mktemp -d)" && [ -n "$T" ] && [ -d "$T" ] || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/factory" && cp -R "$src/bin" "$T/factory/bin"
printf 'FACTORY_REPO="acme/puff-app"\nFACTORY_MAIN_CHECKOUT="/Users/me/code/puff"\n' >"$T/factory/config.sh"
export FACTORY_BOTS_DIR="$T/bots"
mc="$T/factory/bin/memory-check.sh"
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails + 1)); fi; }
mkdir -p "$T/bots/dinesh/memory/puff" "$T/bots/gilfoyle"
cat >"$T/bots/dinesh/MEMORY.md" <<'M'
- Run the gate before the first push; a red gate is never pushed.
- Puff's export needs the Godot templates first.
- See pr#42 for the signing fix.
- Cargo locks the build folder; wait for it, never delete it.
- The issue on acme/puff-app about notarization is closed.
- Built in /Users/me/code/puff-wt/bot-x once.
- Step #2 of RUN.md comes before the claim.
- Puffin-style naming is fine; ## Headings stay short.
M
printf -- '- Fixed in #318 by moving the lock.\n- puff-app labels differ.\n' >"$T/bots/dinesh/memory/builds.md"
printf -- '- Puff: everything here is about Puff, pr#9 too.\n' >"$T/bots/dinesh/memory/puff/notes.md"
printf -- '- Read the diff stat first.\n' >"$T/bots/gilfoyle/MEMORY.md"
out="$("$mc")"; rc=$?
check "flagged: exit 1" 1 "$rc"
check "the project's name" yes "$(grep -q '^dinesh/MEMORY.md:2: .*this project.s name' <<<"$out" && echo yes)"
check "a PR number" yes "$(grep -q '^dinesh/MEMORY.md:3: .*an issue or PR number' <<<"$out" && echo yes)"
check "the GitHub repo" yes "$(grep -q '^dinesh/MEMORY.md:5: .*this project.s GitHub repo' <<<"$out" && echo yes)"
check "the checkout path" yes "$(grep -q '^dinesh/MEMORY.md:6: .*this project.s checkout path' <<<"$out" && echo yes)"
check "memory/<topic>.md is read too" yes "$(grep -q '^dinesh/memory/builds.md:1: .*issue or PR number' <<<"$out" && grep -q "^dinesh/memory/builds.md:2: .*repo name" <<<"$out" && echo yes)"
check "general lessons are not flagged" "" "$(grep -E '^dinesh/MEMORY.md:(1|4|7|8):' <<<"$out")"
check "memory/<project>/ is not read" "" "$(grep 'memory/puff/notes' <<<"$out")"
check "a clean bot is not named" "" "$(grep '^gilfoyle' <<<"$out")"
check "the summary says where lines go" yes "$(tail -1 <<<"$out" | grep -q '6 line(s).*memory/puff/' && echo yes)"
rm -f "$T/bots/dinesh/MEMORY.md" "$T/bots/dinesh/memory/builds.md"
check "clean: exit 0, prints nothing" "0 " "$("$mc"; echo "$? $("$mc")")"
check "the example config flags only numbers" 0 "$(printf 'FACTORY_REPO="acme/app"\nFACTORY_MAIN_CHECKOUT="/path/to/app"\n' >"$T/factory/config.sh"; printf -- '- the app crashed\n' >"$T/bots/gilfoyle/MEMORY.md"; "$mc" >/dev/null; echo $?)"
check "no bots folder: exit 2" 2 "$(FACTORY_BOTS_DIR="$T/none" "$mc" 2>/dev/null; echo $?)"

[ "$fails" -eq 0 ] && echo "PASS" || { echo "$fails failed"; exit 1; }
