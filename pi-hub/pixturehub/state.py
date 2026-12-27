"""What the hub remembers between restarts: the account, its TVs and which pictures it put on them."""

import json
import os
import threading


class State:
    """One JSON file, readable only by the hub's own user because it holds the sign-in and TV tokens."""

    def __init__(self, folder):
        self.path = os.path.join(folder, "state.json")
        self.lock = threading.RLock()
        self.data = {}
        try:
            with open(self.path, encoding="utf-8") as file:
                self.data = json.load(file)
        except FileNotFoundError:
            pass
        # Anything else (a damaged file, say) stops the hub: starting from nothing would become a second hub.
        self.data.setdefault("tvs", [])

    def __getitem__(self, key):
        return self.data.get(key)

    def update(self, **values):
        with self.lock:
            self.data.update(values)
            self.save()

    def update_tv(self, tv, **values):
        """Changes go through here, so one loop never saves while the other is halfway through a change."""
        with self.lock:
            tv.update(values)
            self.save()

    @property
    def tvs(self):
        return self.data["tvs"]

    def save(self):
        """Replaces the file in one step, so pulling the plug can't leave half of it."""
        with self.lock:
            temporary = self.path + ".new"
            descriptor = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(descriptor, "w", encoding="utf-8") as file:
                json.dump(self.data, file, indent=1)
                file.flush()
                os.fsync(file.fileno())
            os.replace(temporary, self.path)
            folder = os.open(os.path.dirname(self.path) or ".", os.O_RDONLY)
            try:
                os.fsync(folder)
            finally:
                os.close(folder)
