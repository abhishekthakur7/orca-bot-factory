#!/usr/bin/env python3
"""Factory board: ETAs (eta.sh) and the stuck report (stuck.sh). GitHub and files here; the logic is in boardlib.py.

  board.py history                      refresh $STATE/eta/history.json (issues closed in the last 14 days)
  board.py eta <n>|--all [--dry-run] [--repromise]
  board.py forecast                     one line per dated milestone: title, due, latest ETA, ok|late
  board.py stuck [--precheck|--mark-reported]
                                        --precheck: exit 0 when the daily report is due (from 8:40) or a new blocker
                                        on a milestone due within FACTORY_NEAR_DUE_DAYS appeared; no flag: print the report
Environment: FACTORY_STATE_DIR (default <git common dir>/factory), FACTORY_NOW (ISO time, for tests).
Exit 2 when GitHub cannot be read or anything else fails (exit 1 is a quiet precheck).
"""
import argparse
import json
import os
import re
import subprocess
import sys
from datetime import date, datetime, timedelta, timezone

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import boardlib as b  # noqa: E402

BIN = os.path.dirname(os.path.abspath(__file__))
FACTORY = os.path.dirname(BIN)
HISTORY_DAYS = 14
STAGES = ("idea", "design", "arch", "ready", "building", "rework", "check", "review", "qa", "approved", "parked", "needs-human",
          "polish")


class GhError(Exception):
    pass


def config():
    keys = ["FACTORY_REPO", "FACTORY_OWNER", "FACTORY_WIP_OPUS", "FACTORY_WIP_SONNET", "FACTORY_ETA_DEFAULT_H",
            "FACTORY_GOAL_ORDER", "FACTORY_MAX_ROUNDS", "FACTORY_STUCK_NEEDS_HUMAN_H", "FACTORY_STUCK_BUILD_H",
            "FACTORY_STUCK_STAGE_H", "FACTORY_STUCK_PREREADY_D", "FACTORY_NEAR_DUE_DAYS"]
    # $STATE/project.env (a temporary hold such as WIP 0) overrides config.sh, as lib.sh does
    script = f'. "{FACTORY}/config.sh"; p="$(git -C "{FACTORY}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)/factory/project.env"; [ -f "$p" ] && . "$p"; ' + "; ".join(f'printf "%s\\n" "${{{k}:-}}"' for k in keys)
    vals = subprocess.run(["bash", "-c", script], capture_output=True, text=True, check=True).stdout.split("\n")
    return dict(zip(keys, vals))


def state_dir():
    d = os.environ.get("FACTORY_STATE_DIR")
    if not d:
        common = subprocess.run(["git", "-C", FACTORY, "rev-parse", "--path-format=absolute", "--git-common-dir"],
                                capture_output=True, text=True, check=True).stdout.strip()
        d = os.path.join(common, "factory")
    return d


def now():
    n = os.environ.get("FACTORY_NOW")
    return datetime.fromisoformat(n) if n else datetime.now().astimezone()


def ts(s, tz):
    return datetime.fromisoformat(s.replace("Z", "+00:00")).astimezone(tz)


def gh_json(args, paginate=False):
    cmd = ["gh", "api"] + (["--paginate", "--slurp"] if paginate else []) + args
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        raise GhError(f"gh {' '.join(args)}: {r.stderr.strip()[:200]}")
    data = json.loads(r.stdout or "null")
    if paginate:
        data = [x for page in data for x in page]
    return data


def labels(issue):
    return [l["name"] for l in issue.get("labels", [])]


def stage_of(issue):
    for name in labels(issue):
        if name.startswith("factory:") and name[8:] in STAGES:
            return name[8:]
    return ""


def tag(issue, prefix, default=""):
    return next((n[len(prefix):] for n in labels(issue) if n.startswith(prefix)), default)


def first_ready(cfg, issue, tz, cache=None):
    """When the issue first got factory:ready (its creation when never labelled); cached for open issues, it never changes."""
    key = f"ready:{issue['number']}"
    if cache is not None and key in cache:
        return ts(cache[key], tz)
    when = _first_ready(cfg, issue, tz)
    if cache is not None:
        cache[key] = when.isoformat()
    return when


def _first_ready(cfg, issue, tz):
    events = gh_json([f"repos/{cfg['FACTORY_REPO']}/issues/{issue['number']}/timeline"], paginate=True)
    for e in events:
        if e.get("event") == "labeled" and e.get("label", {}).get("name") == "factory:ready":
            return ts(e["created_at"], tz)
    return ts(issue["created_at"], tz)


def history(cfg, now_):
    """Samples of issues closed (completed) in the last 14 days; issues already measured are not read again."""
    cache = state_json("eta/history.json", {"samples": []})
    since = now_ - timedelta(days=HISTORY_DAYS)
    known = {s["issue"] for s in cache["samples"]}
    closed = gh_json([f"repos/{cfg['FACTORY_REPO']}/issues?state=closed&creator={cfg['FACTORY_OWNER']}"
                      f"&since={since.astimezone(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')}&per_page=100"], paginate=True)
    for i in closed:
        if i.get("pull_request") or i.get("state_reason") != "completed" or i["number"] in known:
            continue
        lane, size = tag(i, "builder:"), tag(i, "size:")
        if not lane or not size or not i.get("closed_at"):
            continue
        start = first_ready(cfg, i, now_.tzinfo)
        cache["samples"].append({"issue": i["number"], "lane": lane, "size": size, "closed": i["closed_at"],
                                 "hours": b.factory_hours(start, ts(i["closed_at"], now_.tzinfo))})
        if len(cache["samples"]) % 10 == 0:  # a cold cache takes minutes; keep what is measured if the run is cut short
            save_json("eta/history.json", cache)
    cache["samples"] = [s for s in cache["samples"] if ts(s["closed"], now_.tzinfo) >= since]
    save_json("eta/history.json", cache)
    return cache["samples"]


def open_issues(cfg):
    items = gh_json([f"repos/{cfg['FACTORY_REPO']}/issues?state=open&creator={cfg['FACTORY_OWNER']}&per_page=100"],
                    paginate=True)
    return [i for i in items if not i.get("pull_request")]


def queue(lane):
    # Every milestone, also when builders take one at a time: an ETA counts the work of the milestones before it.
    if not re.fullmatch(r"[a-z0-9-]+", lane or ""):  # a label is free text (builder:<anything>): never pass it to a shell
        return []
    r = subprocess.run(["bash", "-c", '. "$1/lib.sh"; FACTORY_ONE_MILESTONE=0 ready_issues "$2"', "board", BIN, lane], capture_output=True, text=True)
    if r.returncode != 0:
        raise GhError(f"ready_issues {lane}: {r.stderr.strip()[:200]}")
    return [int(x) for x in r.stdout.split()]


def due_of(issue):
    m = issue.get("milestone") or {}
    return date.fromisoformat(m["due_on"][:10]) if m.get("due_on") else None


def compute(cfg, issues, samples, now_, cache=None):
    """{number: (stage, current ETA datetime or None)} for the given open issues."""
    default = float(cfg["FACTORY_ETA_DEFAULT_H"] or 10)
    queues, out = {}, {}
    for i in issues:
        st, lane, size = stage_of(i), tag(i, "builder:", "sonnet"), tag(i, "size:", "S")
        pos = 0
        if st == "ready":
            if lane not in queues:
                queues[lane] = queue(lane)
            q = queues[lane]
            pos = q.index(i["number"]) if i["number"] in q else len(q)
        fr = first_ready(cfg, i, now_.tzinfo, cache) if st in b.PAST_READY else None
        wip = int(cfg.get(f"FACTORY_WIP_{lane.upper()}") or 1)
        out[i["number"]] = (st, b.eta_for(st, lane, size, fr, pos, wip, samples, now_, default))
    return out


def write_eta(cfg, issue, current, samples, now_, dry, repromise):
    repo, n = cfg["FACTORY_REPO"], issue["number"]
    comments = gh_json([f"repos/{repo}/issues/{n}/comments?per_page=100"], paginate=True)
    mine = next((c for c in comments if b.MARKER in (c.get("body") or "")), None)
    promised_all = state_json("eta/promised.json", {})
    rec = promised_all.get(str(n))
    promised = None if repromise else (date.fromisoformat(rec) if rec else (b.parse_promised(mine["body"]) if mine else None))
    promised = promised or current.date()
    lane, size = tag(issue, "builder:", "sonnet"), tag(issue, "size:", "S")
    _, runs = b.bucket_hours(samples, lane, size, 0)
    m = (issue.get("milestone") or {}).get("title", "(none)")
    body = b.eta_line(promised, current.date(), m, due_of(issue), now_.date(), runs)
    if dry:
        print(body)
        return promised
    promised_all[str(n)] = promised.isoformat()
    save_json("eta/promised.json", promised_all)
    same = mine and mine["body"].split(" · computed ")[0] == body.split(" · computed ")[0]
    if same:
        return promised
    if mine:
        args = ["-X", "PATCH", f"repos/{repo}/issues/comments/{mine['id']}", "-f", f"body={body}"]
    else:
        args = ["-X", "POST", f"repos/{repo}/issues/{n}/comments", "-f", f"body={body}"]
    gh_json(args)
    print(f"#{n}\t{stage_of(issue)}\t{promised.isoformat()}\t{current.date().isoformat()}")
    return promised


def cmd_eta(cfg, a):
    now_ = now()
    samples = history(cfg, now_)
    issues = open_issues(cfg)
    if a.all:
        issues = [i for i in issues if due_of(i)]
    else:
        issues = [i for i in issues if i["number"] == a.issue]
    cache = state_json("stuck/since.json", {})
    etas = compute(cfg, issues, samples, now_, cache)
    save_json("stuck/since.json", cache)
    write_etas(cfg, issues, etas, samples, now_, a.dry_run, a.repromise)


def write_etas(cfg, issues, etas, samples, now_, dry=False, repromise=False):
    for i in issues:
        current = etas.get(i["number"], ("", None))[1]
        if current:
            write_eta(cfg, i, current, samples, now_, dry, repromise)


def forecasts(cfg, issues, etas):
    by = {}
    for i in issues:
        due = due_of(i)
        if not due:
            continue
        title = i["milestone"]["title"]
        cur = etas.get(i["number"], ("", None))[1]
        f = by.setdefault(title, {"milestone": title, "due": due, "eta": None})
        if cur and (f["eta"] is None or cur.date() > f["eta"]):
            f["eta"] = cur.date()
    for f in by.values():
        f["late"] = bool(f["eta"] and f["eta"] > f["due"])
    return sorted(by.values(), key=lambda f: f["due"])


def state_json(name, default):
    """A state file, or default when it is missing or unreadable (a half-written or corrupt cache is rebuilt)."""
    path = os.path.join(state_dir(), name)
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def save_json(name, data):
    """Write a state file atomically: a run killed mid-write leaves the old file, never half of a new one."""
    path = os.path.join(state_dir(), name)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = f"{path}.{os.getpid()}.tmp"
    with open(tmp, "w") as f:
        json.dump(data, f, default=str)
    os.replace(tmp, path)


def stage_since(cfg, x, tz, cache):
    """When x got its current factory:<stage> label (cached by number and updated_at)."""
    st, key = stage_of(x), str(x["number"])
    hit = cache.get(key)
    if hit and hit["updated_at"] == x.get("updated_at") and hit["stage"] == st:
        return ts(hit["since"], tz)
    events = gh_json([f"repos/{cfg['FACTORY_REPO']}/issues/{x['number']}/timeline"], paginate=True)
    when = ts(x["created_at"], tz)
    for e in events:
        if e.get("event") == "labeled" and e.get("label", {}).get("name") == f"factory:{st}":
            when = ts(e["created_at"], tz)
    cache[key] = {"updated_at": x.get("updated_at"), "stage": st, "since": when.isoformat()}
    return when


def deps_of(body, n):
    import re
    found = set()
    for line in (body or "").splitlines():
        if re.search(r"depends on|phụ thuộc", line, re.I):
            found |= {int(d) for d in re.findall(r"#(\d+)", line)}
    found.discard(n)
    return sorted(found)


def read_runs(limit=3000):
    path = os.path.join(state_dir(), "runs.jsonl")
    if not os.path.exists(path):
        return []
    out = []
    for line in open(path).read().splitlines()[-limit:]:
        try:
            d = json.loads(line)
        except ValueError:
            continue
        if isinstance(d, dict) and d.get("time") and d.get("ref"):
            out.append(d)
    return out


TIMED = ("needs-human", "building", "rework", "check", "review", "qa", "approved", "parked", "design", "arch", "idea")


def collect(cfg, now_):
    """(stuck items, forecasts) for the whole board."""
    tz = now_.tzinfo
    samples = history(cfg, now_)
    issues = open_issues(cfg)
    dated = [i for i in issues if due_of(i)]
    cache = state_json("stuck/since.json", {})
    etas = compute(cfg, dated, samples, now_, cache)
    promised = state_json("eta/promised.json", {})
    known = len(promised)
    by_num = {i["number"]: i for i in issues}
    rows = []
    for i in issues:
        st = stage_of(i)
        if not st:
            continue
        cur = etas.get(i["number"], ("", None))[1]
        p = promised.get(str(i["number"]))
        if cur and not p:  # the first ETA an issue gets is its promise; later ETAs are compared with it
            p = promised[str(i["number"])] = cur.date().isoformat()
        rows.append({"number": i["number"], "url": i.get("html_url", ""), "stage": st, "title": i.get("title", ""),
                     "milestone": (i.get("milestone") or {}).get("title"), "due": due_of(i),
                     "stage_since": stage_since(cfg, i, tz, cache) if st in TIMED else now_,
                     "promised": date.fromisoformat(p) if p else None, "current": cur.date() if cur else None,
                     "deps": deps_of(i.get("body"), i["number"]), "last_commit": None,
                     "lane": b.lane_of([lb["name"] for lb in i.get("labels", [])])})
    if len(promised) != known:
        save_json("eta/promised.json", promised)
    prs = []
    prs_raw = gh_json([f"repos/{cfg['FACTORY_REPO']}/pulls?state=open&per_page=100"], paginate=True)
    for pr in prs_raw:
        st = stage_of(pr)
        if not st:
            continue
        import re
        m = re.match(r"factory/(\d+)-", pr.get("head", {}).get("ref", ""))
        issue = by_num.get(int(m.group(1))) if m else None
        last_commit = None
        if st in ("building", "rework") and pr.get("head", {}).get("sha"):
            c = gh_json([f"repos/{cfg['FACTORY_REPO']}/commits/{pr['head']['sha']}"])
            when = ((c or {}).get("commit") or {}).get("committer", {}).get("date")
            last_commit = ts(when, tz) if when else None
        prs.append({"number": pr["number"], "url": pr.get("html_url", ""), "stage": st,
                    "milestone": (issue.get("milestone") or {}).get("title") if issue else None,
                    "due": due_of(issue) if issue else None,
                    "stage_since": stage_since(cfg, pr, tz, cache), "promised": None, "current": None,
                    "deps": [], "last_commit": last_commit})
    save_json("stuck/since.json", cache)
    pr_of = {}
    for pr in prs_raw:
        m = re.match(r"factory/(\d+)-", pr.get("head", {}).get("ref", ""))
        if m:
            pr_of[int(m.group(1))] = pr["number"]
    for r in rows:
        r["pr"] = pr_of.get(r["number"], 0)
    fc = forecasts(cfg, dated, etas)
    t = {"needs_human_h": float(cfg["FACTORY_STUCK_NEEDS_HUMAN_H"] or 24), "build_h": float(cfg["FACTORY_STUCK_BUILD_H"] or 8),
         "stage_h": float(cfg["FACTORY_STUCK_STAGE_H"] or 12), "preready_d": float(cfg["FACTORY_STUCK_PREREADY_D"] or 3),
         "max_rounds": int(cfg["FACTORY_MAX_ROUNDS"] or 2)}
    items = b.stuck_items(rows, prs, read_runs(), fc, t, now_)
    items += b.wip_hold_items({"opus": cfg["FACTORY_WIP_OPUS"], "sonnet": cfg["FACTORY_WIP_SONNET"]}, now_)
    write_board(cfg, rows, items, fc, now_, samples)
    return items, fc, {"dated": dated, "etas": etas, "samples": samples}


def write_board(cfg, rows, items, fc, now_, samples=()):
    """$STATE/board.json, the bot-board/1 snapshot the Bot Metrics plugin shows (spec in the plugin repo)."""
    ms = gh_json([f"repos/{cfg['FACTORY_REPO']}/milestones?state=open&per_page=100"], paginate=True)
    by_title = {f["milestone"]: f for f in fc}
    milestones = []
    for m in ms:
        f = by_title.get(m["title"], {})
        goal = m["title"].split(" ")[0]
        milestones.append({"title": m["title"], "goal": goal if re.fullmatch(r"G\d+", goal) else "",
                           "due": m["due_on"][:10] if m.get("due_on") else None,
                           "open": m.get("open_issues", 0), "closed": m.get("closed_issues", 0),
                           "forecast": f["eta"].isoformat() if f.get("eta") else None, "late": bool(f.get("late")),
                           "url": m.get("html_url", ""),
                           "start": ts(m["created_at"], now_.tzinfo).date().isoformat() if m.get("created_at") else None})
    stuck = {}
    for it in items:
        stuck.setdefault(it["ref"], []).append(it)
    tasks = []
    for r in rows:
        mine = stuck.get(f"issue#{r['number']}", []) + (stuck.get(f"pr#{r['pr']}", []) if r.get("pr") else [])
        tasks.append({"ref": f"issue#{r['number']}", "title": r.get("title", ""), "url": r["url"], "milestone": r["milestone"],
                      "stage": r["stage"], "promised": r["promised"].isoformat() if r["promised"] else None,
                      "eta": r["current"].isoformat() if r["current"] else None, "pr": r.get("pr", 0),
                      "stuck": [x["kind"] for x in mine], "who": mine[0]["who"] if mine else None,
                      "reason": mine[0]["reason"] if mine else None,
                      "stuck_h": max((x["age_h"] for x in mine), default=None)})
    today = now_.date()
    per_day = {(today - timedelta(days=k)).isoformat(): 0 for k in range(13, -1, -1)}
    for s in samples:  # issues the bots finished (closed as completed), by local day
        d = ts(s["closed"], now_.tzinfo).date().isoformat()
        if d in per_day:
            per_day[d] += 1
    save_json("board.json", {"schema": "bot-board/1", "time": now_.isoformat(), "milestones": milestones, "tasks": tasks,
                             "done_per_day": [{"date": d, "count": c} for d, c in per_day.items()]})


FLOW_DAYS = 7


def flow(cfg, now_):
    """(opened, closed) factory issues over the last FLOW_DAYS days, from GitHub search; None when it cannot be read."""
    since = (now_ - timedelta(days=FLOW_DAYS)).date().isoformat()
    try:
        n = lambda q: gh_json([f"search/issues?q=repo:{cfg['FACTORY_REPO']}+is:issue+{q}:>={since}&per_page=1"])["total_count"]
        return n("created"), n("closed")
    except Exception:
        return None


def report(items, fc, last, today, fl=None):
    fresh, still = b.diff_report(items, last, today)
    groups = [("Parked", lambda i: i["kind"] == "parked"),
              ("Late", lambda i: i["kind"] in ("eta-slipped", "milestone-late")),
              ("Other stuck", lambda i: True)]
    shown, lines = set(), []
    for title, test in groups:
        part = [i for i in fresh + still if i["key"] not in shown and test(i)]
        if not part:
            continue
        lines.append(f"## {title}")
        for i in part:
            shown.add(i["key"])
            where = i["url"] or i["ref"]
            if "first_seen" in i:
                lines.append(f"- {where} still stuck since {i['first_seen']} ({i['kind']})")
            else:
                lines.append(f"- {where} · {i['milestone'] or '(no milestone)'} · {i['stage']} {i['age_h']}h · "
                             f"{i['kind']}: {i['reason']} · who: {i['who']}")
        lines.append("")
    if fl:
        lines.append("## Flow")
        lines.append("- " + b.flow_line(fl[0], fl[1], FLOW_DAYS) + (" (more comes in than gets done: park follow-ups and factory work in Later, PLAYBOOK §Triage)" if b.flow_is_growing(fl[0], fl[1], FLOW_DAYS) else ""))
        lines.append("")
    if fc:
        lines.append("## Milestones")
        for f in fc:
            eta = f["eta"].isoformat() if f["eta"] else "-"
            lines.append(f"- {f['milestone']}: due {f['due'].isoformat()}, forecast {eta}, {'LATE' if f['late'] else 'on time'}")
    return "\n".join(lines)


def cmd_stuck(cfg, a):
    now_ = now()
    today = now_.date()
    last = state_json("stuck/last.json", {})
    if a.mark_reported:
        current = state_json("stuck/current.json", {"items": []})
        save_json("stuck/last.json", b.remember(current["items"], last, today))
        return 0
    items, fc, ctx = collect(cfg, now_)
    save_json("stuck/current.json", {"time": now_.isoformat(), "items": [dict(i, due=i["due"].isoformat() if i["due"] else None) for i in items]})
    if a.precheck:
        near = int(cfg["FACTORY_NEAR_DUE_DAYS"] or 7)
        daily = (now_.hour, now_.minute) >= (8, 40) and b.should_run("daily", items, last, today, near)
        return 0 if daily or b.should_run("hourly", items, last, today, near) else 1
    print(report(items, fc, last, today, flow(cfg, now_)))
    write_etas(cfg, ctx["dated"], ctx["etas"], ctx["samples"], now_)  # once per report: keeps the issues' ETA lines fresh
    return 0


def cmd_forecast(cfg, a):
    now_ = now()
    samples = history(cfg, now_)
    issues = [i for i in open_issues(cfg) if due_of(i)]
    for f in forecasts(cfg, issues, compute(cfg, issues, samples, now_)):
        eta = f["eta"].isoformat() if f["eta"] else "-"
        print(f"{f['milestone']}\t{f['due'].isoformat()}\t{eta}\t{'late' if f['late'] else 'ok'}")


def main(argv=None):
    p = argparse.ArgumentParser(prog="board.py")
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("history")
    e = sub.add_parser("eta")
    e.add_argument("issue", nargs="?", type=int)
    e.add_argument("--all", action="store_true")
    e.add_argument("--dry-run", action="store_true")
    e.add_argument("--repromise", action="store_true")
    sub.add_parser("forecast")
    st = sub.add_parser("stuck")
    st.add_argument("--precheck", action="store_true")
    st.add_argument("--mark-reported", action="store_true")
    a = p.parse_args(argv)
    if a.cmd == "eta" and not a.all and a.issue is None:
        p.error("eta needs an issue number or --all")
    cfg = config()
    try:
        if a.cmd == "history":
            print(len(history(cfg, now())))
        elif a.cmd == "eta":
            cmd_eta(cfg, a)
        elif a.cmd == "forecast":
            cmd_forecast(cfg, a)
        elif a.cmd == "stuck":
            return cmd_stuck(cfg, a)
    except GhError as err:
        print(f"factory: board: {err}", file=sys.stderr)
        return 2
    except Exception as err:  # exit 1 means "nothing to do" to the scheduler: a crash must not look like that
        print(f"factory: board: {type(err).__name__}: {err}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
