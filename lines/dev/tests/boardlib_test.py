"""Unit tests for factory/bin/boardlib.py. Run: python3 -m unittest factory/tests/boardlib_test.py"""
import os
import sys
import unittest
from datetime import date, datetime, timedelta, timezone

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "bin"))
import boardlib as b  # noqa: E402

TZ = timezone(timedelta(hours=7))


def at(day, h, m=0):
    """Monday 2026-12-07 is day 0."""
    return datetime(2026, 12, 7, tzinfo=TZ) + timedelta(days=day, hours=h, minutes=m)


def samples(lane, size, hours):
    return [{"issue": 100 + i, "lane": lane, "size": size, "hours": h, "closed": "2026-12-06T00:00:00Z"} for i, h in enumerate(hours)]


class Hours(unittest.TestCase):
    def test_counts_only_factory_hours(self):
        self.assertEqual(b.factory_hours(at(0, 7), at(0, 9, 30)), 1.5)
        self.assertEqual(b.factory_hours(at(0, 22, 30), at(1, 8, 30)), 1.0)
        self.assertEqual(b.factory_hours(at(0, 2), at(0, 3)), 0)
        self.assertEqual(b.factory_hours(at(0, 10), at(0, 9)), 0)

    def test_adds_factory_hours(self):
        self.assertEqual(b.add_factory_hours(at(0, 22), 2), at(1, 9))
        self.assertEqual(b.add_factory_hours(at(0, 2), 1), at(0, 9))
        self.assertEqual(b.add_factory_hours(at(0, 10), 30), at(2, 10))
        self.assertEqual(b.add_factory_hours(at(0, 23, 40), 0.5), at(1, 8, 30))


class Medians(unittest.TestCase):
    def test_bucket_with_enough_samples(self):
        self.assertEqual(b.bucket_hours(samples("opus", "M", [2, 4, 6, 8, 10]), "opus", "M", 10), (6, 5))

    def test_bucket_falls_back_to_lane(self):
        s = samples("opus", "M", [2, 4, 6, 8]) + samples("opus", "S", [1, 1, 1])
        self.assertEqual(b.bucket_hours(s, "opus", "M", 10), (2, 7))

    def test_bucket_falls_back_to_default(self):
        self.assertEqual(b.bucket_hours([], "opus", "M", 10), (10, 0))
        self.assertEqual(b.median([]), None)


class Eta(unittest.TestCase):
    five = samples("opus", "M", [2, 4, 6, 8, 10])

    def test_ready_waits_for_its_queue(self):
        got = b.eta_for("ready", "opus", "M", None, 2, 1, self.five, at(0, 10), 10)
        self.assertEqual(got, b.add_factory_hours(at(0, 10), 18))

    def test_no_eta_before_ready(self):
        for st in ("idea", "design", "arch", "needs-human"):
            self.assertIsNone(b.eta_for(st, "opus", "M", None, 0, 1, self.five, at(0, 10), 10))

    def test_past_ready_uses_remaining_time(self):
        self.assertEqual(b.eta_for("review", "opus", "M", at(0, 8), 0, 1, self.five, at(0, 12), 10), at(0, 14))
        three = samples("opus", "M", [3, 3, 3, 3, 3])
        self.assertEqual(b.eta_for("review", "opus", "M", at(0, 8), 0, 1, three, at(0, 12), 10), at(0, 13))


class Line(unittest.TestCase):
    def test_round_trip(self):
        line = b.eta_line(date(2026, 12, 9), date(2026, 12, 10), "G2 · Safety", date(2026, 12, 15), date(2026, 12, 6), 38)
        self.assertTrue(line.startswith("<!-- factory:eta -->\n"))
        self.assertIn("Promised: 2026-12-09 · Current ETA: 2026-12-10 · Milestone G2 · Safety (due 2026-12-15) · computed 2026-12-06 from 38 runs", line)
        self.assertEqual(b.parse_promised(line), date(2026, 12, 9))
        self.assertIn("(no due date)", b.eta_line(date(2026, 12, 9), date(2026, 12, 9), "Later", None, date(2026, 12, 6), 0))
        self.assertIsNone(b.parse_promised("no marker"))


CFG = {"needs_human_h": 24, "build_h": 8, "stage_h": 12, "preready_d": 3, "max_rounds": 2, "near_due_days": 7}
NOW = at(0, 12)  # Monday 12:00


def issue(n, stage, since, **kw):
    d = {"number": n, "url": f"u{n}", "stage": stage, "milestone": "G2 · Safety", "due": date(2026, 12, 15),
         "stage_since": since, "promised": None, "current": None, "deps": [], "last_commit": None}
    d.update(kw)
    return d


def kinds(items):
    return sorted(i["key"] for i in items)


class Stuck(unittest.TestCase):
    def test_needs_human_after_24_hours(self):
        self.assertEqual(kinds(b.stuck_items([issue(1, "needs-human", NOW - timedelta(hours=25))], [], [], [], CFG, NOW)),
                         ["issue#1|needs-human-old"])
        self.assertEqual(b.stuck_items([issue(1, "needs-human", NOW - timedelta(hours=23))], [], [], [], CFG, NOW), [])

    def test_needs_human_goes_to_monica_not_the_owner(self):  # lean flow: the owner only approves designs
        item = b.stuck_items([issue(1, "needs-human", NOW - timedelta(hours=30))], [], [], [], CFG, NOW)[0]
        self.assertEqual(item["who"], "Monica")

    def test_parked_is_listed_for_monica(self):  # lean flow: a third send-back parks the PR; it waits for the next design batch
        items = b.stuck_items([], [issue(9, "parked", NOW - timedelta(hours=1))], [], [], CFG, NOW)
        self.assertEqual(kinds(items), ["pr#9|parked"])
        self.assertEqual(items[0]["who"], "Monica")

    def test_check_stage_old_is_the_checkers(self):
        items = b.stuck_items([], [issue(9, "check", at(-1, 8))], [], [], CFG, NOW)
        self.assertEqual(kinds(items), ["pr#9|stage-old"])
        self.assertEqual(items[0]["who"], "checker")

    def test_building_after_8_factory_hours(self):
        self.assertEqual(kinds(b.stuck_items([issue(2, "building", at(-1, 20))], [], [], [], CFG, NOW)), [])
        self.assertEqual(kinds(b.stuck_items([issue(2, "building", at(-1, 15))], [], [], [], CFG, NOW)),
                         ["issue#2|stage-old"])
        fresh_commit = issue(2, "building", at(-1, 8), last_commit=NOW - timedelta(hours=1))
        self.assertEqual(b.stuck_items([fresh_commit], [], [], [], CFG, NOW), [])

    def test_review_after_12_factory_hours(self):
        pr = issue(40, "review", at(-1, 14))
        pr["url"] = "p40"
        items = b.stuck_items([], [pr], [], [], CFG, NOW)
        self.assertEqual(kinds(items), ["pr#40|stage-old"])
        self.assertEqual(items[0]["who"], "reviewer")

    def test_max_rounds(self):
        pr = issue(41, "rework", NOW - timedelta(hours=1))
        runs = [{"time": "2026-12-07T03:00:00Z", "station": "reviewer", "ref": "pr#41", "result": "changes", "rounds": 2, "note": ""}]
        self.assertIn("pr#41|max-rounds", kinds(b.stuck_items([], [pr], runs, [], CFG, NOW)))

    def test_max_rounds_only_while_in_rework(self):
        runs = [{"time": "2026-12-07T03:00:00Z", "station": "reviewer", "ref": "pr#41", "result": "changes", "rounds": 2, "note": ""}]
        for st in ("review", "qa", "approved"):
            pr = issue(41, st, NOW - timedelta(hours=1))
            self.assertNotIn("pr#41|max-rounds", kinds(b.stuck_items([], [pr], runs, [], CFG, NOW)), st)

    def test_preready_only_in_dated_milestones(self):
        self.assertEqual(kinds(b.stuck_items([issue(3, "design", NOW - timedelta(days=4))], [], [], [], CFG, NOW)),
                         ["issue#3|preready-old"])
        self.assertEqual(b.stuck_items([issue(3, "design", NOW - timedelta(days=4), due=None, milestone="Later")], [], [], [], CFG, NOW), [])

    def test_eta_slipped(self):
        i = issue(4, "ready", NOW - timedelta(hours=1), promised=date(2026, 12, 8), current=date(2026, 12, 9))
        items = b.stuck_items([i], [], [], [], CFG, NOW)
        self.assertEqual(kinds(items), ["issue#4|eta-slipped"])
        self.assertEqual(items[0]["who"], "Monica")

    def test_milestone_late(self):
        f = [{"milestone": "G1 · Store page", "due": date(2026, 12, 20), "eta": date(2026, 12, 22), "late": True},
             {"milestone": "G2 · Safety", "due": date(2026, 12, 15), "eta": date(2026, 12, 10), "late": False}]
        self.assertEqual(kinds(b.stuck_items([], [], [], f, CFG, NOW)), ["milestone:G1 · Store page|milestone-late"])

    def test_waiting_on_a_stuck_issue(self):
        a = issue(5, "needs-human", NOW - timedelta(hours=30))
        c = issue(6, "ready", NOW - timedelta(hours=1), deps=[5])
        self.assertEqual(kinds(b.stuck_items([a, c], [], [], [], CFG, NOW)), ["issue#5|needs-human-old", "issue#6|dep-stuck"])

    def test_reason_is_the_last_run_line(self):
        runs = [{"time": "2026-12-07T01:00:00Z", "station": "qa", "ref": "pr#42", "result": "needs-mouse", "rounds": 0, "note": "app window"}]
        pr = issue(42, "qa", at(-1, 8))
        item = b.stuck_items([], [pr], runs, [], CFG, NOW)[0]
        self.assertEqual(item["reason"], "qa:needs-mouse app window")
        self.assertEqual(item["who"], "qa")  # the mouse loan is gone: never routed to the owner


class Memory(unittest.TestCase):
    def setUp(self):
        self.items = b.stuck_items([issue(1, "needs-human", NOW - timedelta(hours=30))], [], [], [], CFG, NOW)

    def test_same_item_next_day_is_still_stuck(self):
        last = b.remember(self.items, {}, date(2026, 12, 7))
        fresh, still = b.diff_report(self.items, last, date(2026, 12, 8))
        self.assertEqual(fresh, [])
        self.assertEqual(still[0]["first_seen"], "2026-12-07")

    def test_still_stuck_when_only_dates_or_sha_change(self):
        a = [dict(self.items[0], reason="no run since 2026-12-05")]
        c = [dict(self.items[0], reason="no run since 2026-12-06")]
        last = b.remember(a, {}, date(2026, 12, 7))
        self.assertEqual(b.diff_report(c, last, date(2026, 12, 8))[0], [])
        a = [dict(self.items[0], reason="ETA 2026-12-10 > promised 2026-12-09; qa:fail sha=abc1234")]
        c = [dict(self.items[0], reason="ETA 2026-12-11 > promised 2026-12-09; qa:fail sha=def5678")]
        self.assertEqual(b.diff_report(c, b.remember(a, {}, date(2026, 12, 7)), date(2026, 12, 8))[0], [])
        other = [dict(self.items[0], reason="qa:needs-mouse app window")]
        self.assertEqual(len(b.diff_report(other, last, date(2026, 12, 8))[0]), 1)

    def test_daily_runs_once_a_day(self):
        self.assertTrue(b.should_run("daily", self.items, {}, date(2026, 12, 7), 7))
        last = b.remember(self.items, {}, date(2026, 12, 7))
        self.assertFalse(b.should_run("daily", self.items, last, date(2026, 12, 7), 7))
        self.assertTrue(b.should_run("daily", self.items, last, date(2026, 12, 8), 7))
        self.assertFalse(b.should_run("daily", [], {}, date(2026, 12, 8), 7))

    def test_hourly_only_for_new_near_due_items(self):
        today = date(2026, 12, 9)
        self.assertTrue(b.should_run("hourly", self.items, {}, today, 7))
        self.assertFalse(b.should_run("hourly", self.items, b.remember(self.items, {}, today), today, 7))
        far = [dict(self.items[0], due=date(2027, 1, 30))]
        self.assertFalse(b.should_run("hourly", far, {}, today, 7))


class Flow(unittest.TestCase):
    def test_ready_without_lane_is_stuck_at_once(self):
        items = b.stuck_items([issue(64, "ready", NOW - timedelta(hours=1), lane="")], [], [], [], CFG, NOW)
        self.assertEqual(kinds(items), ["issue#64|no-lane"])
        self.assertEqual(items[0]["who"], "Monica")

    def test_lane_comes_from_an_approved_size(self):  # lean flow: the size picks the lane, only with design:ok
        self.assertEqual(b.lane_of(["factory:ready", "design:ok", "size:small"]), "sonnet")
        self.assertEqual(b.lane_of(["design:ok", "size:chore"]), "sonnet")
        self.assertEqual(b.lane_of(["design:ok", "size:large"]), "opus")
        self.assertEqual(b.lane_of(["factory:ready", "size:small", "builder:sonnet"]), "")  # no design:ok
        self.assertEqual(b.lane_of(["factory:ready", "design:ok", "builder:opus"]), "")    # no size

    def test_ready_with_lane_is_not_stuck(self):
        self.assertEqual(b.stuck_items([issue(64, "ready", NOW - timedelta(hours=1), lane="sonnet")], [], [], [], CFG, NOW), [])

    def test_flow_says_when_the_queue_grows(self):
        self.assertEqual(b.flow_line(175, 91, 7), "opened 25.0/day, closed 13.0/day over 7 days: the queue grows by 12.0 a day")
        self.assertEqual(b.flow_line(70, 91, 7), "opened 10.0/day, closed 13.0/day over 7 days: the queue shrinks")
        self.assertTrue(b.flow_is_growing(175, 91, 7))
        self.assertFalse(b.flow_is_growing(91, 91, 7))

    def test_a_lane_held_at_wip_0_is_stuck(self):
        items = b.wip_hold_items({"opus": "0", "sonnet": "3"}, NOW)
        self.assertEqual(kinds(items), ["lane:opus|wip-hold"])
        self.assertIn("FACTORY_WIP_OPUS=0", items[0]["reason"])
        self.assertEqual(b.wip_hold_items({"opus": "2", "sonnet": ""}, NOW), [])


if __name__ == "__main__":
    unittest.main()
