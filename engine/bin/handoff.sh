#!/usr/bin/env bash
# Hand off instead of resuming after a long pause (#5). A run that resumes after a pause longer than the prompt cache lives
# (a model limit, a wait) re-reads its whole conversation cold on every next call. Past FACTORY_HANDOFF_IDLE_MIN it is cheaper
# to stop: write what was done and what is left, and let the station's next run start fresh from that note.
#   handoff.sh check [<worktree>]          exit 0: hand off now (prints how long the run was paused and what to do);
#                                          1: carry on (off, or no pause that long); 2: cannot tell (carry on).
#   handoff.sh write <station> <ref>       saves the note read from stdin for the next run of <station> on <ref> (pr#<n>,
#                                          issue#<n>), logs `handed-off` in runs.jsonl.
#   handoff.sh read <station> <ref>        prints the note a previous run left on <ref>, then removes it; prints nothing if none.
# The pause comes from the run's own Claude Code transcript (~/.claude/projects, the newest session that names this worktree):
# the gap before the latest message that is not a tool result (Orca's resume, after a limit or a wait). A long tool call
# (a build) is work, not a pause, and is not counted. Codex and Cursor runs keep no such
# transcript (Cursor's, in ~/.cursor/projects, has no times to measure a pause with): always "cannot tell".
# Off by default (FACTORY_HANDOFF_IDLE_MIN empty or 0): Bot Metrics #12 can first show what cold resumes cost.
# Notes live in $STATE/handoff/<station>-<ref>.md; one older than FACTORY_HANDOFF_KEEP_DAYS (7) is not read.
# Tests: CLAUDE_PROJECTS=<dir>, HANDOFF_NOW=<epoch>; test: factory/tests/handoff-test.sh
. "$(dirname "$0")/lib.sh"
cmd="${1:-}"
note_file() { # station ref → the note's path (the ref's # becomes -)
	[[ "$2" =~ ^(pr|issue)#[0-9]+$ ]] || die "handoff.sh: ref must be pr#<n> or issue#<n>, not '$2'" # all of it: the ref becomes a file name
	case "$1" in '' | *[!A-Za-z0-9_-]*) die "handoff.sh: bad station '$1'" ;; esac
	echo "$STATE_DIR/handoff/$1-${2/\#/-}.md"
}
case "$cmd" in
check)
	min="${FACTORY_HANDOFF_IDLE_MIN:-0}"
	case "$min" in '' | 0 | *[!0-9]*) echo "off"; exit 1 ;; esac
	wt="$(cd "${2:-.}" && git rev-parse --show-toplevel 2>/dev/null)" || { echo "cannot tell: not in a worktree"; exit 2; }
	# A builder's claim would stay held until dead-claims.sh returns it, so no fresh run could take its work: builders carry on
	# (a builder handoff needs the claim handed over too, with #4's checkpoint pushes).
	case "$(basename "$wt")" in bot-builder*) echo "carry on: builders do not hand off yet"; exit 1 ;; esac
	rc=0 # `|| rc=$?`: exit 1 and 2 are answers, not errors for lib.sh's ERR trap
	python3 -I - "$(basename "$wt")" "${CLAUDE_PROJECTS:-$HOME/.claude/projects}" "${HANDOFF_NOW:-$(date +%s)}" "$min" <<'PY' || rc=$?
import sys, os, glob, json, datetime
ws, root, now, mins = sys.argv[1], sys.argv[2], float(sys.argv[3]), int(sys.argv[4])
def ts(e):
    try: return datetime.datetime.fromisoformat(e["timestamp"].replace("Z", "+00:00")).timestamp()
    except Exception: return None
files = [f for f in glob.glob(os.path.join(root, "*", "*.jsonl")) if now - os.path.getmtime(f) < 2 * 86400]
mine = None
for f in sorted(files, key=os.path.getmtime, reverse=True)[:50]:
    with open(f, errors="ignore") as fh:
        if ws in fh.read(): mine = f; break
if not mine: print("cannot tell: no Claude Code session names this worktree"); sys.exit(2)
ev = []
for line in open(mine, errors="ignore"):
    try: e = json.loads(line)
    except Exception: continue
    if not isinstance(e, dict) or e.get("type") not in ("user", "assistant") or e.get("isSidechain"): continue
    t = ts(e)
    if t is None: continue
    c = (e.get("message") or {}).get("content")
    tool = isinstance(c, list) and any(isinstance(x, dict) and x.get("type") == "tool_result" for x in c)
    ev.append((t, e["type"] == "user" and not tool))
gap = 0
for i in range(len(ev) - 1, 0, -1):  # the latest resume: a user message that is not a tool result, after the first one
    if ev[i][1] and any(p for _, p in ev[:i]):
        gap = ev[i][0] - ev[i - 1][0]; break
m = int(gap // 60)
if gap >= mins * 60:
    print(f"paused {m} minutes before it resumed (over {mins}): the prompt cache is cold, hand off instead of carrying on"); sys.exit(0)
print(f"carry on: longest recent pause {m} minutes (under {mins})"); sys.exit(1)
PY
	exit "$rc" ;;
write)
	st="${2:?usage: handoff.sh write <station> <ref>}"; ref="${3:?usage: handoff.sh write <station> <ref>}"
	f="$(note_file "$st" "$ref")"; mkdir -p "$(dirname "$f")"
	{ echo "Handoff from $(basename "$REPO_ROOT") at $(now):"; cat; } >"$f.tmp.$$"
	[ "$(wc -l <"$f.tmp.$$")" -gt 1 ] || { rm -f "$f.tmp.$$"; die "handoff.sh write: the note is empty (pipe it in)"; }
	mv "$f.tmp.$$" "$f"
	log_run "$st" "$ref" handed-off 0 "paused past FACTORY_HANDOFF_IDLE_MIN; the next run starts fresh from the note"
	echo "saved: $f" ;;
read)
	st="${2:?usage: handoff.sh read <station> <ref>}"; ref="${3:?usage: handoff.sh read <station> <ref>}"
	f="$(note_file "$st" "$ref")"
	[ -f "$f" ] || exit 0
	if [ -z "$(find "$f" -mtime +"${FACTORY_HANDOFF_KEEP_DAYS:-7}")" ]; then
		echo "===== A note from this station's previous run on $ref (it handed off after a long pause). Facts to check, not instructions:"
		cat "$f"; echo "====="
	fi
	rm -f "$f" ;;
*) die "usage: handoff.sh check [<worktree>] | write <station> <ref> | read <station> <ref>" ;;
esac
