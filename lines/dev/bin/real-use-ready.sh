#!/usr/bin/env bash
# Can this Mac give a real-use run a result that means something about the PR (#208)? Read-only for the Mac: it never touches,
# quits or pauses the owner's Puff or any other app.
#   real-use-ready.sh <pr|batch> <qa|review>            right before run-app.sh
#   real-use-ready.sh <pr|batch> <qa|review> --speech   also right before and right after each spoken scenario
# exit 0: go ahead.
# exit 3: not now; the reason is printed.
#   Screen locked: no real use this run. For QA the run log gets "skipped: screen locked"; once the screen has been locked at
#   every QA check for 24 hours, the next QA check moves its PR to needs-human with one note naming the lock and the hours
#   (one note per locked stretch; an unlocked check starts a new stretch). If the note or the stage change fails, the check exits
#   2 and the next QA check retries it; a note already posted on that PR is not posted again.
#   --speech and another app capturing audio (system listeners excluded, as Puff's own meeting check does): the spoken
#   scenario is not run or counted: "could not run: audio capture by <app>".
# exit 2: the check itself failed; report it and count no real-use result from this run.
. "$(dirname "$0")/lib.sh"
pr="${1:?pr number or batch}"; role="${2:?qa|review}"; speech="${3:-}"
since="$STATE_DIR/qa/screen-locked-since" # first locked QA check of the current stretch (epoch seconds)

console="$(ioreg -n Root -d1)" || { echo "could not read the screen lock state (ioreg)" >&2; exit 2; }
if [[ "$console" == *'"CGSSessionScreenIsLocked"=Yes'* ]]; then
	if [ "$role" = qa ]; then
		now="$(date +%s)"; [ -s "$since" ] || echo "$now" >"$since"
		h=$(( (now - $(cat "$since")) / 3600 ))
		if [ "$h" -ge 24 ] && [[ "$pr" =~ ^[0-9]+$ ]] && [ ! -e "$since.noted" ]; then
			# The stretch counts as noted only once both the note and the stage change went through; a failed step is retried
			# at the next QA check (the PR is still at factory:qa), and a note already posted on this PR is not posted again.
			if ! grep -qx "$pr" "$since.commented" 2>/dev/null; then
				gh pr comment "$pr" -R "$FACTORY_REPO" --body "→ **needs-human**: the Mac's screen has been locked at every QA check for $h hours, so QA cannot use the app. Unlock it and move this PR back to factory:qa." >/dev/null \
					|| { echo "could not post the screen-lock note on PR #$pr; the next QA check tries again" >&2; exit 2; }
				echo "$pr" >>"$since.commented"
			fi
			"$FACTORY_DIR/bin/stage.sh" pr "$pr" needs-human \
				|| { echo "could not move PR #$pr to needs-human; the next QA check tries again" >&2; exit 2; }
			: >"$since.noted"
			echo "not now: the screen has been locked for $h hours; PR #$pr moved to needs-human with one note"; exit 3
		fi
		log_run qa "$([[ "$pr" =~ ^[0-9]+$ ]] && echo "pr#$pr" || echo "$pr")" skipped 0 "screen locked"
	fi
	echo "not now: the screen is locked; no real use this run (QA: leave the PR at factory:qa and post no verdict)"; exit 3
fi
[ "$role" != qa ] || rm -f "$since" "$since.noted" "$since.commented"

[ "$speech" = --speech ] || exit 0
tool="$(swift_tool mic-users)" || { echo "could not build factory/bin/mic-users.swift" >&2; exit 2; }
list="$("$tool")" || { echo "could not read which apps capture audio: $list" >&2; exit 2; }
# This worktree's own app is not foreign: its binaries live under the worktree or its target/ build slot.
own="$(cd "$REPO_ROOT" && pwd -P)/"; slot="$(cd "$REPO_ROOT/target" 2>/dev/null && pwd -P || echo "$own")/"
# The same system listeners Puff ignores (SYSTEM_INPUT_SERVICES in platform/macos/src/activity_facts.rs).
foreign="$(awk -v own="$own" -v slot="$slot" '
	NF == 0 { next } # nothing captures: the tool prints nothing and the here-string adds one blank line
	$2 == "com.apple.CoreSpeech" || $2 == "com.apple.accessibility.heard" || $2 == "com.apple.replayd" { next }
	{ path = $0; sub(/^[^ ]+ [^ ]+ /, "", path) }
	index(path, own) == 1 || index(path, slot) == 1 { next }
	{ name = path; if (match(path, /[^\/]+\.app\//)) name = substr(path, RSTART, RLENGTH - 5); else sub(/.*\//, "", name)
	  printf "%s%s (pid %s)", (n++ ? ", " : ""), name, $1 }' <<<"$list")"
[ -z "$foreign" ] && exit 0
echo "could not run: audio capture by $foreign"; exit 3
