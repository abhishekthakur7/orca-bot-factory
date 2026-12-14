"""Pure logic for the factory board: factory hours, ETAs, stuck rules. No I/O here; board.py does GitHub and files.

Factory hours are 8:00-23:00 local time (the bots' working day); every duration and ETA counts only those hours.
"""
import re
from datetime import date, datetime, time, timedelta

DAY = (8, 23)
MIN_BUCKET = 5
MARKER = "<!-- factory:eta -->"
PRE_READY = ("idea", "design", "arch", "needs-human")
PAST_READY = ("building", "rework", "review", "qa", "approved")


def _window(d, tz):
    return datetime.combine(d, time(DAY[0]), tz), datetime.combine(d, time(DAY[1]), tz)


def factory_hours(start: datetime, end: datetime) -> float:
    """Hours between start and end that fall inside 8-23h local."""
    if end <= start:
        return 0
    total, d = 0.0, start.date()
    while d <= end.date():
        lo, hi = _window(d, start.tzinfo)
        a, z = max(lo, start), min(hi, end)
        if z > a:
            total += (z - a).total_seconds() / 3600
        d += timedelta(days=1)
    return round(total, 4)


def add_factory_hours(start: datetime, hours: float) -> datetime:
    """The moment `hours` factory hours after start; a start outside 8-23h counts from the next 8:00."""
    left, d = timedelta(hours=hours), start.date()
    cur = start
    while True:
        lo, hi = _window(d, start.tzinfo)
        cur = max(cur, lo)
        if cur < hi:
            room = hi - cur
            if left <= room:
                return cur + left
            left -= room
        d += timedelta(days=1)
        cur = _window(d, start.tzinfo)[0]


def median(xs):
    xs = sorted(xs)
    if not xs:
        return None
    n = len(xs)
    return xs[n // 2] if n % 2 else (xs[n // 2 - 1] + xs[n // 2]) / 2


def lane_hours(samples, lane, default):
    m = median([s["hours"] for s in samples if s["lane"] == lane])
    return default if m is None else m


def bucket_hours(samples, lane, size, default):
    """(median hours ready -> merged, samples used): lane x size with >= 5 samples, else the lane, else default."""
    exact = [s["hours"] for s in samples if s["lane"] == lane and s["size"] == size]
    if len(exact) >= MIN_BUCKET:
        return median(exact), len(exact)
    lane_all = [s["hours"] for s in samples if s["lane"] == lane]
    if lane_all:
        return median(lane_all), len(lane_all)
    return default, 0


def eta_for(stage, lane, size, first_ready, queue_pos, wip, samples, now, default):
    """Current ETA of one issue, or None before it is ready (no measured time for design/arch/idea/needs-human)."""
    own, _ = bucket_hours(samples, lane, size, default)
    if stage == "ready":
        wait = queue_pos * lane_hours(samples, lane, default) / max(1, wip)
        return add_factory_hours(now, wait + own)
    if stage in PAST_READY:
        spent = factory_hours(first_ready, now) if first_ready else 0
        return add_factory_hours(now, max(1, own - spent))
    return None


def eta_line(promised, current, milestone, due, computed, runs):
    due_s = f"due {due.isoformat()}" if due else "no due date"
    return (f"{MARKER}\nPromised: {promised.isoformat()} · Current ETA: {current.isoformat()} · "
            f"Milestone {milestone} ({due_s}) · computed {computed.isoformat()} from {runs} runs")


def parse_promised(body):
    if MARKER not in (body or ""):
        return None
    m = re.search(r"Promised: (\d{4}-\d{2}-\d{2})", body)
    return date.fromisoformat(m.group(1)) if m else None


# ---- Stuck rules (spec section 5) -------------------------------------------------------------

STATION_OF = {"building": "builder", "rework": "builder", "check": "checker", "review": "reviewer", "qa": "qa",
              "approved": "shipper"}
PRE_READY_TIMED = ("design", "arch", "idea")


def _when(run):
    return datetime.fromisoformat(run["time"].replace("Z", "+00:00"))


def _last_run(runs, ref):
    mine = [r for r in runs if r.get("ref") == ref]
    return max(mine, key=_when) if mine else None


def _item(ref, kind, x, reason, who, now):
    since = x.get("stage_since")
    return {"key": f"{ref}|{kind}", "ref": ref, "kind": kind, "milestone": x.get("milestone"), "due": x.get("due"),
            "stage": x.get("stage", ""), "age_h": round((now - since).total_seconds() / 3600) if since else 0,
            "reason": reason, "who": who, "url": x.get("url", "")}


def _rules(x, ref, runs, cfg, now):
    """The kinds one issue or PR is stuck for, with its reason and who acts."""
    st, since = x["stage"], x["stage_since"]
    last = _last_run(runs, ref)
    reason = (f"{last['station']}:{last['result']}" + (f" {last['note']}" if last.get("note") else "")) if last \
        else f"no run since {since.date().isoformat()}"
    # Lean flow (2026-12-07): the owner only approves designs, so nothing here is routed to the owner; a needs-human
    # left from before, or a parked PR, is Monica's (she redesigns it for her next design batch).
    who = STATION_OF.get(st, "Monica")
    out = []
    if st == "parked":
        out.append(_item(ref, "parked", x, reason, "Monica", now))
    if st == "needs-human" and (now - since).total_seconds() / 3600 > cfg["needs_human_h"]:
        out.append(_item(ref, "needs-human-old", x, reason, who, now))
    if st in ("building", "rework"):
        mark = max(since, x["last_commit"]) if x.get("last_commit") else since
        if factory_hours(mark, now) > cfg["build_h"]:
            out.append(_item(ref, "stage-old", x, reason, who, now))
    if st in ("check", "review", "qa", "approved") and factory_hours(since, now) > cfg["stage_h"]:
        out.append(_item(ref, "stage-old", x, reason, who, now))
    if ref.startswith("pr#") and st == "rework":
        rounds = [r for r in runs if r.get("ref") == ref and r.get("rounds")]
        if rounds and max(rounds, key=_when)["rounds"] >= cfg["max_rounds"]:
            out.append(_item(ref, "max-rounds", x, reason, who, now))
    if st in PRE_READY_TIMED and x.get("due") and (now - since).total_seconds() > cfg["preready_d"] * 86400:
        out.append(_item(ref, "preready-old", x, reason, "Monica", now))
    if x.get("promised") and x.get("current") and x["current"] > x["promised"]:
        out.append(_item(ref, "eta-slipped", x, f"ETA {x['current'].isoformat()} > promised {x['promised'].isoformat()}; " + reason,
                         "Monica", now))
    return out


def lane_of(labels):
    """The build lane an issue's labels give it (lean flow): an approved design (design:ok) with a size;
    chore/small -> sonnet, large -> opus, anything else -> "" (no lane will claim it)."""
    if "design:ok" not in labels:
        return ""
    return next(({"size:chore": "sonnet", "size:small": "sonnet", "size:large": "opus"}[n] for n in labels
                 if n in ("size:chore", "size:small", "size:large")), "")


def stuck_items(issues, prs, runs, forecasts, cfg, now):
    items = []
    for i in issues:
        items += _rules(i, f"issue#{i['number']}", runs, cfg, now)
    for p in prs:
        items += _rules(p, f"pr#{p['number']}", runs, cfg, now)
    for i in issues:  # ready but no lane (no design:ok or no size): no lane ever claims it (#64, #66, #70 sat 8 days, 2026-12-06)
        if i.get("stage") == "ready" and "lane" in i and not i["lane"]:
            items.append(_item(f"issue#{i['number']}", "no-lane", i, "ready without design:ok and a size:chore|small|large label, so no build lane can claim it",
                               "Monica", now))
    stuck_refs = {it["ref"] for it in items}
    for i in issues:
        ref = f"issue#{i['number']}"
        blockers = [d for d in i.get("deps", []) if f"issue#{d}" in stuck_refs]
        if blockers:
            items.append(_item(ref, "dep-stuck", i, "waits for stuck " + ", ".join(f"#{d}" for d in blockers), "Monica", now))
    for f in forecasts:
        if f["late"]:
            x = {"milestone": f["milestone"], "due": f["due"], "stage": "", "stage_since": None}
            items.append(_item(f"milestone:{f['milestone']}", "milestone-late", x,
                               f"forecast {f['eta'].isoformat()} > due {f['due'].isoformat()}", "Monica", now))
    return items


def wip_hold_items(wips, now):
    """A lane whose WIP is 0 (a hold in $STATE/project.env) starts no new builds: one item per held lane, every report.
    HOLD #2 of 2026-12-06 stayed in place after the PR it waited for had merged, and nothing showed it."""
    return [_item(f"lane:{lane}", "wip-hold", {"stage": "hold"}, f"FACTORY_WIP_{lane.upper()}=0 in $STATE/project.env: lane {lane} "
                  "starts no new issue; lift the hold (delete the line) once its reason is gone", "Monica", now)
            for lane, v in sorted(wips.items()) if str(v).strip() == "0"]


# ---- Flow: issues in against issues out ---------------------------------------------------------

def flow_is_growing(opened, closed, days):
    return opened > closed


def flow_line(opened, closed, days):
    o, c = opened / days, closed / days
    tail = f"the queue grows by {o - c:.1f} a day" if opened > closed else "the queue shrinks"
    return f"opened {o:.1f}/day, closed {c:.1f}/day over {days} days: {tail}"


# ---- Report memory ($STATE/stuck/last.json) ---------------------------------------------------

def _stable(reason):
    """The reason without the parts that change on their own every day (dates, commit shas)."""
    return re.sub(r"\d{4}-\d{2}-\d{2}|sha=\w+", "", reason or "")


def remember(items, last, today):
    known = (last or {}).get("items", {})
    return {"date": today.isoformat(),
            "items": {i["key"]: {"first_seen": known.get(i["key"], {}).get("first_seen", today.isoformat()),
                                 "reason": i["reason"]} for i in items}}


def diff_report(items, last, today):
    """(new or changed items, items reported before with the same reason, each with first_seen)."""
    known = (last or {}).get("items", {})
    fresh, still = [], []
    for i in items:
        k = known.get(i["key"])
        if k and _stable(k["reason"]) == _stable(i["reason"]):
            still.append(dict(i, first_seen=k["first_seen"]))
        else:
            fresh.append(i)
    return fresh, still


def should_run(mode, items, last, today, near_due_days):
    if mode == "daily":
        return bool(items) and (last or {}).get("date") != today.isoformat()
    known = (last or {}).get("items", {})
    return any(i["key"] not in known and i.get("due") and (i["due"] - today).days <= near_due_days for i in items)
