#!/usr/bin/env bash
# Tests cursor-limited.sh on made-up Cursor transcripts (CURSOR_PROJECTS), made-up bot sessions (CURSOR_ACP_SESSIONS), a fixed
# clock (LIMIT_NOW) and a fake cursor-agent that is never run (CURSOR_AGENT_BIN), and lane.sh's cursor label. Run when either changes: bash factory/tests/cursor-limited-test.sh
set -u
unset FACTORY_REPO_ROOT FACTORY_LEDGER_SHA FACTORY_STATE_DIR FACTORY_CLEANUP_MAIN GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR FACTORY_CURSOR_LIMIT_RE FACTORY_CURSOR_ACP_FAILS
cd "$(dirname "$0")/../.." || exit 1
T="$(mktemp -d)" && [ -n "$T" ] && [ -d "$T" ] || { echo "setup failed: mktemp -d" >&2; exit 2; }
trap 'chmod -R u+rwX "$T"; rm -rf "$T"' EXIT
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; fails=$((fails + 1)); fi; }
now=1796500000 # a fixed clock
printf '#!/bin/sh\ntouch "%s/ran"\n' "$T" >"$T/cursor-agent"; chmod +x "$T/cursor-agent"
mkdir -p "$T/tmp" "$T/bots/big-head/work"
export CURSOR_PROJECTS="$T/p" CURSOR_ACP_SESSIONS="$T/s" LIMIT_NOW=$now CURSOR_AGENT_BIN="$T/cursor-agent" TMPDIR="$T/tmp" FACTORY_BOTS_DIR="$T/bots"
user='{"role":"user","message":{"content":[{"type":"text","text":"go"}]}}'
said() { printf '{"role":"assistant","message":{"content":[{"type":"text","text":"%s"}]}}' "$1"; }
ok='{"type":"turn_ended","status":"success"}'
err() { printf '{"type":"turn_ended","status":"error","error":"%s"}' "$1"; }
file() { # file <path under projects> <minutes old> <line...>
	local f="$T/p/$1" m="$2"; shift 2
	mkdir -p "$(dirname "$f")"; printf '%s\n' "$@" >"$f"; touch -t "$(date -r $((now - m * 60)) +%Y%m%d%H%M.%S)" "$f"
}
reset() { rm -rf "$T/p" "$T/s"; mkdir -p "$T/p" "$T/s"; }
# session <name> <minutes old> <message...>: a bot session as Cursor leaves it: a WAL database copied while its writer still has
# it open, so every row is only in store.db-wal. Messages: ctx, user, ok, tool, failed. PLAIN=1: all rows in store.db, no -wal.
# It ran in a bot's folder; CWD=<folder> for another one.
cat >"$T/session.py" <<'EOF'
import json, os, shutil, sqlite3, sys, tempfile
out, at, plain, kinds = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4:]
text = lambda t: [{"type": "text", "text": t}]
shapes = {"ctx": {"role": "user", "content": "<user_info>context</user_info>"}, "user": {"role": "user", "content": text("go")},
	"ok": {"role": "assistant", "id": "1", "content": text("done")}, "failed": {"role": "assistant", "content": [], "id": "1"},
	"tool": {"role": "tool", "id": "t", "content": [{"type": "tool-result", "toolName": "Shell", "result": "Exit code: 0"}]}}
os.makedirs(out, exist_ok=True)
work = tempfile.mkdtemp()
con = sqlite3.connect(work + "/store.db")
if not plain: con.execute("PRAGMA journal_mode=WAL"); con.execute("PRAGMA wal_autocheckpoint=0")
con.execute("CREATE TABLE blobs (id TEXT PRIMARY KEY, data BLOB)"); con.execute("CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT)")
con.execute("INSERT INTO meta VALUES ('0', ?)", (json.dumps({"agentId": "x", "blobEncryptionKey": "KEEP-OUT"}).encode().hex(),))
rows = [json.dumps({"role": "system", "content": "rules"}).encode()]
for k in kinds: rows += [json.dumps(shapes[k]).encode(), b"\x0a\x20\xff\xfe" + k.encode()]  # a binary row after each message
con.executemany("INSERT INTO blobs VALUES (?, ?)", [(str(i), r) for i, r in enumerate(rows)])
con.commit()
for n in ("store.db", "store.db-wal"):
	if os.path.exists(work + "/" + n): shutil.copyfile(work + "/" + n, out + "/" + n)
con.close(); shutil.rmtree(work)
with open(out + "/meta.json", "w") as f: json.dump({"schemaVersion": 1, "cwd": os.environ["CWD"]}, f)
for n in os.listdir(out): os.utime(out + "/" + n, (at, at))
EOF
session() { local d="$T/s/$1" m="$2"; shift 2; rm -rf "$d"; CWD="${CWD-$T/bots/big-head}" python3 -I "$T/session.py" "$d" $((now - m * 60)) "${PLAIN:-}" "$@"; }
aged() { touch -t "$(date -r $((now - $1 * 60)) +%Y%m%d%H%M.%S)" "${@:2}"; }
rc() { local r=0; factory/bin/cursor-limited.sh 2>"$T/err" || r=$?; echo "$r"; }
A=proj/agent-transcripts/a/a.jsonl B=proj2/agent-transcripts/b/b.jsonl FLAT=proj/agent-transcripts/f.jsonl
BOT=Users-me-orca-bots-big-head/agent-transcripts/c/c.jsonl # a bot's own folder (~/.orca/bots/big-head)
plan="Named models unavailable Free plans can only use Auto. Switch to Auto or upgrade plans to continue."
limit="You've hit your usage limit"

reset; check "CLI missing: rest" "4 1" "$(CURSOR_AGENT_BIN="$T/none" rc) $(grep -cx 'Cursor CLI not installed' "$T/err")"
check "CLI not executable: rest" 4 "$(CURSOR_AGENT_BIN=/etc/hosts rc)"
# The real search, with a home and a PATH of our own (skipped where Homebrew's folders really hold one of the names).
if [ ! -e /opt/homebrew/bin/cursor-agent ] && [ ! -e /usr/local/bin/cursor-agent ] && [ ! -e /opt/homebrew/bin/agent ] && [ ! -e /usr/local/bin/agent ]; then
	L="$T/home/.local/bin" V="$T/home/.local/share/cursor-agent/versions/2026.01.02-abc"
	mkdir -p "$L" "$V" "$T/path" "$T/grok/bin"; cp "$T/cursor-agent" "$V/"; cp "$T/cursor-agent" "$T/grok/bin/agent-1.0"
	real() { (unset CURSOR_AGENT_BIN; HOME="$T/home" PATH="$1/usr/bin:/bin:$(dirname "$(command -v python3)")"; export HOME PATH; rc); }
	why() { if grep -qx 'Cursor CLI not installed' "$T/err"; then echo none; elif grep -q "starts it as cursor-agent: run Cursor's installer again, or link cursor-agent" "$T/err"; then echo hint; else echo other; fi; }
	check "search: nowhere → rest" "4 none" "$(real "") $(why)"
	ln -s ../../../grok/bin/agent-1.0 "$L/agent"; check "search: only another tool's agent → not installed" "4 none" "$(real "") $(why)"
	ln -s "$V/cursor-agent" "$T/path/agent"; check "search: only Cursor's agent, on PATH → out, with the fix" "4 hint" "$(real "$T/path:") $(why)"
	rm "$L/agent"; ln -s "$T/path/agent" "$L/agent"; check "search: only Cursor's agent, in ~/.local/bin, through two links → out, with the fix" "4 hint" "$(real "") $(why)"
	ln -s "$T/grok/bin/agent-1.0" "$T/grok/bin/agent"; check "search: another tool's agent first on PATH, Cursor's after it → the fix" "4 hint" "$(real "$T/grok/bin:") $(why)"
	ln -s "$T/gone" "$L/cursor-agent"; check "search: cursor-agent is a broken link → the fix" "4 hint" "$(real "") $(why)"
	rm "$L/cursor-agent"; ln -s "$V/cursor-agent" "$L/cursor-agent"; check "search: both names in ~/.local/bin → usable" 1 "$(real "")"
	check "search: both names, another tool's agent first on PATH → usable" 1 "$(real "$T/grok/bin:")"
	rm "$L/cursor-agent" "$L/agent" "$T/path/agent"
	cp "$T/cursor-agent" "$T/path/"; check "search: cursor-agent on PATH → usable" 1 "$(real "$T/path:")"
else echo "skip the search for the CLI: Homebrew's folder holds an agent or cursor-agent"
fi
check "CLI present, no transcripts: usable" 1 "$(rc)"
rm -rf "$T/p"; check "no projects folder: usable" 1 "$(rc)"

reset; file $A 10 "$user" "$(err "$limit")"; check "fresh limit error: out" 0 "$(rc)"
file $A 59 "$(err "$limit")"; check "limit error inside the probe time: out" 0 "$(rc)"
file $A 61 "$(err "$limit")"; check "limit error older than the probe time: usable" 1 "$(rc)"
file $A 10 "$(err "$limit")"; file $B 5 "$user" "$(said hi)" "$ok"; check "a newer file ending in success: usable" 1 "$(rc)"
file $B 20 "$ok"; check "an older success does not hide the error: out" 0 "$(rc)"
file $B 1 "$user"; check "a newer file with no ended turn yet decides nothing: out" 0 "$(rc)"
reset; file $A 5 "$(err "$limit")" "$user" "$ok"; check "error then success in one file: usable" 1 "$(rc)"
file $A 5 "$ok" "$user" "$(err "$limit")"; check "success then error in one file: out" 0 "$(rc)"
file $A 5 "$(err "$limit")" "$user" "$(said working)"; check "answering again after the error: usable" 1 "$(rc)"
reset; file $A 5 "$(err "Connection lost")"; check "an error that is not a limit: usable" 1 "$(rc)"
file $A 5 "$user" "$(said "$limit, rate limit, quota")" "$ok"; check "limit words only in the conversation: usable" 1 "$(rc)"
file $A 5 "$(said "$limit \\\"turn_ended\\\"")" "$(err "Connection lost")"; check "limit words in the conversation, another error: usable" 1 "$(rc)"
for m in "RATE LIMIT exceeded" "You are out of usage" "Monthly quota exceeded" "You have reached your monthly limit" "Spend limit reached"; do
	file $A 5 "$(err "$m")"; check "limit text: $m" 0 "$(rc)"
done
# Another failure says nothing about the limit: the next older transcript is asked. Only a turn that worked clears it.
reset; file $A 10 "$(err "$limit")"; file $B 2 "$(err "Connection lost")"; check "a newer error of another kind does not hide the limit: out" 0 "$(rc)"
file $B 2 '{"type":"turn_ended","status":"cancelled"}'; check "a newer cancelled turn does not hide the limit: out" 0 "$(rc)"
file $B 2 "$ok"; check "a newer turn that worked does: usable" 1 "$(rc)"
# Inside one transcript too, the last record that says something decides.
reset; file $A 5 "$(err "$limit")" "$user" "$(err "Connection lost")"; check "a limit, then another error in the same file: out" 0 "$(rc)"
file $A 30 "$(err "$limit")"; file $B 2 "$user" "$(said hi)" "$ok" "$user" "$(err "Connection lost")"
check "a newer file that worked and then lost its connection: usable" 1 "$(rc)"
file $B 2 "$user" "$(said "on it")"; check "a newer file answering, its turn not ended yet: usable" 1 "$(rc)"
reset; file $A 5 "$(err "Disk quota exceeded")"; check "a disk quota is not a usage limit: usable" 1 "$(rc)"
for m in "Authentication required" "You are not logged in" "Sign-in expired"; do
	file $A 5 "$(err "$m")"; check "signed out counts as out: $m" 0 "$(rc)"
done
# A plan error (a model the plan lacks) is about one model: exit 3, "only auto", never "out". It counts in a bot's own
# transcript only, not in the owner's editor sessions, and a run that worked elsewhere does not clear it.
reset; file $BOT 5 "$(err "$plan")"; check "plan error in a bot's folder: only auto" "3 1" "$(rc) $(grep -c 'only the model auto' "$T/err")"
file $B 2 "$user" "$(said hi)" "$ok"; check "a newer run that worked does not clear the plan error: only auto" 3 "$(rc)"
file $BOT 61 "$(err "$plan")"; check "plan error older than the probe time: usable" 1 "$(rc)"
file $BOT 5 "$(err "$plan")" "$user" "$(said "now on auto")"; check "the same bot answering again after it: usable" 1 "$(rc)"
reset; file $BOT 5 "$(err "$plan")"; file $A 3 "$(err "$limit")"; check "a plan error and a usage limit: out" 0 "$(rc)"
reset; file $A 5 "$(err "$plan")"; check "plan error in the owner's own folder: usable" 1 "$(rc)"
file $BOT 10 "$(err "$limit")"; check "the owner's plan error does not hide a bot's usage limit: out" 0 "$(rc)"
reset; file $A 5 "$(err "$limit")"; check "a usage limit counts wherever it was hit: out" 0 "$(rc)"
reset; file $A 5 "$(err "$plan")"; check "the owner's own pattern is asked of every transcript: out" 0 "$(FACTORY_CURSOR_LIMIT_RE='named models' rc)"

reset; file $FLAT 5 "$(err "$limit")"; check "flat layout: out" 0 "$(rc)"
file $A 2 "$ok"; check "flat and nested, newest decides: usable" 1 "$(rc)"
SUB=proj/agent-transcripts/s/subagents/x.jsonl # a sub-agent's file, also written by a bot session, is no session
reset; file $SUB 5 "$(err "$limit")"; check "a limit error in a sub-agent's file is not read: usable" 1 "$(rc)"
file $A 10 "$(err "$limit")"; file $SUB 5 "$ok"; check "a sub-agent's success does not clear a limit: out" 0 "$(rc)"
reset; file $A 5 "$(err "$limit")" '{"type":"turn_ended","sta' 'not json' '[1]' '"turn_ended"' $'\xff\xfe"turn_ended"'
check "broken lines are skipped: out" 0 "$(rc)"
file $B 2 "$ok"; chmod 000 "$T/p/$B"; [ -r "$T/p/$B" ] || check "an unreadable newer file is skipped: out" 0 "$(rc)"
mkdir -p "$T/p/proj/agent-transcripts/d/d.jsonl"; ln -s /nowhere "$T/p/proj/agent-transcripts/dangling.jsonl"
check "a folder and a dangling link named .jsonl: no crash, out" 0 "$(rc)"
reset; { python3 -I -c 'print("{\"role\":\"user\",\"x\":\"" + "y" * 3000000 + "\"}")'; err "$limit"; echo; } >"$T/big"
file $A 5 "$(cat "$T/big")"; check "a 3 MB transcript: its end is read" 0 "$(rc)"

reset; file $A 5 "$(err "Boom 42")"; check "custom pattern: out" 0 "$(FACTORY_CURSOR_LIMIT_RE='boom [0-9]+' rc)"
file $A 5 "$(err "$limit")"; check "custom pattern replaces the default: usable" 1 "$(FACTORY_CURSOR_LIMIT_RE='boom' rc)"
check "invalid pattern: the default is used, and said" "0 1" "$(FACTORY_CURSOR_LIMIT_RE='boom(' rc) $(grep -c 'FACTORY_CURSOR_LIMIT_RE is not a valid pattern' "$T/err")"

# Bot sessions (~/.cursor/acp-sessions): the last message decides, and one failure alone is not enough.
rm -rf "$T/p" "$T/s"; check "no session folders at all: usable" 1 "$(rc)"
reset; session a 5 ctx user failed; check "one failed bot run: usable" 1 "$(rc)"
session b 10 ctx user tool failed; check "two failed bot runs in a row: rest" "4 1" "$(rc) $(grep -c 'the newest 2 runs failed' "$T/err")"
check "nothing from the database is printed" 0 "$(grep -c 'KEEP-OUT\|4b4545502d4f5554\|go\|context' "$T/err")"
rm "$T/s/a/store.db-wal" "$T/s/b/store.db-wal"; check "(their rows were only in store.db-wal)" 1 "$(rc)"
PLAIN=1 session a 5 user failed; PLAIN=1 session b 10 user failed; check "the same with every row in store.db: rest" 4 "$(rc)"
reset; for n in a b; do session $n 5 user failed; python3 -I -c 'import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); c.execute("PRAGMA wal_checkpoint(TRUNCATE)"); c.close()' "$T/s/$n/store.db"; rm -f "$T/s/$n/store.db-wal"; aged 5 "$T/s/$n/store.db"; done
check "the same after Cursor closed the database (WAL mode, no -wal file): rest" 4 "$(rc)"
session a 5 user failed; session b 10 user failed; session c 2 ctx user tool ok; check "failed, failed, then a newer answer: usable" 1 "$(rc)"
session c 7 user ok; check "failed, answer, failed: usable" 1 "$(rc)"
session c 2 ctx user; check "a newer run with no answer yet says nothing: rest" 4 "$(rc)"
session c 2 user ok tool; check "a newer run in the middle of a tool call says nothing: rest" 4 "$(rc)"
session c 2 user ok user failed; check "a run that answered and then failed counts as failed: rest" 4 "$(rc)"
reset; session a 61 user failed; session b 70 user failed; check "two failures older than the probe time: usable" 1 "$(rc)"
session c 5 user failed; check "the retry run failed too: rest for another window" 4 "$(rc)"
session c 5 user ok; check "the retry run answered: usable" 1 "$(rc)"
reset; session a 5 user; check "a session with only a user message: usable" 1 "$(rc)"
session b 9 user failed; check "a session with only a user message is not a failure" 1 "$(rc)"
reset; session a 5 user failed; session b 4000 user failed; check "a failure from more than two days ago is not read: usable" 1 "$(rc)"
# The time of a session is its newest file.
reset; session a 90 user failed; session b 90 user failed; aged 5 "$T/s/a/store.db-wal"; check "store.db-wal is the newest file: rest" 4 "$(rc)"
aged 90 "$T/s/a/store.db-wal"; aged 5 "$T/s/a/meta.json"; check "meta.json is the newest file: rest" 4 "$(rc)"
# Together with the transcripts, in order of time.
reset; file $A 10 "$(err "$limit")"; session a 5 user ok; check "a bot run answered after a limit error: usable" 1 "$(rc)"
session a 20 user ok; check "a limit error after a bot run answered: out" 0 "$(rc)"
session a 5 user failed; check "a limit error, then a failed bot run: out" 0 "$(rc)"
file $A 10 "$ok"; check "a transcript that worked, then one failed bot run: usable" 1 "$(rc)"
reset; session a 5 user failed; session b 6 user failed; file $A 2 "$ok"; check "the owner's own session worked after two failures: usable" 1 "$(rc)"
file $A 2 "$(err "Connection lost")"; check "another error after two failures says nothing: rest" 4 "$(rc)"
reset; file $BOT 5 "$(err "$plan")"; session a 2 user ok; check "a bot run that answered does not clear the plan error: only auto" 3 "$(rc)"
session a 2 user failed; check "a plan error and one failed bot run: only auto" 3 "$(rc)"
session b 3 user failed; check "a plan error and two failed bot runs: rest" 4 "$(rc)"
# FACTORY_CURSOR_ACP_FAILS
reset; session a 5 user failed; check "ACP_FAILS=1: one failure is enough" 4 "$(FACTORY_CURSOR_ACP_FAILS=1 rc)"
for v in 0 11 x -1 1.5 "1 2"; do check "ACP_FAILS=$v is not valid: 2 is used, and said" "1 1" "$(FACTORY_CURSOR_ACP_FAILS="$v" rc) $(grep -c 'FACTORY_CURSOR_ACP_FAILS must be' "$T/err")"; done
session b 6 user failed; check "ACP_FAILS not valid, two failures: rest" 4 "$(FACTORY_CURSOR_ACP_FAILS=x rc)"
check "ACP_FAILS=3, two failures: usable" 1 "$(FACTORY_CURSOR_ACP_FAILS=3 rc)"
session c 7 user failed; check "ACP_FAILS=3, three failures: rest" 4 "$(FACTORY_CURSOR_ACP_FAILS=3 rc)"
# What is not a plain session folder is skipped: here it would be the second failure.
reset; session a 5 user failed; session b 6 user failed; mv "$T/s/b" "$T/b"; ln -s "$T/b" "$T/s/b"; check "a linked session folder is ignored" 1 "$(rc)"
rm "$T/s/b"; mv "$T/b" "$T/s/b"; check "(the same folder, not linked: rest)" 4 "$(rc)"
mv "$T/s/b/store.db" "$T/db"; ln -s "$T/db" "$T/s/b/store.db"; check "a linked store.db is ignored" 1 "$(rc)"
session b 6 user failed; mv "$T/s/b/store.db-wal" "$T/wal"; ln -s "$T/wal" "$T/s/b/store.db-wal"; check "a linked store.db-wal is ignored" 1 "$(rc)"
PLAIN=1 session b 6 user failed; python3 -I -c 'import os, sys; os.truncate(sys.argv[1], 65 * 1024 * 1024)' "$T/s/b/store.db"; aged 6 "$T/s/b/store.db"
check "a database over 64 MB is skipped" 1 "$(rc)"
python3 -I -c 'import os, sys; os.truncate(sys.argv[1], 60 * 1024 * 1024)' "$T/s/b/store.db"; aged 6 "$T/s/b/store.db"; check "(the same under 64 MB is read)" 4 "$(rc)"
PLAIN=1 session b 6 user failed; printf 'not a database, only text%5000s' x >"$T/s/b/store.db"; aged 6 "$T/s/b/store.db"; check "a corrupt database is ignored" 1 "$(rc)"
session b 6 user failed; printf 'not a log, only text%9000s' x >"$T/s/b/store.db-wal"; aged 6 "$T/s/b/store.db-wal"; check "a corrupt store.db-wal is ignored" 1 "$(rc)"
rm -rf "$T/s/b"; mkdir -p "$T/s/b" "$T/s/empty"; : >"$T/s/b/store.db"; aged 6 "$T/s/b/store.db"; echo x >"$T/s/file"; check "an empty database, an empty folder and a loose file: no crash" 1 "$(rc)"
session b 6 user failed; check "a good one beside them is still read: rest" 4 "$(rc)"
# A database made to hang or hurt the reader is refused, and the next sessions are still read.
hostile() { # hostile <name> <minutes old> <sql>: the rows of a run that answered, then the sql
	PLAIN=1 session "$1" "$2" user ok
	python3 -I -c 'import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); c.executescript(sys.argv[2]); c.close()' "$T/s/$1/store.db" "$3"; aged "$2" "$T/s/$1/store.db"
}
reset; session a 5 user failed; session b 6 user failed
hostile h 1 "DROP TABLE blobs; CREATE VIEW blobs(id, data) AS WITH RECURSIVE r(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM r) SELECT n, 'x' FROM r;"
SECONDS=0; check "blobs is an endless view: refused, the next sessions decide: rest" 4 "$(rc)"
hostile h 1 "CREATE TRIGGER t AFTER INSERT ON blobs BEGIN DELETE FROM meta; END;"; check "a database with a trigger: refused" 4 "$(rc)"
hostile h 1 "CREATE VIEW other AS SELECT 1;"; check "a database with another view: refused" 4 "$(rc)"
hostile h 1 "CREATE VIRTUAL TABLE v USING fts5(x);"; check "a database with a virtual table: refused" 4 "$(rc)"
hostile h 1 "DROP TABLE blobs; CREATE TABLE blobs (id TEXT, data BLOB AS (zeroblob(900000000))); INSERT INTO blobs (id) VALUES ('1');"; check "a computed data column: refused" 4 "$(rc)"
check "all five within a few seconds" yes "$([ "$SECONDS" -le 10 ] && echo yes || echo "no, $SECONDS s")"
hostile h 1 "CREATE TABLE other (x); CREATE INDEX i ON other (x);"; check "(more plain tables and an index are fine: usable)" 1 "$(rc)"
rm -rf "$T/s/h"; python3 -I -c 'import sqlite3, sys, json
c = sqlite3.connect(sys.argv[1]); c.execute("INSERT INTO blobs VALUES (?, ?)", ("big", json.dumps({"role": "user", "content": "y" * 5000000}).encode())); c.commit(); c.close()' "$T/s/a/store.db"
aged 5 "$T/s/a/"store.db*; check "a row over 4 MB is skipped: rest" 4 "$(rc)"
# A copy left by a killed run is removed: only our own real folders, and only old ones (by the real clock).
old() { touch -h -t "$(date -r $(($(date +%s) - 600)) +%Y%m%d%H%M.%S)" "$@"; }
mkdir -p "$T/keep" "$T/tmp/cursor-limited.old" "$T/tmp/cursor-limited.young" "$T/tmp/other.old"; echo x >"$T/keep/f"; echo x >"$T/tmp/cursor-limited.old/store.db"
ln -s "$T/keep" "$T/tmp/cursor-limited.old/link"; ln -s "$T/keep" "$T/tmp/cursor-limited.link"; echo x >"$T/tmp/cursor-limited.file"
old "$T/tmp/cursor-limited.old" "$T/tmp/cursor-limited.link" "$T/tmp/cursor-limited.file" "$T/tmp/other.old" "$T/keep"
rc >/dev/null; check "an old copy is removed; a link, a file, a young one and another tool's folder stay" "cursor-limited.file cursor-limited.link cursor-limited.young other.old" "$(ls "$T/tmp" | tr '\n' ' ' | sed 's/ $//')"
check "nothing behind a link is removed" x "$(cat "$T/keep/f")"
rm -rf "$T/tmp"; mkdir "$T/tmp"
# A time in the future is not true: it neither rests Cursor for years nor hides what happened since.
reset; session a -10000000 user failed; session b -10000001 user failed; check "two failures dated 19 years ahead: usable" 1 "$(rc)"
file $A -10000000 "$(err "$limit")"; check "a limit error dated 19 years ahead: usable" 1 "$(rc)"
session a 5 user failed; session b 6 user failed; session c -10000000 user ok; check "an answer dated ahead does not hide two failures: rest" 4 "$(rc)"
file $A 5 "$(err "$limit")"; file $B -3 "$ok"; check "a success dated 3 minutes ahead does not hide a limit: out" 0 "$(rc)"
reset; file $A 5 "$(err "$limit")"; session c 0 user ok; touch -t "$(date -r $((now + 30)) +%Y%m%d%H%M.%S)" "$T/s/c/meta.json"; check "half a minute ahead is a clock that was set: usable" 1 "$(rc)"
# Only a bot's failures count; an answer counts from any folder.
reset; CWD=/x session a 5 user failed; CWD=/x session b 6 user failed; check "two failures in the owner's own folder: usable" 1 "$(rc)"
session c 7 user failed; check "...and one of a bot: usable" 1 "$(rc)"
session d 8 user failed; check "...and two of a bot: rest" 4 "$(rc)"
CWD=/x session a 2 user ok; check "an answer in the owner's own folder: usable" 1 "$(rc)"
n=0; for d in "$T/bots" "$T/bots/../elsewhere" "$T/bots-other/a" bots/a "" "$T/bots/link"; do
	[ -e "$T/bots/link" ] || ln -s "$T" "$T/bots/link"
	reset; CWD="$d" session a 5 user failed; session b 6 user failed; n=$((n + $(rc)))
done; check "not a bot's folder (the bots folder itself, a way out of it, a relative path, a link out of it): usable" 6 "$n"
reset; CWD="$T/bots/big-head/work" session a 5 user failed; ln -s "$T/bots" "$T/alias"; CWD="$T/alias/dinesh" session b 6 user failed
check "below a bot's folder, and through a link to the bots folder: rest" 4 "$(rc)"
rm "$T/bots/link"; rm "$T/s/a/meta.json"; check "a failure without meta.json does not count: usable" 1 "$(rc)"
# FACTORY_CURSOR_ACP_FAILS=3 with a limit error behind one failure: the reason is known.
reset; session a 5 user failed; file $A 10 "$(err "$limit")"; check "one failure does not hide a limit error still in force, also at ACP_FAILS=3: out" 0 "$(FACTORY_CURSOR_ACP_FAILS=3 rc)"
reset; session a 5 user failed; session b 6 user failed; file $A 10 "$(err "$limit")"; check "nor do two: out" 0 "$(rc)"
session c 8 user ok; check "with an answer between them the limit is over, the failures count: rest" 4 "$(rc)"
file $A 70 "$(err "$limit")"; rm -rf "$T/s/b" "$T/s/c"; check "a failure after an old limit error: rest" 4 "$(rc)"
# Python 3.9 (/usr/bin/python3) converts a number of a million digits for minutes, and no time limit can act meanwhile.
py="$PATH"; [ ! -x /usr/bin/python3 ] || py="/usr/bin:/bin:$PATH"
bomb() { python3 -I -c 'import sys; print("{\"role\":\"system\",\"content\":[],\"type\":\"turn_ended\",\"status\":\"error\",\"n\":" + "7" * int(sys.argv[1]) + sys.argv[2] + "}")' "$@"; }
reset; session a 5 user failed; session b 6 user failed; for i in 1 2 3; do session "n$i" "$i" user; bomb 4000000 "$([ $i != 2 ] || echo .5)" >"$T/bomb"
	python3 -I -c 'import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); c.execute("INSERT INTO blobs VALUES (?, ?)", ("bomb", open(sys.argv[2], "rb").read())); c.commit(); c.close()' "$T/s/n$i/store.db" "$T/bomb"; aged "$i" "$T/s/n$i/"*; done
SECONDS=0; check "a row with a number of 4 million digits, three times: read in time, rest" "4 yes" "$(PATH="$py" rc) $([ "$SECONDS" -le 8 ] && echo yes || echo "no, $SECONDS s")"
reset; for i in 1 2 3 4 5 6 7 8 9; do bomb 260000 "" >"$T/bomb"; file "p$i/agent-transcripts/x.jsonl" "$i" "$(cat "$T/bomb")"; done
bomb 4000000 "" >"$T/bomb"; file $B 12 "$(cat "$T/bomb")"; file $A 20 "$(err "$limit")"
SECONDS=0; check "the same in transcripts: out" "0 yes" "$(PATH="$py" rc) $([ "$SECONDS" -le 8 ] && echo yes || echo "no, $SECONDS s")"
# Whatever hangs, the process ends: a pattern of the owner's that never finishes, in C code no Python handler can stop.
reset; file $A 5 "$(err "$(printf 'a%.0s' $(seq 60))b")"; SECONDS=0; r="$(FACTORY_CURSOR_LIMIT_RE='(a+)+$' rc 2>/dev/null)"
check "a hang in C code ends by itself, not as out" "yes yes" "$([ "$r" -gt 4 ] && echo yes || echo "$r") $([ "$SECONDS" -le 18 ] && echo yes || echo "no, $SECONDS s")"
# Junk does not take the places of real sessions.
junk() { mkdir -p "$T/s/$1"; echo "not a database" >"$T/s/$1/store.db"; aged "$2" "$T/s/$1/store.db"; }
reset; session a 30 user failed; session b 31 user failed; for i in $(seq 25); do junk "j$i" 3; done
for i in $(seq 25); do mkdir -p "$T/s/big$i"; python3 -I -c 'import os, sys; open(sys.argv[1], "w").close(); os.truncate(sys.argv[1], 65 * 1024 * 1024)' "$T/s/big$i/store.db"; aged 2 "$T/s/big$i/store.db"; done
check "50 newer folders with junk or too much: the failures behind them are found: rest" "4 0" "$(rc) $(grep -c 'too much to read' "$T/err")"
for i in $(seq 26 205); do junk "j$i" 3; done; check "more than 200 folders of junk: the scan ends, and says so" "1 1" "$(rc) $(grep -c 'too much to read' "$T/err")"
reset; session a 30 user failed; session b 31 user failed; python3 -I - "$T/heavy" <<'EOF'
import json, sqlite3, sys
c = sqlite3.connect(sys.argv[1]); c.execute("CREATE TABLE blobs (id TEXT PRIMARY KEY, data BLOB)")
row = json.dumps({"role": "system", "content": [[]] * 50000}).encode()
c.executemany("INSERT INTO blobs VALUES (?, ?)", ((str(i), row) for i in range(290))); c.commit()
EOF
for i in 1 2 3 4 5 6 7 8; do mkdir "$T/s/heavy$i"; cp "$T/heavy" "$T/s/heavy$i/store.db"; aged "$i" "$T/s/heavy$i/store.db"; done
SECONDS=0; check "8 newer databases of $(($(stat -f %z "$T/heavy") / 1000000)) MB do not use up the time: rest" "4 yes" "$(rc) $([ "$SECONDS" -le 8 ] && echo yes || echo "no, $SECONDS s")"; rm "$T/heavy"
reset; file $A 30 "$(err "$limit")"; for i in $(seq 60); do file "j$i/agent-transcripts/x.jsonl" 2 junk; done; check "60 newer transcripts that say nothing: the limit behind them is found: out" 0 "$(rc)"
# Transcripts are read through no link, and a pipe does not block.
mkdir -p "$T/out/agent-transcripts"; err "$limit OUTSIDE" >"$T/out/agent-transcripts/o.jsonl"; aged 5 "$T/out/agent-transcripts/o.jsonl"
reset; mkdir -p "$T/p/proj/agent-transcripts/x"; ln -s "$T/out/agent-transcripts/o.jsonl" "$T/p/proj/agent-transcripts/o.jsonl"; ln -s "$T/out/agent-transcripts/o.jsonl" "$T/p/proj/agent-transcripts/x/x.jsonl"
check "a linked transcript is not read" "1 0" "$(rc) $(grep -c OUTSIDE "$T/err")"
reset; ln -s "$T/out" "$T/p/proj"; check "a linked project folder is not read" "1 0" "$(rc) $(grep -c OUTSIDE "$T/err")"
reset; mkdir "$T/p/proj"; ln -s "$T/out/agent-transcripts" "$T/p/proj/agent-transcripts"; check "a linked agent-transcripts folder is not read" "1 0" "$(rc) $(grep -c OUTSIDE "$T/err")"
reset; mkdir "$T/p/proj"; mkdir "$T/p/proj/agent-transcripts"; ln -s "$T/out/agent-transcripts" "$T/p/proj/agent-transcripts/x"; check "a linked session folder is not read" "1 0" "$(rc) $(grep -c OUTSIDE "$T/err")"
reset; mkdir -p "$T/p/proj/agent-transcripts"; mkfifo "$T/p/proj/agent-transcripts/pipe.jsonl"; aged 1 "$T/p/proj/agent-transcripts/pipe.jsonl"; file $A 5 "$(err "$limit")"
SECONDS=0; check "a pipe in place of a transcript does not block: out" "0 yes" "$(rc) $([ "$SECONDS" -le 5 ] && echo yes || echo "no, $SECONDS s")"
rm -rf "$T/tmp"; mkdir "$T/tmp" # the run that was ended by the clock may leave a copy; the next ones remove it when it is old
# Only the newest 20 sessions are read.
reset; for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19; do session "n$i" "$i" user; done; session a 30 user failed; session b 31 user failed
check "the 21st session is not read, and that is said" "1 1" "$(rc) $(grep -c 'too much to read' "$T/err")"; rm -rf "$T/s/n1"; check "(the 20th is)" 4 "$(rc)"
# Cursor's own files stay as they were, and no copy is left.
reset; session a 5 user failed; session b 6 user failed; aged 7 "$T/s/a" "$T/s/b" "$T/s"
state() { (cd "$T/s" && find . -exec stat -f '%N %z %Fm %Fc %p' {} + | sort; find . -type f -exec shasum {} + | sort); }
was="$(state)"; r="$(rc)"; check "Cursor's folder is untouched after a run that read it" "4 same" "$r $([ "$was" = "$(state)" ] && echo same || echo changed)"
check "no temporary copy is left behind" "" "$(ls -A "$T/tmp")"

# lane.sh (stations mode): the same rule for the cursor label. Claude reads an empty folder, so it is usable.
mkdir -p "$T/claude"; export CLAUDE_PROJECTS="$T/claude"
lane() { local r=0; factory/bin/lane.sh "$@" 2>/dev/null || r=$?; echo "$r"; }
reset; file $A 5 "$(err "$limit")"; check "lane: cursor out → cursor's lane idle, opus runs" "1 0" "$(lane cursor,opus cursor) $(lane cursor,opus opus)"
reset; session a 5 user failed; session b 6 user failed; check "lane: cursor rests (exit 4) → cursor's lane idle, opus runs" "1 0" "$(lane cursor,opus cursor) $(lane cursor,opus opus)"
reset; file $BOT 5 "$(err "$plan")"; check "lane: only-auto (exit 3) is usable for a lane" "0 1" "$(lane cursor,opus cursor) $(lane cursor,opus opus)"
file $A 5 "$ok"; check "lane: cursor usable → cursor runs, opus idle" "0 1" "$(lane cursor,opus cursor) $(lane cursor,opus opus)"
check "cursor-agent was never run" no "$([ -e "$T/ran" ] && echo yes || echo no)"
[ "$fails" = 0 ] && echo PASS || { echo "FAILED: $fails"; exit 1; }
