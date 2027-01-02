"""The PixtureFrame account and the hub tables (see supabase/migrations/20261223000000_hub_mode.sql).

The Pi does what a Mac in hub mode does (PixtureFrame/Hub/HubCloud.swift), so the Mac app shows and
controls it without changes.
"""

import gzip
import http.client
import json
import os
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import zlib

# Public by design: row level security decides what each signed-in account can do.
URL = os.environ.get("PIXTUREHUB_CLOUD_URL", "https://pqhivowrzdzwxxfhclqn.supabase.co")
KEY = "sb_publishable_sVLNlqabNpEMcMf5nwXYoA_2RaUDLoU"
SIGN_IN_PAGE = "https://pixtureframe.com/signin/"
BUCKET = "hub-photos"


class CloudError(Exception):
    def __init__(self, message, status=None):
        super().__init__(message)
        self.status = status


class SignedOut(CloudError):
    pass


def _http(method, path, body=None, headers=None, timeout=60):
    headers = {"apikey": KEY, "Accept-Encoding": "gzip", **(headers or {})}
    request = urllib.request.Request(URL + path, data=body, method=method, headers=headers)
    try:
        with urllib.request.urlopen(request, timeout=timeout) as reply:
            data = reply.read()
            return gzip.decompress(data) if reply.headers.get("Content-Encoding") == "gzip" else data
    except urllib.error.HTTPError as error:
        try:
            data = error.read()
            info = json.loads(gzip.decompress(data) if error.headers.get("Content-Encoding") == "gzip" else data)
        except (ValueError, OSError, EOFError, zlib.error):
            info = {}
        info = info if isinstance(info, dict) else {}
        message = next((info[k] for k in ("msg", "message", "error_description", "error") if isinstance(info.get(k), str)), None)
        raise CloudError(message or f"The PixtureFrame cloud answered with error {error.code}.", error.code) from error
    except (OSError, EOFError, zlib.error, http.client.HTTPException) as error:
        reason = getattr(error, "reason", error)
        raise CloudError(f"Couldn't reach the PixtureFrame cloud ({reason}).") from error


class Cloud:
    def __init__(self, state):
        self.state = state
        self._lock = threading.Lock()
        self._access = None
        # Monotonic, because a Pi has no clock of its own and jumps to the right time after starting.
        self._expires = 0.0

    # Signing in

    def send_code(self, email):
        redirect = urllib.parse.quote(SIGN_IN_PAGE, safe="")
        # Never creates an account: a typo here should be an error.
        self._auth("/auth/v1/otp?redirect_to=" + redirect, {"email": email, "create_user": False})

    def verify(self, email, code):
        with self._lock:
            self._take(self._auth("/auth/v1/verify", {"type": "email", "email": email, "token": code}))

    def _auth(self, path, body):
        reply = _http("POST", path, json.dumps(body).encode(), {"Content-Type": "application/json"})
        return json.loads(reply) if reply else {}

    def _take(self, reply):
        try:
            access, refresh = reply["access_token"], reply["refresh_token"]
            values = {"refresh_token": refresh}
            if reply.get("user"):
                values.update(user_id=reply["user"]["id"], email=reply["user"].get("email"))
        except (KeyError, TypeError) as error:
            raise CloudError("The sign-in answer couldn't be read.") from error
        # Saved first: a refresh token works once, so losing the new one would sign the hub out.
        self.state.update(**values)
        self._access = access
        self._expires = time.monotonic() + float(reply.get("expires_in") or 3600) - 60

    def _token(self, rejected=None):
        """A valid access token. `rejected` is one the service just refused."""
        with self._lock:
            if self._access and self._access != rejected and time.monotonic() < self._expires:
                return self._access
            refresh = self.state["refresh_token"]
            if not refresh:
                raise SignedOut("This hub isn't signed in. Run: pixturehub setup")
            try:
                self._take(self._auth("/auth/v1/token?grant_type=refresh_token", {"refresh_token": refresh}))
            except CloudError as error:
                if error.status in (400, 401, 403):
                    raise SignedOut("This hub's sign-in has ended. Run: pixturehub setup", error.status) from error
                raise
            return self._access

    # Requests

    def _call(self, method, path, body=None, headers=None, timeout=60):
        token = self._token()
        for attempt in range(2):
            try:
                return _http(method, path, body, {**(headers or {}), "Authorization": "Bearer " + token}, timeout)
            except CloudError as error:
                if error.status != 401 or attempt:
                    raise
                token = self._token(rejected=token)

    def _json(self, method, path, body=None, prefer=None):
        headers = {"Content-Type": "application/json"}
        if prefer:
            headers["Prefer"] = prefer
        reply = self._call(method, path, None if body is None else json.dumps(body).encode(), headers)
        try:
            return json.loads(reply) if reply else None
        except ValueError as error:
            raise CloudError("The PixtureFrame cloud's answer couldn't be read.") from error

    def _rows(self, method, path, body=None, prefer=None):
        rows = self._json(method, path, body, prefer)
        # Never "no rows" for an answer that isn't a list: the hub acts on what's missing.
        if not isinstance(rows, list):
            raise CloudError("The PixtureFrame cloud's answer couldn't be read.")
        return rows

    # Rows

    def hub(self, hub_id):
        rows = self._rows("GET", f"/rest/v1/hubs?select=*&id=eq.{hub_id}")
        return rows[0] if rows else None

    def frames(self, hub_id):
        return self._rows("GET", f"/rest/v1/hub_frames?select=*&hub_id=eq.{hub_id}")

    def photos(self, hub_id, frame_id):
        """Every picture sent to a frame. In pages, because a short list would take the rest off the TV."""
        page, rows = 500, []
        while True:
            batch = self._rows("GET", f"/rest/v1/hub_photos?select=id,name,storage_path,thumb_path&hub_id=eq.{hub_id}&frame_id=eq.{frame_id}"
                                      f"&order=created_at,id&limit={page}&offset={len(rows)}")
            rows += batch
            if len(batch) < page:
                return rows

    def save_hub(self, values):
        self._json("POST", "/rest/v1/hubs?on_conflict=id", values, "resolution=merge-duplicates")

    def save_frame(self, values):
        self._json("POST", "/rest/v1/hub_frames?on_conflict=hub_id,id", values, "resolution=merge-duplicates")

    def update_hub(self, hub_id, values):
        """False if the hub is no longer on the account."""
        return bool(self._rows("PATCH", f"/rest/v1/hubs?id=eq.{hub_id}&select=id", values, "return=representation"))

    def update_frame(self, hub_id, frame_id, values):
        self._rows("PATCH", f"/rest/v1/hub_frames?hub_id=eq.{hub_id}&id=eq.{frame_id}&select=id", values, "return=representation")

    def remove_frame(self, hub_id, frame_id):
        paths = [p for photo in self.photos(hub_id, frame_id) for p in (photo["storage_path"], photo["thumb_path"])]
        self._json("DELETE", f"/rest/v1/hub_frames?hub_id=eq.{hub_id}&id=eq.{frame_id}")
        for start in range(0, len(paths), 200):
            self._json("DELETE", f"/storage/v1/object/{BUCKET}", {"prefixes": paths[start:start + 200]})

    def download(self, path):
        data = self._call("GET", f"/storage/v1/object/authenticated/{BUCKET}/{urllib.parse.quote(path)}", timeout=120)
        if not data:
            raise CloudError("A picture didn't download from the PixtureFrame cloud.")
        return data


def now():
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
