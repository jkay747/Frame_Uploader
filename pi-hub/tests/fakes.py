"""A stand-in Frame TV and PixtureFrame cloud, spoken to over real sockets."""

import http.server
import gzip
import json
import os
import re
import socket
import ssl
import struct
import subprocess
import threading
import urllib.parse
import uuid

from websockets.sync.server import serve


def certificate(folder):
    path = os.path.join(folder, "tv.pem")
    # 1024 bits, like the weak certificates on some TVs.
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:1024", "-nodes", "-keyout", path, "-out", path + ".crt",
                    "-days", "2", "-subj", "/CN=SmartViewSDK"], check=True, capture_output=True)
    with open(path, "a") as file, open(path + ".crt") as crt:
        file.write(crt.read())
    return path


class FakeTV:
    def __init__(self, pem, host="127.0.0.1", secured=False):
        self.host, self.secured = host, secured
        self.device_id, self.mac = "uuid:frame-1", "aa:bb:cc:dd:ee:01"
        self.photos = {"MY_F0001": b"already there"}
        self.next = 2
        self.token = "tok-1"
        self.allow = True
        self.art_mode = True
        self.slideshow = {"value": "off", "type": "slideshow"}
        self.shown = None
        self.requests, self.tokens_seen = [], []
        # Things that go wrong, once each.
        self.save_silently = self.drop_before_upload = self.old_slideshow_api = False
        self.refuse = set()

        self.context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        self.context.set_ciphers("DEFAULT:@SECLEVEL=0")
        self.context.load_cert_chain(pem)
        tv = self

        class Info(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                body = json.dumps({"device": {"id": tv.device_id, "wifiMac": tv.mac, "FrameTVSupport": "true",
                                              "name": "Living Room (55&quot;)"}}).encode()
                self.send_response(200)
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *_):
                pass

        self.http = http.server.ThreadingHTTPServer((host, 8001), Info)
        self.ws = serve(self._session, host, 8002, ssl=self.context, max_size=None)
        for server in (self.http, self.ws):
            threading.Thread(target=server.serve_forever, args=(0.02,) if server is self.http else (), daemon=True).start()

    def stop(self):
        self.http.shutdown()
        self.http.server_close()
        self.ws.shutdown()

    def names(self):
        return [name for name, _ in self.requests]

    def _session(self, ws):
        query = urllib.parse.parse_qs(urllib.parse.urlparse(ws.request.path).query)
        self.tokens_seen.append(query.get("token", [None])[0])
        if not self.allow:
            ws.send(json.dumps({"event": "ms.channel.unauthorized"}))
            return
        ws.send(json.dumps({"event": "ms.channel.connect", "data": {"token": self.token}}))
        ws.send(json.dumps({"event": "ms.channel.ready"}))
        for raw in ws:
            request = json.loads(json.loads(raw)["params"]["data"])
            self.requests.append((request["request"], request))
            if self._answer(ws, request) is False:
                return

    def _answer(self, ws, request):
        def reply(**values):
            # Real TVs send the inner message as text, and some add binary after the object.
            ws.send(json.dumps({"event": "d2d_service_message",
                                "data": json.dumps({"request_id": request["id"], **values})}).encode() + b"\x00\xff")

        name = request["request"]
        if self.old_slideshow_api and "slideshow_status" in name:
            reply(event="error", error_code=-1)
        elif name == "get_content_list":
            rows = [{"content_id": c, "category_id": "MY-C0002"} for c in self.photos]
            reply(event=name, content_list=json.dumps(rows + [{"content_id": "SAM-1", "category_id": "MY-C0004"}]))
        elif name == "send_image":
            if self.drop_before_upload:
                self.drop_before_upload = False
                return False
            self._receive(ws, request, reply)
        elif name == "delete_image_list":
            for item in request["content_id_list"]:
                self.photos.pop(item["content_id"], None)
            reply(event=name)
        elif name in ("set_slideshow_status", "set_auto_rotation_status"):
            self.slideshow = {"value": request["value"], "type": request["type"]}
            reply(event=name)
        elif name in ("get_slideshow_status", "get_auto_rotation_status"):
            reply(event=name, **self.slideshow)
        elif name == "get_artmode_status":
            reply(event=name, value="on" if self.art_mode else "off")
        elif name == "select_image":
            self.shown = request["content_id"]
            reply(event=name)
        return None

    def _receive(self, ws, request, reply):
        listener = socket.create_server((self.host, 0))
        reply(event="ready_to_use", conn_info=json.dumps({
            "ip": self.host, "port": str(listener.getsockname()[1]), "key": "secret", "secured": self.secured}))
        sock, _ = listener.accept()
        listener.close()
        if self.secured:
            sock = self.context.wrap_socket(sock, server_side=True)
        with sock, sock.makefile("rb") as stream:
            header = json.loads(stream.read(struct.unpack(">I", stream.read(4))[0]))
            image = stream.read(header["fileLength"])
        assert header["secKey"] == "secret" and len(image) == request["file_size"]
        if image in self.refuse:
            reply(event="error", error_code=-7)
            return
        content = f"MY_F{self.next:04}"
        self.next += 1
        self.photos[content] = image
        if self.save_silently:
            self.save_silently = False
            ws.close()
            return
        ws.send(json.dumps({"event": "d2d_service_message",
                            "data": json.dumps({"event": "image_added", "content_id": content})}))


class FakeCloud:
    USER = "11111111-1111-1111-1111-111111111111"

    def __init__(self):
        self.hubs, self.frames, self.photos, self.files = {}, {}, {}, {}
        self.refresh, self.access, self.renewals = "refresh-0", None, 0
        self.fail_rows = False
        self.has_versions = True
        self.lists_read = 0
        cloud = self

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def handle_any(self):
                body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
                status, reply = cloud.answer(self.command, self.path, self.headers, body)
                reply = reply if isinstance(reply, bytes) else json.dumps(reply).encode()
                self.send_response(status)
                if "gzip" in (self.headers.get("Accept-Encoding") or ""):
                    reply = gzip.compress(reply)
                    self.send_header("Content-Encoding", "gzip")
                self.send_header("Content-Length", str(len(reply)))
                self.end_headers()
                self.wfile.write(reply)

            do_GET = do_POST = do_PATCH = do_DELETE = handle_any

            def log_message(self, *_):
                pass

        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.server.server_address[1]}"
        threading.Thread(target=self.server.serve_forever, args=(0.02,), daemon=True).start()

    def stop(self):
        self.server.shutdown()
        self.server.server_close()

    def session(self):
        self.renewals += 1
        self.refresh, self.access = f"refresh-{self.renewals}", f"access-{self.renewals}"
        return {"access_token": self.access, "refresh_token": self.refresh, "expires_in": 3600,
                "user": {"id": self.USER, "email": "owner@example.com"}}

    def send(self, frame_id, image, name="Beach"):
        """What the Mac app does to send a picture."""
        frame = self.frames[frame_id]
        photo = str(uuid.uuid4())
        path = f"{self.USER}/{frame['hub_id']}/{frame_id}/{photo}.jpg"
        self.files[path] = image
        self.photos[photo] = {"id": photo, "hub_id": frame["hub_id"], "frame_id": frame_id, "name": name,
                              "storage_path": path, "thumb_path": path + "-small", "created_at": str(len(self.photos))}
        return photo

    def answer(self, method, path, headers, body):
        url = urllib.parse.urlparse(path)
        query = dict(urllib.parse.parse_qsl(url.query))
        if url.path == "/auth/v1/otp":
            return 200, {}
        if url.path == "/auth/v1/verify":
            return (200, self.session()) if json.loads(body)["token"] == "123456" else (403, {"msg": "Token has expired or is invalid"})
        if url.path == "/auth/v1/token":
            if json.loads(body)["refresh_token"] != self.refresh:
                return 400, {"error_description": "Invalid Refresh Token"}
            return 200, self.session()
        if headers.get("Authorization") != f"Bearer {self.access}":
            return 401, {"message": "JWT expired"}
        if url.path.startswith("/storage/"):
            if method == "GET":
                file = self.files.get(url.path.split("/hub-photos/")[1])
                return (200, file) if file else (400, {"message": "Object not found"})
            return 200, []
        if self.fail_rows:
            return 200, {"odd": "answer"}
        table = getattr(self, {"hubs": "hubs", "hub_frames": "frames", "hub_photos": "photos"}[url.path.rsplit("/", 1)[1]])
        if method == "POST":
            values = json.loads(body)
            row = table.setdefault(values["id"], {"wanted": {}, "wanted_id": None, "applied_id": None, "problem": None})
            row.update(values)
            return 201, b""
        rows = [row for row in table.values()
                if all(row.get(k) == v[3:] for k, v in query.items() if re.match(r"eq\.", v))]
        if method == "PATCH":
            for row in rows:
                row.update(json.loads(body))
        if method == "DELETE":
            for row in rows:
                del table[row["id"]]
        rows.sort(key=lambda row: row.get("created_at", ""))
        if table is self.photos and method == "GET":
            self.lists_read += 1
        if table is self.frames and method == "GET" and self.has_versions:
            # As the database does: new whenever a frame's pictures change.
            rows = [{**row, "photos_version": "-".join(sorted(p for p in self.photos
                                                              if self.photos[p]["frame_id"] == row["id"])) or "none"}
                    for row in rows]
        start = int(query.get("offset", 0))
        return 200, rows[start:start + int(query.get("limit", 1000))]
