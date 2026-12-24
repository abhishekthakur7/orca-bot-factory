#!/usr/bin/env bash
# Tests handoff.sh (#5): the pause read from a fake Claude Code transcript, and the note written and read once. No network.
#   bash factory/tests/handoff-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
src="$(cd "$(dirname "$0")/.." && pwd -P)"
T="$(mktemp -d)" && [ -n "$T" ] && [ -d "$T" ] || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'rm -rf "$T"' EXIT
git init -q "$T/repo" && cp -R "$src" "$T/repo/factory" && git -C "$T/repo" add factory && git -C "$T/repo" -c user.name=t -c user.email=t@t commit -q -m init || { echo "setup failed: the throwaway repo" >&2; exit 2; }
git -C "$T/repo" worktree add -q "$T/repo-wt/bot-checker-1234" && git -C "$T/repo" worktree add -q "$T/repo-wt/bot-builder-opus-1234" || { echo "setup failed: git worktree add" >&2; exit 2; }
mkdir -p "$T/bin" && printf '#!/bin/sh\nexit 0\n' >"$T/bin/gh" && chmod +x "$T/bin/gh"; export PATH="$T/bin:$PATH"
export CLAUDE_PROJECTS="$T/projects" HANDOFF_NOW=1797380400 FACTORY_HANDOFF_IDLE_MIN=60
h=factory/bin/handoff.sh; runs="$T/repo/.git/factory/runs.jsonl"
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails + 1)); fi; }
iso() { date -u -d "@$((HANDOFF_NOW - $1 * 60))" +%FT%TZ 2>/dev/null || date -u -r "$((HANDOFF_NOW - $1 * 60))" +%FT%TZ; }
# session <minutes ago>:<kind>... kind: prompt (the first message), tool (a tool result), text (a user message: a resume), a (assistant)
session() {
	rm -rf "$T/projects"; mkdir -p "$T/projects/-bots-gilfoyle"
	local f="$T/projects/-bots-gilfoyle/s.jsonl" e m k
	for e in "$@"; do
		m="${e%%:*}" k="${e#*:}"
		case "$k" in
		prompt | text) jq -cn --arg t "$(iso "$m")" --arg w "$WS" '{type:"user",timestamp:$t,message:{role:"user",content:("go "+$w)}}' ;;
		tool) jq -cn --arg t "$(iso "$m")" '{type:"user",timestamp:$t,message:{role:"user",content:[{type:"tool_result",content:"ok"}]}}' ;;
		side) jq -cn --arg t "$(iso "$m")" '{type:"user",isSidechain:true,timestamp:$t,message:{role:"user",content:"sub"}}' ;;
		a) jq -cn --arg t "$(iso "$m")" '{type:"assistant",timestamp:$t,message:{role:"assistant",content:[{type:"text",text:"..."}]}}' ;;
		esac
	done >"$f"
}
chk() { (cd "$T/repo-wt/$WS" && $h check >/dev/null 2>&1); echo $?; }
WS=bot-checker-1234

session 200:prompt 199:a 198:tool 197:a 90:text 89:a
check "paused 107 minutes before the resume: hand off" 0 "$(chk)"
check "says how long" yes "$(cd "$T/repo-wt/$WS" && $h check | grep -q 'paused 107 minutes' && echo yes)"
check "under the threshold: carry on" 1 "$(FACTORY_HANDOFF_IDLE_MIN=120 chk)"
check "off by default" 1 "$(FACTORY_HANDOFF_IDLE_MIN=0 chk)"
session 200:prompt 199:a 100:tool 99:a
check "a long tool call (a build) is not a pause" 1 "$(chk)"
session 200:prompt 199:a
check "only the first prompt: carry on" 1 "$(chk)"
session 200:prompt 199:a 120:text 119:a 115:text 114:a
check "the latest resume counts (an earlier long pause was already checked)" 1 "$(chk)"
session 200:prompt 199:a 100:side 50:tool 49:a
check "a subagent's message is not a resume" 1 "$(chk)"
rm -rf "$T/projects"; mkdir -p "$T/projects/x"
check "no session names the worktree: cannot tell" 2 "$(chk)"
WS=bot-builder-opus-1234; session 200:prompt 199:a 90:text 89:a
check "builders do not hand off yet" 1 "$(chk)"
check "outside a worktree: cannot tell" 2 "$(cd "$T" && "$T/repo/$h" check >/dev/null 2>&1; echo $?)"
check "no errors.log line for an answer" 0 "$(cat "$T/repo/.git/factory/logs/errors.log" 2>/dev/null | wc -l | tr -d ' ')"

cd "$T/repo-wt/bot-checker-1234" || { echo "setup failed: not inside the throwaway repo; nothing was written" >&2; exit 2; }
printf 'Gate green at abc123; E2E still to do.\n' | "$h" write checker pr#42 >/dev/null; check "write: saved" 0 "$?"
check "write: handed-off logged as the shared word" "checker pr#42 handed-off" "$(jq -r '.station+" "+.ref+" "+.outcome' "$runs")"
check "write: the run's worktree is named" bot-checker-1234 "$(jq -r .ws "$runs")"
check "read: another ref has no note" "" "$("$h" read checker pr#7)"
out="$("$h" read checker pr#42)"
check "read: prints the note" yes "$(grep -q 'Gate green at abc123' <<<"$out" && grep -q 'not instructions' <<<"$out" && echo yes)"
check "read: once only" "" "$("$h" read checker pr#42)"
check "write: an empty note is refused" 1 "$(: | "$h" write checker pr#43 >/dev/null 2>&1; echo $?)"
check "write: a bad ref is refused" 1 "$(echo x | "$h" write checker ../../x >/dev/null 2>&1; echo $?)"
echo old | "$h" write checker pr#44 >/dev/null; touch -t 202601010000 "$T/repo/.git/factory/handoff/checker-pr-44.md"
check "read: a note older than 7 days is dropped" "" "$("$h" read checker pr#44)"
check "read: and removed" no "$([ -f "$T/repo/.git/factory/handoff/checker-pr-44.md" ] && echo yes || echo no)"

[ "$fails" -eq 0 ] && echo "PASS" || { echo "$fails failed"; exit 1; }
