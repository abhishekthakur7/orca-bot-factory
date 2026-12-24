#!/usr/bin/env bash
# Tests real-use-ready.sh (#208) with a fake ioreg, gh and audio list, on a copy of factory/ in a temp repo:
# a locked screen skips QA without a verdict, escalates once after 24 hours of locked checks (a GitHub error there is retried),
# an unlocked check starts over;
# --speech names a foreign capture and ignores this worktree's app and the system listeners Puff ignores.
# Run when it changes: bash factory/tests/real-use-ready-test.sh
set -uo pipefail
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export FACTORY_LEDGER_DIRECT=1 # test this copy of factory/bin, not origin/main (ledger.sh, #195)
src="$(cd "$(dirname "$0")/.." && pwd -P)"
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'rm -rf "$tmp"' EXIT
git init -q "$tmp/repo" && cp -R "$src" "$tmp/repo/factory"
repo="$(cd "$tmp/repo" && pwd -P)" || { echo "setup failed: the throwaway repo" >&2; exit 2; }; bin="$repo/factory/bin"; S="$repo/.git/factory"
fails=0
check() { # name expected actual
	if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fails=$((fails+1)); fi
}
export GHLOG="$tmp/gh.log" LOCKED=No GHFAIL=""; : >"$GHLOG"
gh() { echo "$*" >>"$GHLOG"; [ -z "$GHFAIL" ] || [[ "$*" != *"$GHFAIL"* ]]; } # GHFAIL: calls containing it fail
ioreg() { echo "  | \"IOConsoleUsers\" = ({\"kCGSSessionOnConsoleKey\"=Yes,\"CGSSessionScreenIsLocked\"=$LOCKED})"; }
export -f gh ioreg
run() { (cd "$repo" && "$bin/real-use-ready.sh" "$@" >"$tmp/out" 2>&1); echo $?; }
skips() { cat "$S/runs.jsonl" 2>/dev/null | grep -c '"result":"skipped".*"note":"screen locked"'; }
needs_human() { grep -c "needs-human" "$GHLOG"; }

# K1 (#208): locked → exit 3, the run log says skipped: screen locked, nothing touches GitHub.
LOCKED=Yes
check "locked: not now" 3 "$(run 7 qa)"
check "locked: run log has skipped: screen locked" 1 "$(skips)"
check "locked: no stage change or comment" 0 "$(needs_human)"
check "locked: the Reviewer is told no, but logs nothing" "3 1" "$(run 7 review) $(skips)"

# K2: locked at every QA check for 24 hours → one needs-human note naming the lock and the hours, then no more.
echo $(( $(date +%s) - 25*3600 )) >"$S/qa/screen-locked-since"
check "24h locked: still not now" 3 "$(run 7 qa)"
check "24h locked: one needs-human note" 1 "$(grep -c 'comment 7 .*locked at every QA check for 25 hours' "$GHLOG")"
check "24h locked: a later check adds no second note" "3 1" "$(run 8 qa) $(grep -c 'comment' "$GHLOG")"
check "24h locked: the batch run never moves a stage" "3 1" "$(run batch qa) $(grep -c 'comment' "$GHLOG")"

# K3: unlocked → go ahead, and the locked stretch starts over.
LOCKED=No
check "unlocked: go ahead" 0 "$(run 7 qa)"
check "unlocked: the locked stretch is cleared" "no no" "$([ -e "$S/qa/screen-locked-since" ] && echo yes || echo no) $([ -e "$S/qa/screen-locked-since.noted" ] && echo yes || echo no)"
LOCKED=Yes; run 7 qa >/dev/null
check "a new stretch starts at 0 hours, no note" 1 "$(grep -c 'comment' "$GHLOG")"
LOCKED=No

# K2 retry (#366 QA): a GitHub error during the 24-hour escalation is an error, and the next QA check retries it, one note.
locked_25h() { LOCKED=No; run "$1" qa >/dev/null; LOCKED=Yes; echo $(( $(date +%s) - 25*3600 )) >"$S/qa/screen-locked-since"; }
locked_25h 9; GHFAIL="-X POST" # the stage-label write fails (503)
check "escalation: a failed stage write is an error" 2 "$(run 9 qa)"
check "escalation: not marked as noted" no "$([ -e "$S/qa/screen-locked-since.noted" ] && echo yes || echo no)"
GHFAIL=""
check "escalation: the next check moves the stage" "3 2" "$(run 9 qa) $(grep -c 'POST repos/.*/issues/9/labels' "$GHLOG")"
check "escalation: the note is posted once" 1 "$(grep -c 'comment 9 ' "$GHLOG")"
locked_25h 10; GHFAIL="comment" # the note fails
check "escalation: a failed note is an error and moves no stage" "2 0" "$(run 10 qa) $(grep -c 'issues/10/labels' "$GHLOG")"
GHFAIL=""
check "escalation: the next check posts the note and moves the stage" "3 2 1" "$(run 10 qa) $(grep -c 'comment 10 ' "$GHLOG") $(grep -c 'POST repos/.*/issues/10/labels' "$GHLOG")"
LOCKED=No

# Part 3 K1: --speech. The fake audio list is put where swift_tool caches the built tool.
fake="$S/tools/mic-users-$(shasum "$bin/mic-users.swift" | cut -c1-12)"; mkdir -p "$S/tools" "$repo/target"
mic() { printf '#!/bin/sh\nprintf "%%s\\n" %s\n' "$*" >"$fake"; chmod +x "$fake"; }
mic "'896 com.apple.CoreSpeech /System/Library/PrivateFrameworks/CoreSpeech.framework/corespeechd'" "'12 - $repo/target/debug/tobi-host'"
check "speech: own app and Siri listener do not count" 0 "$(run 7 qa --speech)"
mic "'13715 - /Applications/Puff.app/Contents/Helpers/tobi-core'" "'40 com.apple.FaceTime /System/Applications/FaceTime.app/Contents/MacOS/FaceTime'"
check "speech: a foreign capture means not now" 3 "$(run 7 qa --speech)"
check "speech: names the apps" "could not run: audio capture by Puff (pid 13715), FaceTime (pid 40)" "$(cat "$tmp/out")"
check "speech: without --speech audio is not checked" 0 "$(run 7 qa)"
printf '#!/bin/sh\nexit 0\n' >"$fake"
check "speech: nothing capturing (empty list) means go" 0 "$(run 7 qa --speech)"
printf '#!/bin/sh\necho "cannot read the audio process list"; exit 2\n' >"$fake"
check "speech: an unreadable audio list is an error, not a go" 2 "$(run 7 qa --speech)"

[ "$fails" = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
