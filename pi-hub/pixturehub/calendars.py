"""Calendars, read through the private link that Google, Outlook and iCloud each give a calendar.

A link needs no sign-in and can only read, and only the one calendar. Signing in instead would need Google's
approval of the app, a way to do it without a screen (Google's sign-in for devices doesn't cover calendars),
and for iCloud a password that opens the owner's mail and contacts too.
"""

import datetime as dt
import http.client
import re
import urllib.error
import urllib.parse
import urllib.request

LARGEST = 60_000_000


class CalendarError(Exception):
    """Never holds the link, because these are logged and the link is all it takes to read the calendar."""


def clean_link(text):
    link = text.strip().strip("<>\"'")
    link = re.sub(r"^webcals?://", "https://", link, flags=re.I)
    if not re.match(r"https://[^/\s]+/\S+$", link, re.I):
        raise CalendarError("That isn't a calendar link. It starts with https:// or webcal://.")
    return link


def _lines(stream):
    """Whole lines: long ones are folded, with a space at the start of each continuation."""
    held, size = None, 0
    for raw in stream:
        size += len(raw)
        if size > LARGEST:
            raise CalendarError("This calendar is too large.")
        raw = raw.rstrip(b"\r\n")
        if raw[:1] in (b" ", b"\t") and held is not None:
            held.append(raw[1:])
            continue
        if held is not None:
            yield b"".join(held).decode("utf-8", "replace")
        held = [raw]
    if held is not None:
        yield b"".join(held).decode("utf-8", "replace")


def _matters(event, day):
    """Whether an event, as its lines, could fall on `day`. When in doubt, yes."""
    values = {}
    for line in event:
        name = re.match(r"[A-Z-]+", line)
        if name:
            values.setdefault(name.group(), line)

    def date(name):
        found = re.match(r"\d{8}", values.get(name, "").rsplit(":", 1)[-1])
        return found and found.group()

    def shifted(days):
        return (day + dt.timedelta(days)).strftime("%Y%m%d")

    start = date("DTSTART")
    if not start or "RANGE=" in values.get("RECURRENCE-ID", ""):
        return True
    if "RECURRENCE-ID" not in values and ("RRULE" in values or "RDATE" in values):
        until = re.search(r"UNTIL=(\d{8})", values.get("RRULE", ""))
        return start <= shifted(2) and ("RDATE" in values or not until or until.group(1) >= shifted(-35))
    end = date("DTEND") or (shifted(0) if "DURATION" in values and start >= shifted(-60) else start)
    if start <= shifted(2) and end >= shifted(-2):
        return True
    # A moved or cancelled occurrence also has to stop the original one from showing.
    original = date("RECURRENCE-ID")
    return bool(original) and shifted(-2) <= original <= shifted(2)


def _trimmed(stream, day):
    """The calendar without events that can't be on `day`. A link gives every event since the calendar
    began, and reading them all properly would take a Pi Zero minutes and most of its memory."""
    kept, event = [], None
    for line in _lines(stream):
        if not kept and line.lstrip("\ufeff").strip().upper() != "BEGIN:VCALENDAR":
            raise CalendarError("That link doesn't lead to a calendar. Check that it's the iCal or ICS one.")
        marker = line.strip().upper()
        if marker == "BEGIN:VEVENT":
            event = []
        if event is None:
            kept.append(line.lstrip("\ufeff"))
            continue
        event.append(line)
        if marker == "END:VEVENT":
            if _matters(event, day):
                kept += event
            event = None
    if not kept or kept[-1].strip().upper() != "END:VCALENDAR":
        # Never a shorter day than the real one.
        raise CalendarError("The calendar didn't arrive whole." if kept else "That link leads to an empty page.")
    return "\r\n".join(kept) + "\r\n"


def fetch(link, day, zone):
    """The calendar's own name, and its events on `day`."""
    request = urllib.request.Request(link, headers={"User-Agent": "PixtureFrame-Hub", "Accept": "text/calendar, */*"})
    try:
        with urllib.request.urlopen(request, timeout=30) as reply:
            text = _trimmed(reply, day)
    except urllib.error.HTTPError as error:
        gone = error.code in (401, 403, 404, 410)
        raise CalendarError("The link has stopped working, or was never right. Copy it again from the calendar's settings."
                            if gone else f"The calendar service answered with error {error.code}.") from None
    except (OSError, http.client.HTTPException, ValueError) as error:
        raise CalendarError(f"Couldn't reach the calendar ({type(error).__name__}).") from None
    return read(text, day, zone, link)


def read(text, day, zone, link=""):
    try:
        import icalendar
        import recurring_ical_events
    except ImportError as error:
        raise CalendarError("The calendar reader isn't installed. Run install.sh again.") from error
    midnight = dt.datetime.combine(day, dt.time(), zone)
    tomorrow = dt.datetime.combine(day + dt.timedelta(1), dt.time(), zone)
    try:
        calendar = icalendar.Calendar.from_ical(text)
        found = recurring_ical_events.of(calendar, skip_bad_series=True).between(midnight, tomorrow)
        name = str(calendar.get("X-WR-CALNAME") or "")
        # A Google calendar's address is in its link, and names the person whose answers to invitations count.
        owners = {part.lower() for part in [name, *urllib.parse.unquote(link).split("/")] if "@" in part}
        events = [_event(item, zone) for item in found if not _is_off(item, owners)]
    except Exception as error:  # Whatever a calendar service writes, it only costs this calendar.
        raise CalendarError(f"The calendar couldn't be read ({type(error).__name__}).") from None
    return name, events


def _is_off(item, owners):
    if str(item.get("STATUS", "")).upper() == "CANCELLED":
        return True
    guests = item.get("ATTENDEE") or []
    for guest in guests if isinstance(guests, list) else [guests]:
        address = re.sub(r"^mailto:", "", str(guest), flags=re.I).lower()
        if address in owners and str(guest.params.get("PARTSTAT", "")).upper() == "DECLINED":
            return True
    return False


def _event(item, zone):
    start = item["DTSTART"].dt
    end = item["DTEND"].dt if item.get("DTEND") else start
    all_day = not isinstance(start, dt.datetime)

    def at(value):
        if not isinstance(value, dt.datetime):
            return dt.datetime.combine(value, dt.time(), zone)
        # A time with no zone means that time wherever you are.
        return value.replace(tzinfo=zone) if value.tzinfo is None else value.astimezone(zone)

    return {"title": str(item.get("SUMMARY") or "").strip() or "Busy", "start": at(start), "end": at(end),
            "all_day": all_day, "location": str(item.get("LOCATION") or "")}
