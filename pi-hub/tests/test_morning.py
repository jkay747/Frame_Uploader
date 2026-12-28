"""The morning screen, against a simulated TV, calendar links and Kay2-Do."""

import datetime as dt
import io
import unittest
from unittest import mock
from zoneinfo import ZoneInfo

from fakes import FakeCloud
from test_hub import HubTest as _HubTest

from pixturehub import __main__ as cli
from pixturehub import calendars, card, kay2do, morning
from pixturehub.calendars import CalendarError
from pixturehub.kay2do import Kay2Do, for_morning, proof
from pixturehub.morning import make_agenda

LA = ZoneInfo("America/Los_Angeles")
DAY = dt.date(2026, 12, 28)  # A Monday


def ics(*events, name="Family"):
    body = "".join(f"BEGIN:VEVENT\n{'' if 'UID:' in event else f'UID:{n}' + chr(10)}DTSTAMP:20260101T000000Z\n{event.strip()}\nEND:VEVENT\n"
                   for n, event in enumerate(events))
    return f"BEGIN:VCALENDAR\nVERSION:2.0\nPRODID:test\nX-WR-CALNAME:{name}\n{body}END:VCALENDAR\n"


def at(hour, minute=0, day=DAY):
    return dt.datetime.combine(day, dt.time(hour, minute), LA)


class CalendarTest(unittest.TestCase):
    def read(self, text, day=DAY, link=""):
        trimmed = calendars._trimmed(io.BytesIO(text.replace("\n", "\r\n").encode()), day)
        events = calendars.read(trimmed, day, LA, link)[1]
        return sorted((e["title"], e["start"].strftime("%d %H:%M"), e["all_day"]) for e in events)

    def test_which_events_are_on_the_day(self):
        text = ics(
            "SUMMARY:UTC time\nDTSTART:20261228T170000Z\nDTEND:20261228T180000Z",
            "SUMMARY:Evening\\, late\nDTSTART:20261229T063000Z\nDTEND:20261229T070000Z",
            "SUMMARY:Tomorrow\nDTSTART:20261229T090000Z\nDTEND:20261229T100000Z",
            "SUMMARY:Outlook's zone\nDTSTART;TZID=Pacific Standard Time:20261228T100000\nDTEND;TZID=Pacific Standard Time:20261228T110000",
            "SUMMARY:No zone\nDTSTART:20261228T120000\nDURATION:PT1H",
            "SUMMARY:Holiday\nDTSTART;VALUE=DATE:20261220\nDTEND;VALUE=DATE:20270103",
            "SUMMARY:Ended yesterday\nDTSTART;VALUE=DATE:20261227\nDTEND;VALUE=DATE:20261228",
            "SUMMARY:Called off\nSTATUS:CANCELLED\nDTSTART:20261228T170000Z\nDTEND:20261228T180000Z",
            "SUMMARY:Years ago\nDTSTART:20160101T170000Z\nDTEND:20160101T180000Z",
            "SUMMARY:A long title that is\n  folded\nDTSTART:20261228T210000Z\nDTEND:20261228T220000Z",
        )
        self.assertEqual(self.read(text), [
            ("A long title that is folded", "28 13:00", False), ("Evening, late", "28 22:30", False), ("Holiday", "20 00:00", True),
            ("No zone", "28 12:00", False), ("Outlook's zone", "28 10:00", False), ("UTC time", "28 09:00", False)])

    def test_repeating_events(self):
        zone = "TZID=America/Los_Angeles"
        weekly = f"UID:w\nSUMMARY:Weekly\nDTSTART;{zone}:20260601T090000\nDTEND;{zone}:20260601T093000\nRRULE:FREQ=WEEKLY"
        self.assertEqual(self.read(ics(weekly)), [("Weekly", "28 09:00", False)])  # Set in summer time.
        self.assertEqual(self.read(ics(weekly + f"\nEXDATE;{zone}:20261228T090000")), [])
        self.assertEqual(self.read(ics(weekly + ";UNTIL=20261001T000000Z")), [])
        moved = f"UID:w\nSUMMARY:Weekly\nRECURRENCE-ID;{zone}:%s\nDTSTART;{zone}:%s\nDTEND;{zone}:%s"
        away = ics(weekly, moved % ("20261228T090000", "20270115T090000", "20270115T093000"))
        here = ics(weekly, moved % ("20270201T090000", "20261228T150000", "20261228T153000"))
        self.assertEqual(self.read(away), [])
        self.assertEqual(self.read(here), [("Weekly", "28 09:00", False), ("Weekly", "28 15:00", False)])

    def test_declined_invitations_are_left_out(self):
        event = ("SUMMARY:Lunch\nDTSTART:20261228T200000Z\nDTEND:20261228T210000Z\n"
                 "ATTENDEE;PARTSTAT=%s:mailto:me@example.com\nATTENDEE;PARTSTAT=%s:mailto:you@example.com")
        link = "https://calendar.google.com/calendar/ical/me%40example.com/private-1/basic.ics"
        self.assertEqual(self.read(ics(event % ("DECLINED", "ACCEPTED")), link=link), [])
        self.assertEqual(len(self.read(ics(event % ("ACCEPTED", "DECLINED")), link=link)), 1)

    def test_bad_answers(self):
        for text in ("", "<html>Sign in</html>", ics("SUMMARY:Cut").rsplit("END:VCALENDAR", 1)[0]):
            with self.assertRaises(CalendarError):
                self.read(text)

    def test_links(self):
        self.assertEqual(calendars.clean_link(" webcal://p1.example.com/published/2/x "), "https://p1.example.com/published/2/x")
        for text in ("http://example.com/a.ics", "me@example.com", "https://example.com"):
            with self.assertRaises(CalendarError):
                calendars.clean_link(text)

    def test_errors_never_hold_the_link(self):
        with self.assertRaises(CalendarError) as caught:
            calendars.fetch("http://127.0.0.1:9/private-secret/basic.ics", DAY, LA)
        self.assertNotIn("secret", str(caught.exception))


class TaskTest(unittest.TestCase):
    def test_which_tasks_and_their_order(self):
        def task(title, **values):
            return {"title": title, "created_by": "me", "owner": None, "shared": [], **values}
        tasks = [
            task("later", due="2026-12-30"), task("undated"), task("today", due="2026-12-28"), task("late", due="2026-12-20"),
            task("starred", priority=True), task("snoozed", priority=True, snoozed_until="2026-12-29T00:00:00+00:00"),
            task("booked", scheduled_start="2026-12-29T01:00:00.5+00:00"), task("theirs", due="2026-12-28", owner={"id": "you"}),
            task("shared", due="2026-12-28", owner={"id": "you"}, shared=[{"id": "me"}], created_at="2026"),
        ]
        titles = [t["title"] for t in for_morning(tasks, "today", "me", at(7))]
        self.assertEqual(titles, ["starred", "late", "today", "shared", "booked"])
        self.assertEqual(len(for_morning(tasks, "all", "me", at(7))), 7)

    def test_what_was_pasted(self):
        link = "https://x.supabase.co/auth/v1/verify?token=abc&type=magiclink&redirect_to=https://y"
        self.assertEqual(proof(link, "a@b.c"), {"type": "magiclink", "token_hash": "abc"})
        self.assertEqual(proof("123 456", "a@b.c")["token"], "123456")
        self.assertIsNone(proof("hello", "a@b.c"))


class AgendaTest(unittest.TestCase):
    settings = {**morning.DEFAULTS, "zone": "America/Los_Angeles"}

    def event(self, title, start, end, all_day=False, location=""):
        return {"title": title, "start": start, "end": end, "all_day": all_day, "location": location, "color": "#3b7dd8"}

    def test_events(self):
        before = DAY - dt.timedelta(1)
        found = make_agenda(self.settings, at(7), [
            self.event("Dentist", at(9, 30), at(10), location="Main St\nCA"), self.event("dentist", at(9, 30), at(10)),
            self.event("Run", at(5), at(5, 30)), self.event("Flight", at(22, day=before), at(8)),
            self.event("Call", at(11), at(12), location="https://meet.example.com/x"), self.event("Trip", at(0), at(0), True)], None)
        rows = [(r["lead"], r["title"], r["detail"]) for r in found["sections"][0]["rows"]]
        self.assertEqual(rows, [("Until 8:00 AM", "Flight", ""), ("9:30 AM", "Dentist", "Main St"), ("11:00 AM", "Call", "")])
        self.assertEqual((found["date"], found["heading"]), ("Monday, December 28", "Good morning"))

    def test_too_many(self):
        events = [self.event(str(n), at(8 + n), at(9 + n)) for n in range(10)]
        section = make_agenda(self.settings, at(7), events, None, ["Work"])["sections"][0]
        self.assertEqual((len(section["rows"]), section["notes"]), (6, ["+4 more", "Couldn't read Work"]))

    def test_when(self):
        settings = {**self.settings, "start": 60, "end": 60}
        spring = dt.date(2026, 3, 8)  # Clocks change at 2 AM.
        start, end = morning.window(settings, spring)
        self.assertEqual((start.hour, end.date(), (end - start.astimezone(dt.timezone.utc))), (1, dt.date(2026, 3, 9), dt.timedelta(hours=22)))
        for text, minute in (("6", 360), ("6:30 am", 390), ("12 AM", 0), ("12:15pm", 735), ("18:30", 1110), ("25", None), ("noon", None)):
            self.assertEqual(cli.read_time(text), minute)

    def test_draws(self):
        from PIL import Image
        events = [self.event("Éva’s 🎂 party " * 9, at(9 + n), at(10 + n), location="Home") for n in range(9)]
        tasks = [{"title": "Call the bank " * 9, "due": "2026-12-20", "priority": True}, {"title": "日本 🎉"}]
        for style in card.STYLES:
            for parts in ((events, tasks), ([], None), (None, [])):
                self.assertEqual(Image.open(io.BytesIO(card.draw(make_agenda(self.settings, at(7), *parts), style))).size, (3840, 2160))


class MorningScreenTest(_HubTest):
    def setUp(self):
        super().setUp()
        self.todo = FakeCloud()
        self.addCleanup(self.todo.stop)
        self.time = at(7)
        self.jpegs = []

        def draw(agenda, style):
            self.jpegs.append(agenda)
            return b"card %d" % len(self.jpegs)
        self.screen = self.hub.morning
        for patch in (mock.patch.object(kay2do, "URL", self.todo.url), mock.patch.object(card, "draw", draw),
                      mock.patch.object(morning, "clock_is_set", lambda: True), mock.patch.object(morning, "CHECK_EVERY", -1),
                      mock.patch.object(morning, "READ_AGAIN", -1), mock.patch.object(self.screen, "now", lambda: self.time)):
            patch.start()
            self.addCleanup(patch.stop)
        self.todo.calendars["/family.ics"] = ics("SUMMARY:Dentist\nDTSTART:20261228T173000Z\nDTEND:20261228T180000Z")
        Kay2Do(self.state).verify({"type": "email", "email": "a@b.c", "token": "123456"})
        self.todo.tasks["1"] = {"id": "1", "title": "Pay bill", "done": False, "due": "2026-12-28", "created_by": FakeCloud.USER}
        self.state.update(morning={**morning.DEFAULTS, "enabled": True, "zone": "America/Los_Angeles", "tasks": True,
                                   "calendars": [{"name": "Family", "link": self.todo.url + "/family.ics", "color": "#3b7dd8"}]})
        self.tv.shown = "MY_F0001"
        self.tv.slideshow = {"value": "30", "type": "shuffleslideshow"}

    def cards(self):
        return [p for p in self.tv.photos.values() if p.startswith(b"card")]

    def up(self):
        return self.tv.photos.get(self.tv.shown, b"").startswith(b"card")

    def test_a_morning(self):
        self.time = at(5, 59)
        self.hub._work_on_tvs()
        self.assertFalse(self.cards())
        self.time = at(6)
        self.hub._work_on_tvs()
        self.assertTrue(self.up())
        self.assertEqual(self.tv.slideshow["value"], "off")
        self.assertEqual([[r["title"] for r in s["rows"]] for s in self.jpegs[0]["sections"]], [["Dentist"], ["Pay bill"]])
        self.hub._work_on_tvs()
        self.assertEqual(len(self.jpegs), 1)

        self.todo.tasks["1"]["done"] = True
        self.hub._work_on_tvs()
        self.assertEqual((self.cards(), self.up()), ([b"card 2"], True))
        self.time = at(9)
        self.hub._work_on_tvs()
        self.assertEqual((self.cards(), self.tv.shown), ([], "MY_F0001"))
        self.assertEqual(self.tv.slideshow, {"value": "30", "type": "shuffleslideshow"})
        self.assertIsNone(self.record["morning"])

    def test_put_away_on_the_tv(self):
        self.hub._work_on_tvs()
        self.tv.shown = "MY_F0001"
        self.hub._work_on_tvs()
        self.hub._work_on_tvs()
        self.assertEqual((self.cards(), self.tv.shown), ([], "MY_F0001"))
        self.time += dt.timedelta(1)
        self.hub._work_on_tvs()
        self.assertTrue(self.up())

    def test_waits_for_art_mode_and_never_interrupts(self):
        self.tv.art_mode = False
        self.hub._work_on_tvs()
        self.assertFalse(self.cards())
        self.tv.art_mode = True
        self.hub._work_on_tvs()
        self.assertTrue(self.up())
        self.tv.art_mode, self.time = False, at(9)
        selected = self.tv.names().count("select_image")
        self.hub._work_on_tvs()
        self.assertEqual(self.tv.names().count("select_image"), selected)
        self.assertFalse(self.cards())

    def test_pictures_and_slideshow_sent_while_its_up(self):
        self.hub._work_on_tvs()
        self.service.send(self.id, b"new")
        self.want(slideshowEnabled=True, slideshowMinutes=5)
        self.hub._work_on_tvs()
        self.assertTrue(self.up())
        self.assertEqual(self.tv.slideshow["value"], "off")
        self.assertEqual(self.frame["status"]["pictures"], 2)
        self.time = at(9)
        self.hub._work_on_tvs()
        self.assertEqual((self.tv.photos[self.tv.shown], self.tv.slideshow["value"]), (b"new", "5"))

    def test_comes_down_without_the_cloud_or_the_account(self):
        self.hub._work_on_tvs()
        self.service.fail_rows, self.time = True, at(9)
        with self.assertRaises(cli.CloudError):
            self.hub._work_on_tvs()
        self.assertFalse(self.cards())
        self.time = at(7)
        self.service.fail_rows = False
        self.hub._work_on_tvs()
        self.assertTrue(self.up())
        self.state.update(removed=True)
        self.hub._work_on_tvs()
        self.assertFalse(self.cards())

    def test_a_calendar_that_stops_answering(self):
        self.hub._work_on_tvs()
        self.todo.down = True
        self.hub._work_on_tvs()
        self.assertEqual((len(self.jpegs), self.up()), (1, True))
        self.assertIsNone(self.state["morning_problem"])
        # After a restart there's nothing to fall back on, so what's up stays.
        self.screen._read.clear()
        self.hub._work_on_tvs()
        self.assertEqual((len(self.jpegs), self.up()), (1, True))
        self.assertIn("Family", self.state["morning_problem"])
        self.todo.down = False
        self.screen._failed.clear()
        self.hub._work_on_tvs()
        self.assertIsNone(self.state["morning_problem"])

    def test_a_tv_that_drops_out_while_its_going_up(self):
        self.tv.save_silently = True
        self.hub._work_on_tvs()
        self.assertEqual((self.cards(), self.up()), ([b"card 1"], True))

    def test_setting_it_up(self):
        self.state.update(morning=None, kay2do=None)
        link = "https://x.supabase.co/auth/v1/verify?token=123456&type=magiclink"
        answers = ["y", "Mars", "America/Denver", "7", "6:30", "8:30", "n", "nope", "webcal://x/family.ics", "Home", "", "y",
                   "y", "a@b.c", "hello", link, "y", "dark", "y"]
        real = calendars.fetch
        with mock.patch("builtins.input", side_effect=answers), mock.patch("builtins.print"), \
                mock.patch.object(calendars, "fetch", lambda _, *rest: real(self.todo.url + "/family.ics", *rest)):
            cli.morning(self.state, self.cloud)
        saved = self.state["morning"]
        self.assertEqual((saved["start"], saved["end"], saved["zone"], saved["style"], saved["scope"]),
                         (420, 510, "America/Denver", "dark", "today"))
        self.assertEqual([c["name"] for c in saved["calendars"]], ["Home"])
        self.assertTrue(self.state["kay2do"]["refresh_token"])
        self.assertGreater(saved["preview_until"], 0)

    def test_removing_the_tv_takes_it_off(self):
        self.hub._work_on_tvs()
        with mock.patch("builtins.input", return_value="1"), mock.patch("builtins.print"):
            cli.remove_tv(self.state, self.cloud)
        self.assertFalse(self.cards())


# Only the tests written here, not HubTest's again.
for _name in dir(_HubTest):
    if _name.startswith("test_") and _name not in vars(MorningScreenTest):
        setattr(MorningScreenTest, _name, None)
del _HubTest

if __name__ == "__main__":
    unittest.main()
