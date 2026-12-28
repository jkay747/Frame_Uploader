"""The hub itself: reports in, and works towards what the owner wants on each TV.

Follows PixtureFrame/Hub/HubService.swift. Nothing is a queue of commands: the cloud says what each TV
*should* have, so a TV that was asleep catches up when it answers. The hub only makes outgoing connections.
"""

import logging
import threading
import time

from . import __version__, lan
from .cloud import CloudError, SignedOut, now
from .morning import MorningScreen
from .tv import ArtClient, NeedsApproval, NotConfirmed, TVError, TVUnreachable

log = logging.getLogger("pixturehub")

REPORT_EVERY = 60
FOLLOW_EVERY = 30
SEARCH_EVERY = 15 * 60
FIRST_RETRY = 5 * 60
LAST_RETRY = 60 * 60
HOME_ONLY = "This hub only shows Home. Guest and Party need a Mac as the hub."


class Hub:
    def __init__(self, state, cloud):
        self.state = state
        self.cloud = cloud
        self.morning = MorningScreen(self)
        self.stopped = threading.Event()
        self.online = {}
        self._searched = {}
        self._retry = {}  # TV id: (not before, the wait after that)
        self._tried = {}  # TV id: what was wanted at the last try

    @property
    def id(self):
        return self.state["hub_id"]

    @property
    def is_on(self):
        return bool(self.id) and not self.state["removed"]

    def run(self):
        if not self.is_on:
            log.warning("Not set up yet. Run: pixturehub setup")
        log.info("Hub %s, “%s”, %d TV(s)", __version__, self.state["name"], len(self.state.tvs))
        # Two loops, so the hub still reports in while it's busy putting pictures on a TV.
        threads = [threading.Thread(target=self._loop, args=args, daemon=True)
                   for args in ((self._report_if_on, REPORT_EVERY, 0), (self._work_on_tvs, FOLLOW_EVERY, 5))]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()

    def _loop(self, work, every, delay):
        self.stopped.wait(delay)
        while not self.stopped.is_set():
            pause = every
            try:
                work()
            except SignedOut as error:
                log.error("%s", error)
                pause = FIRST_RETRY
            except CloudError as error:
                log.warning("%s", error)
            except Exception:  # Nobody is there to restart it, so one bad answer mustn't end it.
                log.exception("Unexpected problem")
            self.stopped.wait(pause)

    def _report_if_on(self):
        if self.is_on:
            self.report()

    def _work_on_tvs(self):
        try:
            if self.is_on:
                self.follow()
        finally:
            # In the same loop, so only one thing talks to a TV. Without the PixtureFrame cloud too, or a
            # morning screen could stay up all day.
            self.morning.check()

    # Reporting

    def report(self):
        """Says this hub is running, and what each of its TVs is doing."""
        if not self.cloud.update_hub(self.id, {
            "name": self.state["name"], "app_version": f"Pi {__version__}", "last_seen": now(), "mode": "home",
        }):
            self._removed()
            return
        for tv in list(self.state.tvs):
            info = lan.tv_info(tv["host"])
            online = bool(info) and lan.same_tv(info, tv)
            if online and self.online.get(tv["id"]) is False:
                log.info("%s is back", tv["name"])
                self._retry.pop(tv["id"], None)
            self.online[tv["id"]] = online
            self.cloud.save_frame({
                "hub_id": self.id, "id": tv["id"], "name": tv["name"][:120], "place": self.state["name"][:120],
                "status": self.status(tv), "reported_at": now(),
            })

    def status(self, tv):
        slideshow = tv.get("slideshow") or {}
        status = {
            "online": self.online.get(tv["id"], False),
            "pictures": tv.get("pictures"),
            "slideshowEnabled": slideshow.get("enabled"),
            "slideshowMinutes": slideshow.get("minutes"),
            "slideshowShuffle": slideshow.get("shuffle"),
            "albums": [],
            "followers": [],
            "lastRefresh": tv.get("last_refresh"),
        }
        return {key: value for key, value in status.items() if value is not None}

    def _removed(self):
        log.warning("This hub was removed from the account, so it's off. Pictures already on the TVs stay.")
        self.state.update(removed=True)

    # Following what the owner wants

    def follow(self):
        # The hub first: without it the lists below are empty, which mustn't be taken as "take everything off".
        hub = self.cloud.hub(self.id)
        if hub is None:
            self._removed()
            return
        if hub["wanted_id"] != hub["applied_id"]:
            mode = (hub["wanted"] or {}).get("mode")
            self.cloud.update_hub(self.id, {
                "applied_id": hub["wanted_id"], "mode": "home", "problem": HOME_ONLY if mode not in (None, "home") else None,
            })
        frames = {frame["id"].lower(): frame for frame in self.cloud.frames(self.id)}
        for tv in list(self.state.tvs):
            if tv["id"] in frames:
                self._follow_tv(tv, frames[tv["id"]])

    def _follow_tv(self, tv, frame):
        photos = {photo["id"]: photo for photo in self.cloud.photos(self.id, tv["id"])}
        pending = frame["wanted_id"] != frame["applied_id"]
        if photos.keys() == tv["photos"].keys() and not pending:
            if self.online.get(tv["id"]) is False:
                self.search(tv)
            return

        aim = (frozenset(photos), frame["wanted_id"])
        not_before, wait = self._retry.get(tv["id"], (0, FIRST_RETRY))
        if self._tried.get(tv["id"]) == aim and time.monotonic() < not_before:
            return
        self._tried[tv["id"]] = aim

        try:
            trouble = self._apply(tv, photos, (frame["wanted"] or {}) if pending else {})
        except TVError as error:
            trouble = str(error)
        values = {"problem": trouble, "status": self.status(tv)}
        if trouble:
            log.warning("%s: %s", tv["name"], trouble)
            self._retry[tv["id"]] = (time.monotonic() + wait, min(wait * 2, LAST_RETRY))
        else:
            self._retry.pop(tv["id"], None)
            # With a problem it stays pending, and is tried again later.
            values["applied_id"] = frame["wanted_id"]
        self.cloud.update_frame(self.id, tv["id"], values)

    def _apply(self, tv, photos, wanted):
        """Brings the TV in line. Returns a problem that left something undone, if any."""
        with Session(self, tv) as session:
            on_tv = session.do(ArtClient.content_ids)
            # Pictures deleted on the TV itself are sent again, as with a Mac hub's albums.
            self.state.update_tv(tv, photos={p: content for p, content in tv["photos"].items() if content in on_tv})

            uploaded, problems = [], []
            missing = [photo for photo in photos.values() if photo["id"] not in tv["photos"]]
            for number, photo in enumerate(missing, 1):
                try:
                    content = session.upload(self.cloud.download(photo["storage_path"]), on_tv)
                except (TVUnreachable, NeedsApproval):
                    raise
                except (TVError, CloudError) as error:
                    problems.append(f"{photo['name'] or 'A picture'}: {error}")
                    if len(problems) == 3:
                        break
                    continue
                on_tv.add(content)
                uploaded.append(content)
                self.state.update_tv(tv, photos={**tv["photos"], photo["id"]: content})
                log.info("%s: put on picture %d of %d", tv["name"], number, len(missing))

            gone = {photo: content for photo, content in tv["photos"].items() if photo not in photos}
            if gone:
                session.do(lambda client: client.delete(gone.values()))
                on_tv -= set(gone.values())
                self.state.update_tv(tv, photos={p: content for p, content in tv["photos"].items() if p not in gone})
                log.info("%s: took off %d picture(s)", tv["name"], len(gone))

            self.state.update_tv(tv, pictures=len(on_tv - {(tv.get("morning") or {}).get("content_id")}))
            if uploaded or gone:
                self.state.update_tv(tv, last_refresh=f"Added {len(uploaded)}, removed {len(gone)}")
            self._show(session, tv, uploaded, bool(gone), wanted)
        if problems:
            more = f" (and {len(problems) - 1} more)" if len(problems) > 1 else ""
            return f"Couldn't put on {problems[0]}{more}"
        return None

    def _show(self, session, tv, uploaded, removed, wanted):
        keys = {"slideshowEnabled": "enabled", "slideshowMinutes": "minutes", "slideshowShuffle": "shuffle"}
        changes = {name: wanted[key] for key, name in keys.items() if wanted.get(key) is not None}
        slideshow = {"enabled": False, "minutes": 15, "shuffle": False, **(tv.get("slideshow") or {}), **changes}
        slideshow["minutes"] = min(max(int(slideshow["minutes"]), 1), 10_080)
        if tv.get("morning"):
            # The morning screen stays up. This is what the TV goes back to afterwards.
            after = dict(tv["morning"])
            if changes:
                after["slideshow"] = slideshow
            if uploaded:
                after["previous"] = uploaded[-1]
            self.state.update_tv(tv, morning=after, **({"slideshow": slideshow} if changes else {}))
            return
        if changes or (slideshow["enabled"] and (uploaded or removed)):
            session.do(lambda client: client.set_slideshow(**slideshow))
            self.state.update_tv(tv, slideshow=slideshow)
        if not uploaded or slideshow["enabled"]:
            return
        # Without a slideshow, a new picture would sit unseen in My Photos. Leave the TV alone if someone is
        # watching it, or if it plays a slideshow that was started some other way.
        try:
            if session.do(ArtClient.art_mode_is_on) and not session.do(ArtClient.slideshow_is_on):
                session.do(lambda client: client.show(uploaded[-1]))
        except TVError as error:
            log.info("%s: the pictures are on, but the TV didn't switch to the new one (%s)", tv["name"], error)

    # Reaching a TV

    def open(self, tv):
        """A connection to the TV, looking for it on the network if its address changed."""
        info = lan.tv_info(tv["host"])
        if not (info and lan.same_tv(info, tv)):
            lan.wake(tv.get("mac"), tv["host"])
            self._searched.pop(tv["id"], None)
            if not self.search(tv):
                raise TVUnreachable("The TV isn't answering. It may be asleep or off the network; "
                                    "the hub keeps trying.")
        client = ArtClient(tv["host"], tv.get("token"))
        client.connect()
        if client.token != tv.get("token"):
            self.state.update_tv(tv, token=client.token)
        return client

    def search(self, tv):
        """Looks for the TV at a new address, at most every so often. Returns whether it turned up."""
        last = self._searched.get(tv["id"])
        if last is not None and time.monotonic() - last < SEARCH_EVERY:
            return False
        self._searched[tv["id"]] = time.monotonic()
        match = next((info for info in lan.find_frames(tv, tv["host"]) if lan.same_tv(info, tv)), None)
        if not match:
            return False
        if match["host"] != tv["host"]:
            log.info("%s moved from %s to %s", tv["name"], tv["host"], match["host"])
            self.state.update_tv(tv, host=match["host"])
        self.online[tv["id"]] = True
        return True


class Session:
    """A connection to a TV that is opened again when it drops: TVs doze off, or restart their art app."""

    def __init__(self, hub, tv):
        self.hub, self.tv = hub, tv
        self.reconnects = 5

    def __enter__(self):
        self.client = self.hub.open(self.tv)
        return self

    def __exit__(self, *_):
        self.client.close()

    def _reconnect(self, error):
        self.client.close()
        if not self.reconnects:
            raise error
        self.reconnects -= 1
        log.info("%s: connecting again after: %s", self.tv["name"], error)
        self.client = self.hub.open(self.tv)

    def do(self, work):
        try:
            return work(self.client)
        except TVUnreachable as error:
            self._reconnect(error)
            return work(self.client)

    def upload(self, jpeg, on_tv):
        try:
            return self.client.upload(jpeg)
        except (NotConfirmed, TVUnreachable) as error:
            self._reconnect(error)
            # The TV may have saved it without saying so. Sending it again would leave it there twice.
            new = self.client.content_ids() - on_tv
            if len(new) == 1:
                return new.pop()
            return self.client.upload(jpeg)
