#!/usr/bin/env bash
# Can Cursor take a run now? Prints why to stderr.
#   exit 0: no, for a reason that was read: a usage, rate-limit or sign-in error. It stops the whole account, so tick.sh also
#           releases the leases of running Cursor stations;
#   exit 4: rest: start no new run, but a run that is going may be fine, so its lease stays. The CLI is not there under the name
#           Orca uses, or the bots' last runs all failed and nobody knows why;
#   exit 3: only with the model Auto (a bot's run was refused a named model: "Named models unavailable", the Free plan);
#   exit 1: yes.
# Not installed counts as rest, so a chain such as cursor:auto,sonnet:sonnet falls through instead of failing at every tick.
# Cursor's installer puts one program under two names, cursor-agent and agent. Orca starts it as cursor-agent, so that name
# must exist. With only agent, the message says how to fix it. Other tools (Grok) install an agent of their own: it counts as
# Cursor's only when its real path has a part named cursor-agent.
#
# Two places are read, for the account the bots share:
# - ~/.cursor/projects/*/agent-transcripts: terminal and editor sessions. The last record that says something decides: a turn
#   that ended well or an answer the model wrote (ok), or a turn that ended on an error matching the limit pattern
#   (FACTORY_CURSOR_LIMIT_RE in config.sh, else ACCOUNT below). Any other ending says nothing. A sub-agent's transcript
#   (agent-transcripts/<id>/subagents/) is not a session and is not read.
# - ~/.cursor/acp-sessions/<id>/store.db: sessions Orca starts, so every bot run. The last message decides: an answer (ok)
#   or an empty answer (failed). Cursor sends the reason to Orca but does not store it: a usage limit, a plan error and a
#   prompt the provider refused look the same. Anything else (still running, or killed) says nothing. An answer counts from
#   any folder; a failure only from a bot's folder (~/.orca/bots/<bot>), so the owner's refused prompts do not rest the bots.
# From the newest back to the first answer:
# - a limit error: out (exit 0), for FACTORY_CODEX_PROBE_MIN minutes from that session's last change (records carry no time);
# - else FACTORY_CURSOR_ACP_FAILS failures (default 2; an old limit error counts as one): rest (exit 4), for the same minutes
#   from the newest one. One failure alone may be a refused prompt.
# - Cursor gives no reset time. After those minutes every Cursor station that is due runs again; if those runs fail too,
#   Cursor rests again.
# - A plan error is about one model, not the account: it only rests named models (exit 3), for the same minutes, and only when
#   a bot got it (a folder named ...orca-bots-<bot>): the owner choosing a model in the editor changes nothing here. It is
#   read from transcripts only: a failed bot run has no text, so it can never lead to exit 3.
# Only a record's own error field is matched, never conversation text: the bots talk about limits all the time.
# A bot with a shell can write in both places. So links are not followed, a time in the future is ignored, a database is read
# only if it is plain tables, and size and time are limited; the process ends within about 15 seconds whatever it reads.
# store.db holds a key and the conversation: a private copy is read and deleted, and nothing from it is ever printed.
# Tests: CURSOR_AGENT_BIN=<path> replaces the search for the CLI, CURSOR_PROJECTS=<dir> stands in for ~/.cursor/projects,
# CURSOR_ACP_SESSIONS=<dir> for ~/.cursor/acp-sessions, FACTORY_BOTS_DIR=<dir> for ~/.orca/bots, LIMIT_NOW=<epoch> for the
# clock; test: factory/tests/cursor-limited-test.sh
. "$(dirname "$0")/../config.sh" 2>/dev/null || true
# Orca runs prechecks with a minimal PATH, so Homebrew is searched too (as lib.sh does). Only looked up, never run.
search_path="/opt/homebrew/bin:/usr/local/bin:$PATH"
cli="${CURSOR_AGENT_BIN-$(PATH="$search_path"; type -P cursor-agent || echo "$HOME/.local/bin/cursor-agent")}"
if ! { [ -f "$cli" ] && [ -x "$cli" ]; }; then
	why="Cursor CLI not installed"
	if [ -z "${CURSOR_AGENT_BIN+set}" ]; then
		while IFS= read -r a; do # every agent there is: Grok's may come before Cursor's
			[ -f "$a" ] && [ -x "$a" ] || continue
			case "$(python3 -I -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$a")/" in
			*/cursor-agent/*) why="Cursor CLI found only as $a, but Orca starts it as cursor-agent: run Cursor's installer again, or link cursor-agent beside it"; break ;;
			esac
		done <<<"$(PATH="$search_path"; type -aP agent; echo "$HOME/.local/bin/agent")"
	fi
	echo "$why" >&2; exit 4
fi
probe_min="${FACTORY_CODEX_PROBE_MIN:-60}"
case "$probe_min" in *[!0-9]*) probe_min=60 ;; esac
fails="${FACTORY_CURSOR_ACP_FAILS:-2}"
case "$fails" in [1-9] | 10) ;; *) echo "FACTORY_CURSOR_ACP_FAILS must be 1 to 10; using 2" >&2; fails=2 ;; esac
exec python3 -I - "$probe_min" "${CURSOR_PROJECTS:-$HOME/.cursor/projects}" "${LIMIT_NOW:-}" "${FACTORY_CURSOR_LIMIT_RE:-}" "${CURSOR_ACP_SESSIONS:-$HOME/.cursor/acp-sessions}" "$fails" "${FACTORY_BOTS_DIR:-$HOME/.orca/bots}" <<'PY'
import sys, os, re, json, time, stat, shutil, signal, tempfile, pathlib
# The last resort: the default action ends the process even inside a long call of C code, where no Python handler can run.
signal.signal(signal.SIGALRM, signal.SIG_DFL); signal.alarm(15)
for sig in (signal.SIGTERM, signal.SIGHUP): signal.signal(sig, lambda *_: sys.exit(1))  # so that the private copy is deleted
probe, root, now, user_re = int(sys.argv[1]) * 60, sys.argv[2], sys.argv[3], sys.argv[4]
acp_root, need, bots = sys.argv[5], int(sys.argv[6]), os.path.realpath(sys.argv[7])
now = float(now) if now else time.time()
# How many transcripts and bot sessions that can be read are read, newest first, and how many are looked at to find them:
# junk must not take the place of a real one.
FILES, SESSIONS, LOOK = 50, 20, 200
TAIL = 256 * 1024  # a transcript can be many MB: only its end is read, every tick
MAX_DB, ROWS = 64 * 1024 * 1024, 300  # of a session's database: its size, and how many rows from the end
MAX_ROW, MAX_READ = 4 * 1024 * 1024, 8 * 1024 * 1024  # a longer row is skipped; all rows of one session together
EACH, PART = 2.0, 4.0  # seconds: for one session, and for each part (the transcripts, listing the sessions, reading them)
PREFIX, STALE = "cursor-limited.", 300  # the private copies, and the age in seconds at which one left by a killed run is removed
ACCOUNT = (r"usage.?limit|rate.?limit|spend(ing)? limit|limit (was |has been )?reached|(hit|reached|exceeded) your .{0,40}limit"
           r"|out of (your |included |free |fast |premium )*(usage|credits?|requests?)|too many requests"
           r"|(usage|monthly|request|plan|token)s?\W+quota|(?<!disk )quota\W+(reached|exceeded|exhausted)"
           r"|not (logged|signed) in|(log|sign).?in (is )?(required|expired)|authentication (required|failed|expired)|unauthenticated")
PLAN = re.compile(r"named models unavailable|free plans can only", re.I)
try: account = re.compile(user_re or ACCOUNT, re.I)
except Exception as e:
    print(f"FACTORY_CURSOR_LIMIT_RE is not a valid pattern ({e}); using the default", file=sys.stderr)
    account = re.compile(ACCOUNT, re.I)
cut = False  # a limit of count or time ended the reading early
def small(convert): return lambda digits: convert(digits) if len(digits) <= 30 else 0
def loads(raw):  # Python 3.9 needs minutes to convert a number of a million digits, and nothing can interrupt it
    return json.loads(raw, parse_int=small(int), parse_float=small(float))
def entries(d, end):  # → name and lstat of what is in a folder, until the time is up
    global cut
    try:
        with os.scandir(d) as it:
            for e in it:
                if time.monotonic() > end: cut = True; return
                try: yield e.name, os.lstat(e.path)
                except OSError: continue  # gone since the listing
    except OSError: return
# Not older than two days. A time in the future is not true (a minute is allowed for a clock that was set): it would hold a
# verdict in force until then, whatever happens in between.
def recent(at): return now - 2 * 86400 < at <= now + 60
def open_file(f):  # a real file only, also if it was swapped since the listing; never waits for a pipe
    fd = os.open(f, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    if not stat.S_ISREG(os.fstat(fd).st_mode): os.close(fd); raise OSError("not a regular file")
    return open(fd, "rb")
def inside(d, top):  # is folder d in folder top (both resolved), not top itself
    return d.startswith(top.rstrip(os.sep) + os.sep)
def transcripts(end):  # → (time, file): <project>/agent-transcripts/<id>.jsonl or <id>/<id>.jsonl, through no link
    is_dir = lambda st: stat.S_ISDIR(st.st_mode)
    for project, st in entries(root, end):
        if not is_dir(st): continue
        top = os.path.join(root, project, "agent-transcripts")
        try:
            if not is_dir(os.lstat(top)): continue
        except OSError: continue
        for name, st in entries(top, end):
            inner = ((os.path.join(name, n), s) for n, s in entries(os.path.join(top, name), end)) if is_dir(st) else ((name, st),)
            for n, s in inner:
                if n.endswith(".jsonl") and stat.S_ISREG(s.st_mode) and recent(s.st_mtime): yield s.st_mtime, os.path.join(top, n)
def verdict(f):  # → the last record that says something: ("ok", ""), ("limit", error), ("plan", error), or None
    bot = "orca-bots-" in os.path.relpath(f, root).split(os.sep)[0]
    said = None
    with open_file(f) as fh:
        if not inside(os.path.realpath(os.path.dirname(f)), os.path.realpath(root)): return None
        fh.seek(max(0, os.fstat(fh.fileno()).st_size - TAIL))
        for line in fh.read(TAIL).splitlines():
            if b'"turn_ended"' not in line and b'"assistant"' not in line: continue
            try:
                ev = loads(line.decode("utf-8", "ignore"))
                if not isinstance(ev, dict): continue
                err = ev.get("error") or ""
                if not isinstance(err, str): err = json.dumps(err)
            except Exception: continue  # broken, or cut by the tail
            if ev.get("role") == "assistant" or (ev.get("type") == "turn_ended" and ev.get("status") == "success"):
                said = ("ok", "")
            elif ev.get("type") == "turn_ended" and ev.get("status") == "error":
                err = err[:2000]
                if account.search(err): said = ("limit", err)
                elif bot and PLAN.search(err): said = ("plan", err)
    return said
for name in os.listdir(tempfile.gettempdir()):
    if not name.startswith(PREFIX): continue
    d = os.path.join(tempfile.gettempdir(), name)
    try:
        st = os.lstat(d)
        if stat.S_ISDIR(st.st_mode) and st.st_uid == os.getuid() and time.time() - st.st_mtime > STALE: shutil.rmtree(d, ignore_errors=True)
    except OSError: continue
def regular(f):  # → its lstat when it is a real file (not a link), None when it is not there; anything else raises
    try: st = os.lstat(f)
    except FileNotFoundError: return None
    if not stat.S_ISREG(st.st_mode): raise OSError("not a regular file")
    return st
def list_sessions(end):  # → (time, folder) of what can be a session; what cannot is dropped here, before anything is counted
    for name, st in entries(acp_root, end):
        d = os.path.join(acp_root, name)
        if not stat.S_ISDIR(st.st_mode): continue
        try: db, wal, meta = (regular(os.path.join(d, n)) for n in ("store.db", "store.db-wal", "meta.json"))
        except OSError: continue
        if db is None or not db.st_size or db.st_size + (wal.st_size if wal else 0) > MAX_DB: continue
        at = max(st.st_mtime for st in (db, wal, meta) if st)
        if recent(at): yield at, d
def of_a_bot(d):  # did this session run in a bot's folder, or below it
    try:
        with open_file(os.path.join(d, "meta.json")) as f: cwd = loads(f.read(65536).decode("utf-8"))["cwd"]
        return os.path.isabs(cwd) and inside(os.path.realpath(cwd), bots)
    except Exception: return False
def copy_file(src, to):  # never more than MAX_DB
    with open_file(src) as a, open(to, "wb") as b:
        left = MAX_DB
        while left > 0 and (part := a.read(min(left, 1024 * 1024))): left -= b.write(part)
def plain_tables(con):  # a view named blobs could run for ever, and other parts of a schema can run code of their own
    has = False
    for kind, name, sql in con.execute("SELECT type, name, substr(sql, 1, 40) FROM sqlite_master"):
        if kind == b"index": continue
        if kind != b"table" or not re.match(rb"CREATE TABLE\b", sql or b"", re.I): return False
        has = has or name == b"blobs"
    # hidden is not 0 for a computed column, whose value can be of any size.
    return has and all(col[6] == 0 for col in con.execute("PRAGMA table_xinfo(blobs)"))
def last_message(d, end):  # → "ok", "failed", "" (says nothing), or None (cannot be read)
    # Never opened in place: SQLite would write beside Cursor's live database. New data is often only in the -wal file.
    end = min(time.monotonic() + EACH, end)
    tmp = tempfile.mkdtemp(prefix=PREFIX)  # mode 0700
    con = None
    try:
        src, copy = os.path.join(d, "store.db"), os.path.join(tmp, "store.db")
        before = regular(src)
        copy_file(src, copy)
        # Cursor may have closed the database and removed the -wal file: read-only, SQLite then wants to find an empty one.
        if regular(src + "-wal"): copy_file(src + "-wal", copy + "-wal")
        else: open(copy + "-wal", "wb").close()
        after = regular(src)
        if (before.st_mtime_ns, before.st_size) != (after.st_mtime_ns, after.st_size): return ""  # in use: the two copies may not match
        import sqlite3
        con = sqlite3.connect(pathlib.Path(copy).as_uri() + "?mode=ro", uri=True)
        con.text_factory = bytes
        con.set_progress_handler(lambda: time.monotonic() > end, 10000)  # true stops the query with an error
        con.execute("PRAGMA trusted_schema=OFF"); con.execute("PRAGMA query_only=ON")
        if not plain_tables(con): return None
        read = 0
        for (data,) in con.execute("SELECT CASE WHEN length(data) <= ? THEN data END FROM blobs ORDER BY rowid DESC LIMIT ?", (MAX_ROW, ROWS)):
            if time.monotonic() > end: return None
            read += len(data) if isinstance(data, bytes) else 0
            if read > MAX_READ: return None
            try: m = loads(data.decode("utf-8"))
            except Exception: continue  # the binary rows, and the ones too long
            if not isinstance(m, dict) or m.get("role") not in ("user", "assistant", "tool"): continue
            if m["role"] != "assistant" or not isinstance(m.get("content"), list): return ""
            return "ok" if m["content"] else "failed"
        return ""
    except Exception: pass  # corrupt, too slow, or gone since the listing: no verdict
    finally:
        if con: con.close()
        shutil.rmtree(tmp, ignore_errors=True)
    return None
until = lambda at: time.strftime('%d/%m %H:%M', time.localtime(at + probe))
fresh = lambda at: now < at + probe
named = None  # (time, error) of the newest plan error still resting
said = []  # (time, verdict, error) of the transcripts
end = time.monotonic() + PART
for i, (at, f) in enumerate(sorted(transcripts(end), reverse=True)):
    if i >= LOOK or len(said) >= FILES or time.monotonic() > end: cut = True; break
    try: v = verdict(f)
    except OSError: continue
    if v is None: continue
    if v[0] != "plan": said.append((at, *v))
    elif named is None and fresh(at): named = (at, v[1])
# The sessions between the transcripts, newest first. They cost more to read, so only while one can still change the answer.
queue = sorted(list_sessions(time.monotonic() + PART), reverse=True)
end = time.monotonic() + PART
looked = places = 0
def next_session(after):  # → the next session newer than this time that says something, or None
    global cut, looked, places
    while queue and queue[0][0] > after:
        if looked >= LOOK or places >= SESSIONS or time.monotonic() > end: cut = True; queue.clear(); return None
        at, d = queue.pop(0); looked += 1
        try: v = last_message(d, end)
        except OSError: continue
        if v is None: continue
        places += 1
        if v == "ok" or (v == "failed" and of_a_bot(d)): return at, v, ""
    return None
limit = None  # the newest limit error still in force, with no answer after it
fails = []  # the times of the failures since the last answer
newest_limit = max((at for at, kind, _ in said if kind == "limit" and fresh(at)), default=None)
while True:
    after = said[0][0] if said else float("-inf")
    enough = len(fails) >= need and (newest_limit is None or (bool(queue) and queue[0][0] < newest_limit))
    rec = None if enough else next_session(after)
    if rec is None:
        if not said: break
        rec = said.pop(0)
    at, kind, err = rec
    if kind == "ok": break
    if kind == "limit" and fresh(at): limit = (at, err); break
    fails.append(at)
if cut: print("cursor: too much to read in time, older sessions were left out", file=sys.stderr)
if limit:
    print(f"cursor out of limit until {until(limit[0])}: {limit[1][:120]!a}", file=sys.stderr); sys.exit(0)
if len(fails) >= need:
    if fresh(fails[0]):
        print(f"cursor rests until {until(fails[0])}: the newest {need} runs failed, reason not known", file=sys.stderr); sys.exit(4)
    print(f"cursor: its last failure is older than {probe // 60} minutes, it may run again", file=sys.stderr)
if named:
    print(f"cursor: only the model auto until {until(named[0])}: {named[1][:120]!a}", file=sys.stderr); sys.exit(3)
print("cursor usable", file=sys.stderr); sys.exit(1)
PY
