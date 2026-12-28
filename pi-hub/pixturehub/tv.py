"""The Art Mode service of a 2022-or-newer Samsung Frame TV.

A port of PixtureFrame/TV/FrameArtClient.swift. Requests go over a websocket; a picture's bytes go over
a separate socket that the TV opens for each upload.
"""

import base64
import json
import random
import socket
import ssl
import time
import urllib.parse
import uuid

import websocket

MY_PHOTOS = "MY-C0002"
CLIENT_NAME = "PixtureFrame Hub"
PORT = 8002


class TVError(Exception):
    """The TV answered with a refusal, or not as expected."""


class TVUnreachable(TVError):
    """The connection didn't open, or dropped."""


class NeedsApproval(TVError):
    """Someone has to choose Allow on the TV."""


class NotConfirmed(TVError):
    """The picture was sent, but the TV never said it had saved it."""


def _tls():
    # The TV's certificate is self-signed, and older ones use keys Debian's defaults turn down.
    # These connections only go to the TV's address on the home network.
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    context.set_ciphers("DEFAULT:@SECLEVEL=1")
    return context


def _parse(value):
    """JSON that may be text, bytes with binary after the object, or already decoded. None if it isn't JSON."""
    if isinstance(value, bytes):
        value = value.decode("utf-8", "replace")
    if not isinstance(value, str):
        return value
    starts = [i for i in (value.find("{"), value.find("[")) if i >= 0]
    if not starts:
        return None
    try:
        return json.JSONDecoder().raw_decode(value, min(starts))[0]
    except ValueError:
        return None


class ArtClient:
    """Use as a context manager: opens the connection, and closes it afterwards."""

    def __init__(self, host, token=None, patience=35):
        self.host = host
        self.token = token
        self.patience = patience
        self._ws = None

    def __enter__(self):
        self.connect()
        return self

    def __exit__(self, *_):
        self.close()

    def close(self):
        if self._ws:
            try:
                self._ws.close(timeout=2)
            except (OSError, websocket.WebSocketException):
                pass
            self._ws = None

    # Connection

    def connect(self):
        """Connects, waiting up to `patience` seconds for Allow. A new pairing token ends up in `token`."""
        query = {"name": base64.b64encode(CLIENT_NAME.encode()).decode()}
        if self.token:
            query["token"] = self.token
        url = f"wss://{self.host}:{PORT}/api/v2/channels/com.samsung.art-app?{urllib.parse.urlencode(query)}"
        started = None
        try:
            self._ws = websocket.create_connection(
                url, timeout=10, sslopt={"context": _tls()}, http_no_proxy=["*"], suppress_origin=True)
            started = time.monotonic()
            message = self._wait(self._connected, self.patience, "waiting for the TV to allow the connection")
        except (OSError, websocket.WebSocketException) as error:
            self.close()
            raise TVUnreachable(f"The TV at {self.host} didn't open a connection ({error}).") from error
        except (TVUnreachable, TimeoutError) as error:
            self.close()
            # A TV waiting for Allow stays silent, then hangs up after about 30 seconds.
            if isinstance(error, TimeoutError) or time.monotonic() - started > 20:
                raise NeedsApproval("The TV is waiting for someone to choose Allow. Press the power button on its remote "
                                    "to leave Art Mode, then try again.") from error
            raise
        except TVError:
            self.close()
            raise
        self.token = (message.get("data") or {}).get("token") or self.token
        # Most firmware follows up with "ready"; tolerate ones that don't.
        try:
            self._wait(lambda m: m.get("event") == "ms.channel.ready", 5, "art channel")
        except TimeoutError:
            pass

    @staticmethod
    def _connected(message):
        event = message.get("event")
        if event == "ms.channel.unauthorized":
            raise NeedsApproval("The TV refused the hub. In the TV's Device Connection Manager, set PixtureFrame Hub to Allow.")
        if event == "ms.channel.timeOut":
            raise NeedsApproval("Nobody chose Allow on the TV in time.")
        if event == "ms.error":
            raise TVUnreachable((message.get("data") or {}).get("message") or "The TV reported an error.")
        return event == "ms.channel.connect"

    def _wait(self, matches, seconds, what):
        """The next message that `matches`. Others are dropped: only one request is ever open."""
        end = time.monotonic() + seconds
        while True:
            left = end - time.monotonic()
            if left <= 0:
                raise TimeoutError(what)
            if not self._ws:
                raise TVUnreachable("Not connected to the TV.")
            try:
                self._ws.settimeout(left)
                raw = self._ws.recv()
            except websocket.WebSocketTimeoutException:
                continue
            except (OSError, websocket.WebSocketException) as error:
                self.close()
                raise TVUnreachable(f"Lost the connection to the TV ({error}).") from error
            message = _parse(raw)
            if isinstance(message, dict) and matches(message):
                return message

    # Requests

    def _request(self, name, params=None, request_id=None, wait_for=None, seconds=20):
        request_id = request_id or str(uuid.uuid4())
        payload = {**(params or {}), "request": name, "id": request_id, "request_id": request_id}
        frame = {"method": "ms.channel.emit",
                 "params": {"event": "art_app_request", "to": "host", "data": json.dumps(payload)}}
        reply = {}

        def answers(message):
            nonlocal reply
            reply = self._art(message)
            if (reply.get("request_id") or reply.get("id")) != request_id:
                return False
            if reply.get("event") == "error":
                raise TVError(f"The TV rejected “{name}” (Samsung error {reply.get('error_code', 'unknown')}).")
            return wait_for is None or reply.get("event") == wait_for

        if not self._ws:
            raise TVUnreachable("Not connected to the TV.")
        try:
            self._ws.settimeout(15)
            self._ws.send(json.dumps(frame))
        except (OSError, websocket.WebSocketException) as error:
            self.close()
            raise TVUnreachable(f"Lost the connection to the TV ({error}).") from error
        try:
            self._wait(answers, seconds, name)
        except TimeoutError as error:
            # A late answer mustn't be taken for the next request's.
            self.close()
            raise TVUnreachable(f"The TV didn't respond in time ({name}).") from error
        return reply

    @staticmethod
    def _art(message):
        """The art app's own message inside a websocket one, or {}."""
        if message.get("event") != "d2d_service_message":
            return {}
        inner = _parse(message.get("data"))
        return inner if isinstance(inner, dict) else {}

    # Art Mode

    def content_ids(self):
        items = _parse(self._request("get_content_list", {"category": MY_PHOTOS}).get("content_list"))
        if not isinstance(items, list):
            raise TVError("Unexpected response from the TV (content list).")
        return {i["content_id"] for i in items
                if isinstance(i, dict) and i.get("content_id") and i.get("category_id", MY_PHOTOS) == MY_PHOTOS}

    def upload(self, jpeg):
        """Puts a JPEG on the TV and returns its content ID."""
        upload_id = str(uuid.uuid4())
        ready = self._request("send_image", {
            "file_type": "jpg",
            "file_size": len(jpeg),
            "image_date": time.strftime("%Y:%m:%d %H:%M:%S"),
            "matte_id": "none",
            "portrait_matte_id": "none",
            "conn_info": {"d2d_mode": "socket", "connection_id": random.randrange(2**32), "id": upload_id},
        }, request_id=upload_id, wait_for="ready_to_use", seconds=30)
        info = _parse(ready.get("conn_info"))
        try:
            address, key = (info["ip"], int(info["port"])), info["key"]
        except (KeyError, TypeError, ValueError) as error:
            raise TVError("Unexpected response from the TV (upload connection).") from error
        header = json.dumps({"num": 0, "total": 1, "fileLength": len(jpeg), "fileName": "image", "fileType": "jpg",
                             "secKey": key, "version": "0.0.1"}).encode()

        try:
            sock = socket.create_connection(address, timeout=15)
        except OSError as error:
            raise TVUnreachable(f"The TV's upload connection didn't open ({error}).") from error
        try:
            try:
                if str(info.get("secured")).lower() == "true":
                    sock = _tls().wrap_socket(sock)
                sock.settimeout(60)
                sock.sendall(len(header).to_bytes(4, "big") + header + jpeg)
                if not isinstance(sock, ssl.SSLSocket):
                    sock.shutdown(socket.SHUT_WR)
            except OSError as error:
                raise TVUnreachable(f"Lost the connection while sending a picture ({error}).") from error

            added = {}

            def saved(message):
                nonlocal added
                added = self._art(message)
                if added.get("event") == "error" and (added.get("request_id") or added.get("id") or upload_id) == upload_id:
                    raise TVError(f"The TV refused a picture (Samsung error {added.get('error_code', 'unknown')}). "
                                  "Its photo storage may be full.")
                return added.get("event") == "image_added"

            # The socket stays open until the TV has saved the picture, so the end of it can't be cut off.
            try:
                self._wait(saved, 120, "saving a picture")
            except (TimeoutError, TVUnreachable) as error:
                raise NotConfirmed("The TV never confirmed it saved a picture.") from error
        finally:
            sock.close()
        if not added.get("content_id"):
            raise TVError("Unexpected response from the TV (no ID for a picture).")
        return added["content_id"]

    def delete(self, content_ids):
        content_ids = list(content_ids)
        for start in range(0, len(content_ids), 25):
            batch = [{"content_id": c} for c in content_ids[start:start + 25]]
            self._request("delete_image_list", {"content_id_list": batch}, seconds=30)

    def _slideshow_request(self, verb, params=None):
        try:
            return self._request(f"{verb}_slideshow_status", params)
        except TVUnreachable:
            raise
        except TVError:
            # Some firmware uses the older name for the same setting.
            return self._request(f"{verb}_auto_rotation_status", params)

    def set_slideshow(self, enabled, minutes, shuffle, category=None):
        self._slideshow_request("set", {
            "value": str(minutes) if enabled else "off",
            "category_id": category or MY_PHOTOS,
            "type": "shuffleslideshow" if shuffle else "slideshow",
        })

    def slideshow(self):
        """The slideshow as `set_slideshow` takes it, or None if the TV doesn't say."""
        try:
            reply = self._slideshow_request("get")
        except TVUnreachable:
            raise
        except TVError:
            return None
        value = reply.get("value")
        if value is None:
            return None
        value = str(value).lower()
        return {"enabled": value not in ("off", "0", ""), "minutes": int(value) if value.isdigit() and int(value) else 15,
                "shuffle": "shuffle" in str(reply.get("type")).lower(), "category": reply.get("category_id")}

    def slideshow_is_on(self):
        """None if the TV doesn't say."""
        slideshow = self.slideshow()
        return slideshow and slideshow["enabled"]

    def current(self):
        """The picture Art Mode is showing, or None if the TV doesn't say."""
        try:
            return self._request("get_current_artwork").get("content_id")
        except TVUnreachable:
            raise
        except TVError:
            return None

    def art_mode_is_on(self):
        return str(self._request("get_artmode_status").get("value")).lower() == "on"

    def show(self, content_id):
        self._request("select_image", {"category_id": None, "content_id": content_id, "show": True})
