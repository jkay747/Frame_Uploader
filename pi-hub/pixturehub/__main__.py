"""pixturehub: run the hub, or set it up from a terminal."""

import argparse
import fcntl
import logging
import os
import re
import sys
import uuid

from . import __version__, lan
from .cloud import Cloud, CloudError, now
from .hub import Hub
from .state import State
from .tv import ArtClient, TVError


def ask(question, default=""):
    answer = input(f"{question}{f' [{default}]' if default else ''}: ").strip()
    return answer or default


def sign_in(state, cloud):
    if state["refresh_token"] and ask(f"Signed in as {state['email']}. Keep this account? (y/n)", "y").lower().startswith("y"):
        return
    while True:
        email = ask("Your PixtureFrame account's email").lower()
        try:
            cloud.send_code(email)
            break
        except CloudError as error:
            print(f"  {error}\n  Use the email you sign in to PixtureFrame with on your Mac.")
    print("  Sent. Type the code from the email. Don't tap its link: that uses up the code.")
    owner = state["user_id"]
    while True:
        code = re.sub(r"\s", "", ask("Code"))
        try:
            cloud.verify(email, code)
            break
        except CloudError as error:
            print(f"  {error}")
            if ask("Send a new code? (y/n)", "n").lower().startswith("y"):
                try:
                    cloud.send_code(email)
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
    if state["hub_id"] and not state["removed"]:
        cloud.remove_frame(state["hub_id"], tv["id"])
    state.tvs.remove(tv)
    state.save()
    print(f"Removed {tv['name']}.")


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


def main():
    parser = argparse.ArgumentParser(prog="pixturehub", description="PixtureFrame hub for a Raspberry Pi")
    parser.add_argument("command", choices=["setup", "add-tv", "remove-tv", "status", "run"])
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
        else:
            status(state)
    except CloudError as error:
        sys.exit(str(error))
    except (KeyboardInterrupt, EOFError):
        sys.exit("\nStopped.")


if __name__ == "__main__":
    main()
