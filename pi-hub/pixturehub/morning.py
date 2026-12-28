"""The morning screen: the day's calendar and Kay2-dos on the TVs between two times, then back to the pictures.

Follows PixtureFrame/Morning/MorningScreen.swift. It's one picture, put up on its own with the slideshow off.
A changed calendar or a finished Kay2-do swaps in a new one, and picking another picture on the TV puts it
away until tomorrow. It never interrupts someone watching TV, and never wakes a TV that's asleep.
"""

import datetime as dt
import hashlib
import json
import logging
import os
import time
import zoneinfo

from . import calendars, card, lan
from .calendars import CalendarError
from .cloud import CloudError
from .kay2do import Kay2Do
from .tv import ArtClient, TVError, TVUnreachable

log = logging.getLogger("pixturehub")

CHECK_EVERY = 55
READ_AGAIN = 10 * 60  # Google, Outlook and iCloud don't refresh these links faster than this anyway.
KEEP_FOR = 3 * 60 * 60
RETRY = 5 * 60
ROW_LIMIT = 8
COLORS = ("#3b7dd8", "#d9822b", "#4a9d5b", "#a259c4", "#cf4a4a", "#2a9d9d", "#b59a2a", "#7a7a7a")
DEFAULTS = {
    "enabled": False, "start": 6 * 60, "end": 9 * 60, "days": [0, 1, 2, 3, 4, 5, 6],  # Monday is 0
    "zone": "UTC", "style": "light", "calendars": [], "locations": True, "tasks": False, "scope": "today",
    "tvs": None,  # None: every TV
    "preview_until": 0,
}


def clock_is_set():
    """A Pi has no clock of its own, so just after starting it can be hours behind, or on the wrong day."""
    folder = "/run/systemd/timesync"
    return not os.path.isdir(folder) or os.path.exists(folder + "/synchronized")


def window(settings, day):
    """When it's up on `day`. An end that isn't after the start means the end of the day."""
    zone = zoneinfo.ZoneInfo(settings["zone"])
    midnight = dt.datetime.combine(day, dt.time(), zone)

    def at(minute):
        return midnight.replace(hour=minute // 60, minute=minute % 60)

    start, end = settings["start"], settings["end"]
    return at(start), at(end) if end > start else dt.datetime.combine(day + dt.timedelta(1), dt.time(), zone)


def clock(time_of_day):
    return time_of_day.strftime("%I:%M %p").lstrip("0")


def day_events(events, start):
    """All-day ones first, then by time. One that's in two calendars is shown once, and one that was over
    before the morning screen went up is left out."""
    midnight = start.replace(hour=0, minute=0)
    seen, kept = set(), []
    for event in sorted(events, key=lambda e: (not e["all_day"], e["start"], e["title"])):
        same = (event["title"].lower(), event["all_day"] or (event["start"], event["end"]))
        over = event["end"] <= midnight if event["all_day"] else event["end"] <= start and event["start"] < start
        if same not in seen and not over:
            seen.add(same)
            kept.append(event)
    return kept


def make_agenda(settings, now, events, tasks, unread=(), no_tasks=False):
    """What's drawn. `events` or `tasks` None: that part isn't on the screen. `unread`: calendars that failed."""
    start, _ = window(settings, now.date())
    midnight = start.replace(hour=0, minute=0)
    tomorrow = midnight + dt.timedelta(1)

    def section(title, rows, empty, problems):
        notes = list(problems)
        if len(rows) + len(notes) > ROW_LIMIT:
            # The "+N more" line takes a row's place.
            shown = ROW_LIMIT - 1 - len(notes)
            notes.insert(0, f"+{len(rows) - shown} more")
            rows = rows[:shown]
        return {"title": title, "rows": rows, "notes": notes or ([] if rows else [empty])}

    sections = []
    if events is not None:
        rows = []
        for event in day_events(events, start):
            if event["all_day"] or (event["start"] <= midnight and event["end"] >= tomorrow):
                lead = "All day"
            elif event["start"] < midnight:
                lead = "Until " + clock(event["end"])
            else:
                lead = clock(event["start"])
            # Only a location's first line: the rest is usually a street address or a meeting link.
            place = (event["location"].strip().splitlines() or [""])[0].strip()
            rows.append({"lead": lead, "title": event["title"], "color": event["color"], "starred": False, "late": False,
                         "detail": place if settings["locations"] and "://" not in place else ""})
        problems = [f"Couldn't read {' or '.join(unread)}"] if unread else []
        sections.append(section("Today", rows, "Nothing on the calendar today.", problems))
    if tasks is not None:
        rows, today = [], now.date().isoformat()
        for task in tasks:
            due = (task.get("due") or "")[:10]
            rows.append({"lead": "", "title": task.get("title") or "", "color": None, "starred": bool(task.get("priority")),
                         "late": bool(due) and due < today,
                         "detail": "" if not due or due > today else "Today" if due == today else "Late"})
        sections.append(section("Kay2-dos", rows, "Nothing to do. Nice.", ["Couldn't read your Kay2-dos"] if no_tasks else []))
    greeting = "Good morning" if start.hour < 12 else "Good afternoon" if start.hour < 17 else "Good evening"
    return {"date": f"{now:%A}, {now:%B} {now.day}", "heading": greeting, "sections": sections}


class MorningScreen:
    def __init__(self, hub):
        self.hub = hub
        self.state = hub.state
        self.kay2do = Kay2Do(self.state)
        self._checked = None
        self._not_before = {}  # TV id: when to try again
        self._read = {}  # What was read, by calendar link or "tasks": (when, day, value)
        self._failed = {}  # The same keys: when it last failed

    @property
    def settings(self):
        return {**DEFAULTS, **(self.state["morning"] or {})}

    def now(self):
        return dt.datetime.now(zoneinfo.ZoneInfo(self.settings["zone"]))

    def is_time(self, now):
        settings = self.settings
        if not (self.hub.is_on and settings["enabled"] and (settings["calendars"] or settings["tasks"])):
            return False
        if now.timestamp() < settings["preview_until"]:
            return True
        start, end = window(settings, now.date())
        return now.weekday() in settings["days"] and start <= now < end

    # What's on it

    def _fresh(self, key, day, read):
        """What `read` gives, at most ten minutes old. If it fails, today's last answer does for a few hours."""
        last = self._read.get(key)
        age = time.monotonic() - last[0] if last and last[1] == day else None
        if age is not None and age < READ_AGAIN:
            return last[2]
        failed = self._failed.get(key)
        try:
            if failed and time.monotonic() - failed[0] < CHECK_EVERY * 2:
                raise failed[1]
            value = read()
        except (CalendarError, CloudError) as error:
            if not failed or failed[1] is not error:
                self._failed[key] = (time.monotonic(), error)
            if age is not None and age < KEEP_FOR:
                return last[2]
            raise
        self._failed.pop(key, None)
        self._read[key] = (time.monotonic(), day, value)
        return value

    def agenda(self, now):
        """Today's screen, or None if nothing could be read."""
        settings, day = self.settings, now.date()
        events, unread, problems = None, [], []
        if settings["calendars"]:
            events = []
            for calendar in settings["calendars"]:
                try:
                    found = self._fresh(calendar["link"], day, lambda: calendars.fetch(calendar["link"], day, now.tzinfo)[1])
                    events += [{**event, "color": calendar["color"]} for event in found]
                except CalendarError as error:
                    unread.append(calendar["name"])
                    problems.append(f"{calendar['name']}: {error}")
        tasks, no_tasks = None, False
        if settings["tasks"]:
            try:
                tasks = self._fresh("tasks", day, lambda: self.kay2do.tasks(settings["scope"], now))
            except CloudError as error:
                tasks, no_tasks = [], True
                problems.append(f"Kay2-dos: {error}")
        problem = " ".join(problems) or None
        if problem != self.state["morning_problem"]:
            if problem:
                log.warning("Morning screen: %s", problem)
            self.state.update(morning_problem=problem)
        if len(unread) == len(settings["calendars"]) and (no_tasks or not settings["tasks"]):
            return None
        return make_agenda(settings, now, events, tasks, unread, no_tasks)

    # Putting it up and taking it down

    def check(self):
        settings, up = self.settings, any(tv.get("morning") for tv in self.state.tvs)
        if not (up or settings["enabled"]) or not clock_is_set():
            return
        if self._checked is not None and time.monotonic() - self._checked < CHECK_EVERY:
            return
        self._checked = time.monotonic()
        now = self.now()
        is_time, agenda = self.is_time(now), None
        if is_time:
            agenda = self.agenda(now)
        for tv in list(self.state.tvs):
            wanted = is_time and (settings["tvs"] is None or tv["id"] in settings["tvs"]) \
                and tv.get("morning_done") != now.date().isoformat()
            if not (wanted and agenda or not wanted and tv.get("morning")):
                continue
            if time.monotonic() < self._not_before.get(tv["id"], 0) or not self._answers(tv):
                continue
            try:
                if wanted:
                    self._show(tv, agenda, settings["style"], now)
                else:
                    self.take_down(tv)
            except (TVError, ImportError, OSError) as error:
                self._not_before[tv["id"]] = time.monotonic() + RETRY
                log.warning("%s: the morning screen didn't change (%s)", tv["name"], error)

    def _answers(self, tv):
        info = lan.tv_info(tv["host"])
        return bool(info and lan.same_tv(info, tv)) or self.hub.search(tv)

    def _show(self, tv, agenda, style, now):
        from .hub import Session
        up = tv.get("morning")
        key = hashlib.sha256(json.dumps([agenda, style]).encode()).hexdigest()
        with Session(self.hub, tv) as session:
            if not _art_mode(session):
                return
            current = session.do(ArtClient.current)
            if up and up["shown"] and current and current != up["content_id"]:
                # Someone picked another picture: they're done with it for today.
                log.info("%s: the morning screen was put away on the TV", tv["name"])
                self.state.update_tv(tv, morning_done=now.date().isoformat())
                self._remove(session, tv, showing=False)
                return
            if not up or up["key"] != key:
                jpeg = card.draw(agenda, style)
                slideshow = up["slideshow"] if up else session.do(ArtClient.slideshow)
                content = session.upload(jpeg, session.do(ArtClient.content_ids))
                # Saved before anything else, so it's never forgotten on the TV.
                up = {"content_id": content, "key": key, "shown": False, "slideshow": slideshow,
                      "previous": up["previous"] if up else current,
                      "old": [*up["old"], up["content_id"]] if up else []}
                self.state.update_tv(tv, morning=up)
            if not up["shown"]:
                if not up["slideshow"] or up["slideshow"]["enabled"]:
                    session.do(lambda client: client.set_slideshow(False, 15, False))
                session.do(lambda client: client.show(up["content_id"]))
                up = {**up, "shown": True}
                self.state.update_tv(tv, morning=up)
                log.info("%s: the morning screen is up", tv["name"])
            if up["old"]:
                session.do(lambda client: client.delete(up["old"]))
                self.state.update_tv(tv, morning={**up, "old": []})

    def take_down(self, tv):
        from .hub import Session
        with Session(self.hub, tv) as session:
            # Only if it's what's showing: choosing a picture would pull someone out of what they're watching.
            showing = _art_mode(session) and session.do(ArtClient.current) in (None, tv["morning"]["content_id"])
            self._remove(session, tv, showing)
        log.info("%s: the morning screen is off", tv["name"])

    def _remove(self, session, tv, showing):
        """Back to the picture and slideshow from before."""
        up = tv["morning"]
        slideshow = up["slideshow"] or tv.get("slideshow")
        try:
            if showing and up["previous"]:
                session.do(lambda client: client.show(up["previous"]))
        except TVUnreachable:
            raise
        except TVError as error:
            log.info("%s: the earlier picture didn't come back (%s)", tv["name"], error)
        try:
            # Not over one that someone has started since.
            if slideshow and slideshow["enabled"] and not session.do(ArtClient.slideshow_is_on):
                session.do(lambda client: client.set_slideshow(**slideshow))
        except TVUnreachable:
            raise
        except TVError as error:
            log.info("%s: the slideshow didn't start again (%s)", tv["name"], error)
        mine = session.do(ArtClient.content_ids) & {up["content_id"], *up["old"]}
        if mine:
            session.do(lambda client: client.delete(mine))
        self.state.update_tv(tv, morning=None)


def _art_mode(session):
    try:
        return session.do(ArtClient.art_mode_is_on)
    except TVUnreachable:
        raise
    except TVError:
        return True  # Older firmware may not say.
