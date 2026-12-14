#!/usr/bin/env bash
# claude-limited.sh [account|fable]: exit 0 when Claude is out of limit, exit 1 when usable (prints why to stderr).
#   account (default): the limit the whole Claude account shares, which stops every Claude model (opus, sonnet, fable):
#     the 5-hour and the weekly limit ("You've hit your 5-hour limit", "You've hit your weekly limit", "hit your limit").
#   fable: the account limit, or Fable's own limit ("You've hit your Fable limit").
# Reads rejected "rate_limit_info" records in the latest Claude Code sessions (~/.claude/projects), the account the bots share.
# - A reset time (resetsAt) in the future: out of limit until then.
# - No reset time: treated as out for FACTORY_CODEX_PROBE_MIN minutes from the record, then the model gets one retry run.
# Before this script only Fable's limit and "hit your limit" were read: the weekly limit went unseen, so Nhịp kept dispatching
# Claude runs that died at once and then all woke up together at the reset to find their work stale (03–05/12: 33 runs, ~13M tokens).
# Tests: CLAUDE_PROJECTS=<dir> stands in for ~/.claude/projects, LIMIT_NOW=<epoch> for the clock.
. "$(dirname "$0")/../config.sh" 2>/dev/null || true
kind="${1:-account}"
case "$kind" in account | fable) ;; *) echo "usage: claude-limited.sh [account|fable]" >&2; exit 2 ;; esac
probe_min="${FACTORY_CODEX_PROBE_MIN:-60}"
exec python3 -I - "$kind" "$probe_min" "${CLAUDE_PROJECTS:-$HOME/.claude/projects}" "${LIMIT_NOW:-}" <<'PY'
import sys, os, json, glob, time, datetime
kind, probe, root, now = sys.argv[1], int(sys.argv[2]) * 60, sys.argv[3], sys.argv[4]
now = float(now) if now else time.time()
ACCOUNT = ("five_hour", "seven_day")  # rateLimitType of the account-wide limits; "seven_day_overage_included" is Fable's own
files = [f for f in glob.glob(os.path.join(root, "*", "*.jsonl")) if now - os.path.getmtime(f) < 8 * 86400]
files = sorted(files, key=os.path.getmtime, reverse=True)[:200]
best = {}  # what → (time recorded, expiry time) of its newest record: Fable can be out on its own while the account is fine
for f in files:
    with open(f, errors="ignore") as fh:
        for line in fh:
            if '"rate_limit_info"' not in line or '"rejected"' not in line: continue
            try: ev = json.loads(line)
            except Exception: continue
            stack = [ev]; rli = None
            while stack:
                o = stack.pop()
                if isinstance(o, dict):
                    if isinstance(o.get("rate_limit_info"), dict): rli = o["rate_limit_info"]; break
                    stack.extend(o.values())
                elif isinstance(o, list): stack.extend(o)
            if not rli or rli.get("status") != "rejected": continue
            typ = rli.get("rateLimitType") or ""
            if typ in ACCOUNT or "weekly limit" in line or "5-hour limit" in line or "hit your limit" in line: what = "claude"
            elif "your Fable limit" in line: what = "fable"
            else: continue
            if kind == "account" and what != "claude": continue
            try: at = datetime.datetime.fromisoformat(ev.get("timestamp", "").replace("Z", "+00:00")).timestamp()
            except Exception: at = os.path.getmtime(f)
            until = rli.get("resetsAt") or (at + probe)
            if what not in best or at > best[what][0]: best[what] = (at, until)
hm = lambda t: time.strftime('%d/%m %H:%M', time.localtime(t))
out = [(u, w) for w, (a, u) in best.items() if u > now]
if out:
    u, w = max(out)
    print(f"{w} out of limit until {hm(u)}", file=sys.stderr); sys.exit(0)
print(f"{kind} usable", file=sys.stderr); sys.exit(1)
PY
