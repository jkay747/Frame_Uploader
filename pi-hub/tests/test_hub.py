"""Run from pi-hub: python3 -m unittest discover tests   (needs websocket-client and websockets)"""

import ipaddress
import os
import sys
import tempfile
import threading
import time
import unittest
import uuid
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [HERE, os.path.dirname(HERE)]

from fakes import FakeCloud, FakeTV, certificate  # noqa: E402
from pixturehub import __main__ as cli  # noqa: E402
from pixturehub import cloud as cloud_module  # noqa: E402
from pixturehub import hub as hub_module  # noqa: E402
from pixturehub import lan  # noqa: E402
from pixturehub.cloud import Cloud, CloudError, SignedOut  # noqa: E402
from pixturehub.hub import HOME_ONLY, Hub  # noqa: E402
from pixturehub.state import State  # noqa: E402
from pixturehub.tv import ArtClient, NeedsApproval  # noqa: E402


class HubTest(unittest.TestCase):
    secured = False

    @classmethod
    def setUpClass(cls):
        cls.folder = tempfile.TemporaryDirectory()
        cls.pem = certificate(cls.folder.name)

    @classmethod
    def tearDownClass(cls):
        cls.folder.cleanup()

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.tv = FakeTV(self.pem, secured=self.secured)
        self.addCleanup(lambda: self.tv.stop())
        self.service = FakeCloud()
        self.addCleanup(self.service.stop)
        for patch in (mock.patch.object(cloud_module, "URL", self.service.url),
                      mock.patch.object(lan, "wake"),
                      mock.patch.object(lan, "find_frames", side_effect=lambda *_: [
                          i for i in map(lan.tv_info, ("127.0.0.1", "127.0.0.2")) if i])):
            patch.start()
            self.addCleanup(patch.stop)

        self.state = State(folder.name)
        self.cloud = Cloud(self.state)
        # The real setup, with a wrong code first.
        answers = ["Owner@Example.com", "000000", "n", "123 456", "Beach house", "y", "Living room", ""]
        with mock.patch("builtins.input", side_effect=answers), mock.patch("builtins.print"):
            cli.setup(self.state, self.cloud)
        self.hub = Hub(self.state, self.cloud)
        self.hub.report()
        self.record = self.state.tvs[0]
        self.id = self.record["id"]

    @property
    def frame(self):
        return self.service.frames[self.id]

    def want(self, **wanted):
        self.frame.update(wanted=wanted, wanted_id=str(uuid.uuid4()))

    def images(self):
        return sorted(self.tv.photos.values())

    def test_setup_registers_the_hub_and_its_tv(self):
        row = self.service.hubs[self.state["hub_id"]]
        self.assertEqual((row["name"], row["mode"]), ("Beach house", "home"))
        self.assertTrue(self.frame["status"]["online"])
        self.assertEqual(self.record["token"], "tok-1")
        self.assertEqual(os.stat(self.state.path).st_mode & 0o777, 0o600)

    def test_pictures_go_on_and_come_off(self):
        first = self.service.send(self.id, b"one" * 100_000)
        self.service.send(self.id, b"two")
        self.hub.follow()
        self.assertEqual(self.images(), sorted([b"already there", b"one" * 100_000, b"two"]))
        self.assertEqual(self.tv.photos[self.tv.shown], b"two")
        self.assertEqual(self.tv.tokens_seen[-1], "tok-1")
        self.assertIsNone(self.frame["problem"])
        self.assertEqual(self.frame["status"]["pictures"], 3)

        del self.service.photos[first]
        self.hub.follow()
        self.assertEqual(self.images(), [b"already there", b"two"])
        self.service.photos.clear()
        self.hub.follow()
        self.assertEqual(self.images(), [b"already there"])

        # Nothing to do: the TV isn't bothered.
        before = len(self.tv.tokens_seen)
        self.hub.follow()
        self.assertEqual(len(self.tv.tokens_seen), before)

    def test_the_list_is_only_read_when_it_changed(self):
        self.service.send(self.id, b"one")
        for _ in range(5):
            self.hub.follow()
        self.assertEqual(self.service.lists_read, 1)
        photo = self.service.send(self.id, b"two")
        for _ in range(5):
            self.hub.follow()
        self.assertEqual(self.service.lists_read, 2)
        self.assertEqual(self.images(), sorted([b"already there", b"one", b"two"]))
        del self.service.photos[photo]
        for _ in range(5):
            self.hub.follow()
        self.assertEqual(self.service.lists_read, 3)
        self.assertEqual(self.images(), [b"already there", b"one"])
        # Now and then it's read anyway.
        later = time.monotonic() + hub_module.RECHECK_EVERY
        with mock.patch.object(hub_module.time, "monotonic", return_value=later):
            self.hub.follow()
        self.assertEqual(self.service.lists_read, 4)

    def test_a_refused_picture_does_not_read_the_list_over_and_over(self):
        self.tv.refuse.add(b"bad")
        self.service.send(self.id, b"bad")
        for _ in range(5):
            self.hub.follow()
        self.assertEqual(self.service.lists_read, 1)

    def test_a_cloud_without_versions_is_always_read(self):
        self.service.has_versions = False
        for number in range(3):
            self.service.send(self.id, b"%d" % number)
            self.hub.follow()
        self.assertEqual(self.service.lists_read, 3)
        self.assertEqual(len(self.images()), 4)

    def test_restart_does_not_send_again(self):
        self.service.send(self.id, b"one")
        self.hub.follow()
        state = State(os.path.dirname(self.state.path))
        self.want(refreshAlbums=True)
        Hub(state, Cloud(state)).follow()
        self.assertEqual(self.images(), [b"already there", b"one"])
        self.assertEqual(self.frame["applied_id"], self.frame["wanted_id"])

    def test_slideshow(self):
        self.want(slideshowEnabled=True, slideshowMinutes=30, slideshowShuffle=True)
        self.hub.follow()
        self.assertEqual(self.tv.slideshow, {"value": "30", "type": "shuffleslideshow"})
        self.assertEqual(self.frame["applied_id"], self.frame["wanted_id"])
        self.assertEqual(self.frame["status"]["slideshowMinutes"], 30)
        self.service.send(self.id, b"one")
        self.hub.follow()
        self.assertIsNone(self.tv.shown)
        self.tv.old_slideshow_api = True
        self.want(slideshowEnabled=False)
        self.hub.follow()
        self.assertEqual(self.tv.slideshow["value"], "off")

    def test_does_not_interrupt_someone_watching_or_the_tvs_own_slideshow(self):
        self.tv.art_mode = False
        self.service.send(self.id, b"one")
        self.hub.follow()
        self.assertIsNone(self.tv.shown)
        self.tv.art_mode, self.tv.slideshow = True, {"value": "15", "type": "slideshow"}
        self.service.send(self.id, b"two")
        self.hub.follow()
        self.assertIsNone(self.tv.shown)

    def test_a_save_the_tv_never_confirmed_is_not_sent_twice(self):
        self.tv.save_silently = True
        self.service.send(self.id, b"one")
        self.hub.follow()
        self.assertEqual(self.images(), [b"already there", b"one"])
        self.assertEqual(self.tv.names().count("send_image"), 1)

    def test_reconnects_when_the_tv_drops_the_connection(self):
        self.tv.drop_before_upload = True
        self.service.send(self.id, b"one")
        self.hub.follow()
        self.assertEqual(self.images(), [b"already there", b"one"])

    def test_a_refused_picture_does_not_hold_up_the_rest(self):
        self.tv.refuse.add(b"bad")
        self.service.send(self.id, b"bad", "Bad one")
        self.service.send(self.id, b"good")
        self.hub.follow()
        self.assertEqual(self.images(), [b"already there", b"good"])
        self.assertIn("Bad one", self.frame["problem"])
        # Not tried again straight away.
        sent = self.tv.names().count("send_image")
        self.hub.follow()
        self.assertEqual(self.tv.names().count("send_image"), sent)

    def test_sleeping_tv_catches_up(self):
        self.tv.stop()
        self.service.send(self.id, b"one")
        self.want(slideshowEnabled=True)
        self.hub.report()
        self.hub.follow()
        self.assertFalse(self.frame["status"]["online"])
        self.assertIn("isn't answering", self.frame["problem"])
        self.assertNotEqual(self.frame["applied_id"], self.frame["wanted_id"])
        self.tv = FakeTV(self.pem, secured=self.secured)
        self.hub.report()
        self.hub.follow()
        self.assertEqual(self.images(), [b"already there", b"one"])
        self.assertIsNone(self.frame["problem"])
        self.assertEqual(self.frame["applied_id"], self.frame["wanted_id"])

    def test_follows_the_tv_to_a_new_address(self):
        self.tv.stop()
        self.tv = FakeTV(self.pem, host="127.0.0.2", secured=self.secured)
        self.service.send(self.id, b"one")
        self.hub.follow()
        self.assertEqual(self.record["host"], "127.0.0.2")
        self.assertIn(b"one", self.images())

    def test_another_tv_at_the_old_address_is_left_alone(self):
        self.tv.device_id, self.tv.mac = "uuid:someone-elses", "aa:bb:cc:dd:ee:99"
        self.service.send(self.id, b"one")
        self.hub.follow()
        self.assertEqual(self.images(), [b"already there"])

    def test_an_odd_cloud_answer_takes_nothing_off(self):
        self.service.send(self.id, b"one")
        self.hub.follow()
        self.service.fail_rows = True
        with self.assertRaises(CloudError):
            self.hub.follow()
        self.assertIn(b"one", self.images())
        self.assertTrue(self.hub.is_on)

    def test_removed_from_the_account(self):
        self.service.send(self.id, b"one")
        self.hub.follow()
        for table in (self.service.hubs, self.service.frames, self.service.photos):
            table.clear()
        self.hub.follow()
        self.assertFalse(self.hub.is_on)
        self.assertIn(b"one", self.images())

    def test_guest_mode_is_declined(self):
        row = self.service.hubs[self.state["hub_id"]]
        row.update(wanted={"mode": "guest"}, wanted_id="w1")
        self.hub.follow()
        self.assertEqual((row["applied_id"], row["mode"], row["problem"]), ("w1", "home", HOME_ONLY))
        row.update(wanted={"mode": "home"}, wanted_id="w2")
        self.hub.follow()
        self.assertIsNone(row["problem"])

    def test_sign_in_renews_and_is_saved(self):
        self.service.access = "expired"
        self.hub.report()
        self.assertEqual(State(os.path.dirname(self.state.path))["refresh_token"], self.service.refresh)
        self.service.access, self.service.refresh = "expired", "revoked"
        with self.assertRaises(SignedOut):
            self.hub.report()
        self.assertTrue(self.hub.is_on)

    def test_refused_by_the_tv(self):
        self.tv.allow = False
        with self.assertRaises(NeedsApproval):
            ArtClient("127.0.0.1").connect()
        self.service.send(self.id, b"one")
        self.hub.follow()
        self.assertIn("Allow", self.frame["problem"])

    def test_both_loops_together(self):
        self.service.send(self.id, b"one")
        real_wait = self.hub.stopped.wait
        with mock.patch.object(self.hub.stopped, "wait", side_effect=lambda _: real_wait(0.01)):
            thread = threading.Thread(target=self.hub.run, daemon=True)
            thread.start()
            end = time.monotonic() + 10
            while b"one" not in self.images() and time.monotonic() < end:
                time.sleep(0.05)
            self.hub.stopped.set()
            thread.join(10)
        self.assertFalse(thread.is_alive())
        self.assertEqual(self.images(), [b"already there", b"one"])


class SecuredUploadTest(HubTest):
    """The same, on firmware that wants uploads over TLS."""

    secured = True


class SweepTest(unittest.TestCase):
    def test_finds_a_tv(self):
        with tempfile.TemporaryDirectory() as folder:
            tv = FakeTV(certificate(folder), host="127.0.0.2")
            self.addCleanup(tv.stop)
        # Only this computer's own loopback addresses.
        with mock.patch.object(lan, "networks", return_value=[ipaddress.ip_interface("127.0.0.1/29")]), \
                mock.patch.object(lan, "_announced", return_value=set()):
            self.assertEqual([i["name"] for i in lan.find_frames()], ['Living Room (55")'])
            self.assertEqual(len(lan.find_frames({"mac": "AABBCCDDEE01"}, "127.0.0.5")), 1)

    def test_covers_mesh_networks_nearest_first(self):
        hosts = lan._sweep_addresses([ipaddress.ip_interface("192.168.5.20/16")], "192.168.9.9")
        self.assertEqual(hosts[:2], ["192.168.9.9", "192.168.5.1"])
        self.assertIn("192.168.7.254", hosts)
        self.assertNotIn("192.168.5.20", hosts)
        self.assertEqual(len(hosts), 1022)


if __name__ == "__main__":
    unittest.main()
