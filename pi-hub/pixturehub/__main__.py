"""pixturehub: run the hub, or set it up from a terminal."""

import argparse
import datetime as dt
import fcntl
import logging
import os
import re
import sys
import time
import uuid
import zoneinfo

from . import __version__, calendars, lan
from .calendars import CalendarError
from .cloud import SIGN_IN_PAGE, Cloud, CloudError, now
from .hub import Hub
from .kay2do import proof
from .morning import COLORS, clock
from .state import State
from .tv import ArtClient, TVError


def ask(question, default=""):
    answer = input(f"{question}{f' [{default}]' if default else ''}: ").strip()
    return answer or default


def yes(question, default):
    return ask(f"{question} (y/n)", "y" if default else "n").lower().startswith("y")


def sign_in(state, cloud):
    if state["refresh_token"] and ask(f"Signed in as {state['email']}. Keep this account? (y/n)", "y").lower().startswith("y"):
        return
    while True:
        email = ask("Your PixtureFrame account's email").lower()
        try:
            cloud.send_code(email, SIGN_IN_PAGE)
            break
        except CloudError as error:
            print(f"  {error}\n  Use the email you sign in to PixtureFrame with on your Mac.")
    print("  Sent. Type the code from the email. Don't tap its link: that uses up the code.")
    owner = state["user_id"]
    while True:
        code = re.sub(r"\s", "", ask("Code"))
        try:
            cloud.verify({"type": "email", "email": email, "token": code})
            break
        except CloudError as error:
            print(f"  {error}")
            if ask("Send a new code? (y/n)", "n").lower().startswith("y"):
                try:
                    cloud.send_code(email, SIGN_IN_PAGE)
                except CloudError as resend:
                    print(f"  {resend}")
    if owner and owner != state["user_id"]:
        # A hub belongs to one account: on another one this Pi is a new hub.
        state.update(hub_id=None)


def register(state, cloud):
    name = ask("Name of this house", state["name"] or "Home")[:80]
    if state["removed"]:
        state.update(hub_id=None)
    if not state["hub_id"]:
        # Forget what an earlier hub put on the TVs: those pictures stay, and this hub's own start fresh.
        for tv in state.tvs:
            tv["photos"] = {}
        state.update(hub_id=str(uuid.uuid4()))
    state.update(name=name, removed=False)
    cloud.save_hub({"id": state["hub_id"], "name": name, "app_version": f"Pi {__version__}", "last_seen": now()})


def add_tvs(state):
    print("\nLooking for Frame TVs on this network (up to a minute)…")
    found = lan.find_frames()
    while not found:
        host = ask("None found. Turn the TV on with its remote, then press Return to look again, or type its IP address "
                   "(“skip” to do this later)")
        if host == "skip":
            return
        info = lan.tv_info(host) if host else None
        found = [info] if info and info["is_frame"] else lan.find_frames()
    for info in found:
        known = next((tv for tv in state.tvs if lan.same_tv(tv, info)), None)
        question = "Pair it again?" if known else "Add it?"
        if not ask(f"\n{info['name']} at {info['host']}. {question} (y/n)", "n" if known else "y").lower().startswith("y"):
            continue
        name = ask("  What should it be called", known["name"] if known else info["name"])
        token = pair(info["host"])
        if token is None:
            continue
        tv = known or {"id": str(uuid.uuid4()), "photos": {}}
        tv.update(name=name, host=info["host"], device_id=info["device_id"], mac=info["mac"], token=token)
        if not known:
            state.tvs.append(tv)
        state.save()
        print(f"  {name} is paired.")


def pair(host):
    """The TV's token ("" if it doesn't use one), or None if it wasn't paired."""
    while True:
        input("  Turn the TV on with its remote so it shows a channel or the home screen, not art. Then press Return,\n"
              "  and choose Allow when the TV asks about “PixtureFrame Hub”. ")
        try:
            with ArtClient(host, patience=60) as client:
                client.content_ids()
                return client.token or ""
        except TVError as error:
            print(f"  {error}")
            print("  If it never asks: on the TV, Settings › All Settings › Connection › External Device Manager › Device\n"
                  "  Connection Manager. Set Access Notification to First Time Only, and allow PixtureFrame Hub in Device List.")
            if not ask("  Try again? (y/n)", "y").lower().startswith("y"):
                return None


def setup(state, cloud):
    print("PixtureFrame hub setup\n")
    sign_in(state, cloud)
    register(state, cloud)
    add_tvs(state)
    Hub(state, cloud).report()
    print(f"\nDone. “{state['name']}” is in Remote Frames & Hub in PixtureFrame on your Mac, with {len(state.tvs)} TV(s).")


def remove_tv(state, cloud):
    for number, tv in enumerate(state.tvs, 1):
        print(f"{number}. {tv['name']} at {tv['host']}")
    answer = ask("Number of the TV to remove (its pictures stay on it)")
    if not answer.isdigit() or not 1 <= int(answer) <= len(state.tvs):
        print("Nothing removed.")
        return
    tv = state.tvs[int(answer) - 1]
    if tv.get("morning"):
        try:
            Hub(state, cloud).morning.take_down(tv)
        except TVError as error:
            print(f"The morning screen couldn't be taken off the TV ({error}). Delete it there, in Art › My Photos.")
    if state["hub_id"] and not state["removed"]:
        cloud.remove_frame(state["hub_id"], tv["id"])
    state.tvs.remove(tv)
    state.save()
    print(f"Removed {tv['name']}.")


def morning(state, cloud):
    """Sets up the morning screen."""
    screen = Hub(state, cloud).morning
    settings = screen.settings
    if not state.tvs:
        sys.exit("Set up the hub and a TV first: pixturehub setup")
    print("The morning screen shows the day's calendar and Kay2-dos on the TV, then goes back to your pictures.\n")
    settings["enabled"] = yes("Show it", True)
    settings["preview_until"] = 0
    if not settings["enabled"]:
        state.update(morning=settings)
        print("It's off.")
        return
    ask_when(settings, first_time=not state["morning"])
    ask_calendars(settings)
    settings["tasks"] = yes("\nShow your Kay2-dos", settings["tasks"] or not state["morning"]) and kay2do_sign_in(screen.kay2do)
    if settings["tasks"]:
        only_today = yes("Only ones due today, late or starred", settings["scope"] == "today")
        settings["scope"] = "today" if only_today else "all"
    if not (settings["calendars"] or settings["tasks"]):
        settings["enabled"] = False
        state.update(morning=settings)
        print("There's nothing to show without a calendar or Kay2-dos, so it's off.")
        return
    if len(state.tvs) > 1:
        chosen = [tv["id"] for tv in state.tvs if yes(f"Show it on {tv['name']}", settings["tvs"] is None or tv["id"] in settings["tvs"])]
        settings["tvs"] = None if len(chosen) == len(state.tvs) else chosen
    while True:
        style = ask("Look: light, dark or warm", settings["style"]).lower()
        if style in ("light", "dark", "warm"):
            settings["style"] = style
            break
    state.update(morning=settings)

    print("\nToday it would say:")
    agenda = screen.agenda(screen.now())
    for section in agenda["sections"] if agenda else []:
        print(f"\n  {section['title']}")
        for row in section["rows"]:
            print("    " + "  ".join(filter(None, (row["lead"], "*" if row["starred"] else "", row["title"], row["detail"]))))
        for note in section["notes"]:
            print(f"    {note}")
    if state["morning_problem"]:
        print(f"\n  {state['morning_problem']}")
    print()
    if yes("Show it on the TV for the next 10 minutes, to see how it looks", True):
        for tv in state.tvs:
            state.update_tv(tv, morning_done=None)
        settings["preview_until"] = time.time() + 10 * 60
        state.update(morning=settings)
        print("It goes up within a minute or two, if the TV is in Art Mode.")
    print("Done. Run this again to change anything.")


def ask_when(settings, first_time):
    zone = os.path.realpath("/etc/localtime").partition("zoneinfo/")[2] or "UTC" if first_time else settings["zone"]
    while True:
        zone = ask("Time zone of this house, like America/Los_Angeles", zone)
        try:
            print(f"  It's {clock(dt.datetime.now(zoneinfo.ZoneInfo(zone)))} there.")
            settings["zone"] = zone
            break
        except (zoneinfo.ZoneInfoNotFoundError, ValueError, OSError):
            print("  That isn't a time zone. They're written like America/Denver or Europe/London.")
            zone = ""
    for key, question in (("start", "Show it from"), ("end", "Until")):
        while True:
            minute = read_time(ask(question, clock(dt.time(*divmod(settings[key], 60)))))
            if minute is not None and (key == "start" or minute > settings["start"]):
                settings[key] = minute
                break
            print("  Type a time like 6:30 AM" + (", later than the start." if key == "end" else "."))
    settings["days"] = list(range(5 if yes("Only Monday to Friday", len(settings["days"]) == 5) else 7))


def read_time(text):
    """Minutes after midnight, from "6", "6:30 AM" or "18:30". None if it isn't a time."""
    match = re.fullmatch(r"(\d{1,2})(?::(\d\d))?\s*([ap])?\.?(?:m\.?)?", text.strip().lower())
    if not match:
        return None
    hour, minute, half = int(match[1]), int(match[2] or 0), match[3]
    if half:
        if not 1 <= hour <= 12:
            return None
        hour = hour % 12 + (12 if half == "p" else 0)
    return hour * 60 + minute if hour < 24 and minute < 60 else None


def ask_calendars(settings):
    print("""
Calendars. Each one has a private link the hub can read it with. On a computer:
  Google:   calendar.google.com, Settings, the calendar's name, Integrate calendar, Secret address in iCal format
  Outlook:  Outlook on the web, Settings, Calendar, Shared calendars, Publish a calendar, Can view all details, ICS link
  iCloud:   icloud.com/calendar, the button beside the calendar's name, turn on Public Calendar, copy the link
Anyone who has a link can read that calendar, so keep it to yourself.""")
    zone = zoneinfo.ZoneInfo(settings["zone"])
    kept = []
    for calendar in settings["calendars"]:
        if yes(f"Keep {calendar['name']}", True):
            kept.append(calendar)
    while True:
        text = ask("Paste a calendar's link" + (", or press Return if that's all" if kept else ", or press Return for none"))
        if not text:
            break
        try:
            link = calendars.clean_link(text)
            if any(calendar["link"] == link for calendar in kept):
                print("  That one's already here.")
                continue
            print("  Reading it…")
            name, events = calendars.fetch(link, dt.datetime.now(zone).date(), zone)
        except CalendarError as error:
            print(f"  {error}")
            continue
        name = ask(f"  It works, with {len(events)} event(s) today. What should it be called", name or "Calendar")
        used = {calendar["color"] for calendar in kept}
        color = next((c for c in COLORS if c not in used), COLORS[len(kept) % len(COLORS)])
        kept.append({"name": name, "link": link, "color": color})
    settings["calendars"] = kept
    if kept:
        settings["locations"] = yes("Show where events are", settings["locations"])


def kay2do_sign_in(account):
    """Whether it's signed in."""
    if account.email and yes(f"  Signed in to Kay2-Do as {account.email}. Keep this account?", True):
        return True
    while True:
        email = ask("  Your Kay2-Do email, or press Return to skip").lower()
        if not email:
            return False
        try:
            account.send_code(email)
        except CloudError as error:
            print(f"  {error}")
            continue
        print("  Sent. Copy the sign-in link from the email (hold or right-click it) without opening it: it works once.")
        while True:
            pasted = ask("  Paste the link, or type the code if there is one, or press Return to start over")
            if not pasted:
                break
            wanted = proof(pasted, email)
            if not wanted:
                print("  That isn't a sign-in link or a code.")
                continue
            try:
                account.verify(wanted)
                return True
            except CloudError as error:
                print(f"  {error}")


def status(state):
    if not state["hub_id"]:
        print("Not set up yet. Run: pixturehub setup")
        return
    print(f"“{state['name']}”, signed in as {state['email']}, version {__version__}")
    if state["removed"]:
        print("Removed from the account, so it's off. Run: pixturehub setup")
    for tv in state.tvs:
        info = lan.tv_info(tv["host"])
        answering = "answering" if info and lan.same_tv(info, tv) else "not answering"
        print(f"  {tv['name']} at {tv['host']}: {answering}, {len(tv['photos'])} sent picture(s) on it")
    settings = state["morning"] or {}
    if settings.get("enabled"):
        start, end = (clock(dt.time(*divmod(settings[key], 60))) for key in ("start", "end"))
        print(f"  Morning screen: {start} to {end}, {len(settings['calendars'])} calendar(s){', Kay2-dos' if settings['tasks'] else ''}")
        if state["morning_problem"]:
            print(f"    {state['morning_problem']}")


def main():
    parser = argparse.ArgumentParser(prog="pixturehub", description="PixtureFrame hub for a Raspberry Pi")
    parser.add_argument("command", choices=["setup", "add-tv", "remove-tv", "morning", "status", "run"])
    command = parser.parse_args().command
    folder = os.environ.get("PIXTUREHUB_STATE", "/var/lib/pixturehub")

    if command != "status":
        # Two at once would use up each other's sign-in.
        lock = open(os.path.join(folder, "lock"), "w")  # noqa: SIM115 (held until exit)
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            sys.exit("The hub is running. Stop it first: sudo systemctl stop pixturehub")

    state = State(folder)
    cloud = Cloud(state)
    try:
        if command == "run":
            logging.basicConfig(level=logging.INFO, format="%(message)s")
            Hub(state, cloud).run()
        elif command == "setup":
            setup(state, cloud)
        elif command == "add-tv":
            add_tvs(state)
        elif command == "remove-tv":
            remove_tv(state, cloud)
        elif command == "morning":
            morning(state, cloud)
        else:
            status(state)
    except CloudError as error:
        sys.exit(str(error))
    except (KeyboardInterrupt, EOFError):
        sys.exit("\nStopped.")


if __name__ == "__main__":
    main()
