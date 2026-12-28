"""Signing in, the PixtureFrame account and the hub tables (see supabase/migrations/20261223000000_hub_mode.sql).

The Pi does what a Mac in hub mode does (PixtureFrame/Hub/HubCloud.swift), so the Mac app shows and
controls it without changes.
"""

import http.client
import json
import os
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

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


def _http(service, method, url, body=None, headers=None, timeout=60):
    request = urllib.request.Request(url, data=body, method=method, headers=headers or {})
    try:
        with urllib.request.urlopen(request, timeout=timeout) as reply:
            return reply.read()
    except urllib.error.HTTPError as error:
        try:
            info = json.loads(error.read())
        except (ValueError, OSError):
            info = {}
        info = info if isinstance(info, dict) else {}
        message = next((info[k] for k in ("msg", "message", "error_description", "error") if isinstance(info.get(k), str)), None)
        raise CloudError(message or f"{service[0].upper()}{service[1:]} answered with error {error.code}.", error.code) from error
    except (OSError, http.client.HTTPException) as error:
        reason = getattr(error, "reason", error)
        raise CloudError(f"Couldn't reach {service} ({reason}).") from error


class Account:
    """A sign-in to a Supabase project, renewed as needed. Subclasses say which one, and where it's kept."""

    service = key = again = ""

    def __init__(self, state):
        self.state = state
        self._lock = threading.Lock()
        self._access = None
        # Monotonic, because a Pi has no clock of its own and jumps to the right time after starting.
        self._expires = 0.0

    @property
    def url(self):
        raise NotImplementedError

    @property
    def refresh_token(self):
        raise NotImplementedError

    def keep(self, values):
        """Saves refresh_token, and user_id and email when they're known."""
        raise NotImplementedError

    # Signing in

    def send_code(self, email, redirect=None):
        query = "?redirect_to=" + urllib.parse.quote(redirect, safe="") if redirect else ""
        # Never creates an account: a typo here should be an error.
        self._auth("/auth/v1/otp" + query, {"email": email, "create_user": False})

    def verify(self, proof):
        """`proof` is what the service's verify call wants: a code with its email, or a link's token."""
        with self._lock:
            self._take(self._auth("/auth/v1/verify", proof))

    def _send(self, method, path, body=None, headers=None, timeout=60):
        return _http(self.service, method, self.url + path, body, {"apikey": self.key, **(headers or {})}, timeout)

    def _auth(self, path, body):
        reply = self._send("POST", path, json.dumps(body).encode(), {"Content-Type": "application/json"})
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
        self.keep(values)
        self._access = access
        self._expires = time.monotonic() + float(reply.get("expires_in") or 3600) - 60

    def _token(self, rejected=None):
        """A valid access token. `rejected` is one the service just refused."""
        with self._lock:
            if self._access and self._access != rejected and time.monotonic() < self._expires:
                return self._access
            refresh = self.refresh_token
            if not refresh:
                raise SignedOut(f"This hub isn't signed in to {self.service}. Run: {self.again}")
            try:
                self._take(self._auth("/auth/v1/token?grant_type=refresh_token", {"refresh_token": refresh}))
            except CloudError as error:
                if error.status in (400, 401, 403):
                    raise SignedOut(f"This hub's sign-in to {self.service} has ended. Run: {self.again}", error.status) from error
                raise
            return self._access

    # Requests

    def _call(self, method, path, body=None, headers=None, timeout=60):
        token = self._token()
        for attempt in range(2):
            try:
                return self._send(method, path, body, {**(headers or {}), "Authorization": "Bearer " + token}, timeout)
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
            raise CloudError(f"An answer from {self.service} couldn't be read.") from error

    def _rows(self, method, path, body=None, prefer=None):
        rows = self._json(method, path, body, prefer)
        # Never "no rows" for an answer that isn't a list: the hub acts on what's missing.
        if not isinstance(rows, list):
            raise CloudError(f"An answer from {self.service} couldn't be read.")
        return rows


class Cloud(Account):
    service, key, again = "the PixtureFrame cloud", KEY, "pixturehub setup"

    @property
    def url(self):
        return URL

    @property
    def refresh_token(self):
        return self.state["refresh_token"]

    def keep(self, values):
        self.state.update(**values)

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
            batch = self._rows("GET", f"/rest/v1/hub_photos?select=*&hub_id=eq.{hub_id}&frame_id=eq.{frame_id}"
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
        return bool(self._rows("PATCH", f"/rest/v1/hubs?id=eq.{hub_id}", values, "return=representation"))

    def update_frame(self, hub_id, frame_id, values):
        self._rows("PATCH", f"/rest/v1/hub_frames?hub_id=eq.{hub_id}&id=eq.{frame_id}", values, "return=representation")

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
