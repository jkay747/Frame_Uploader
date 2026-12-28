"""The owner's Kay2-Do account, a separate one from PixtureFrame's. Only ever reads tasks.

Follows PixtureFrame/Morning/Kay2DoAccount.swift and MorningModels.swift.
"""

import datetime as dt
import re
import urllib.parse

from .cloud import Account

# Public by design: row level security decides which tasks each account can see.
URL = "https://qgeyztbxylsuihpzpnlb.supabase.co"
KEY = "sb_publishable_vEhP3QStrD7gKUtI3uBMXw_wFZbh1M2"
COLUMNS = "id,title,priority,due,owner,shared,created_by,created_at,snoozed_until,scheduled_start"


class Kay2Do(Account):
    service, key, again = "Kay2-Do", KEY, "pixturehub morning"

    @property
    def url(self):
        return URL

    @property
    def _saved(self):
        return self.state["kay2do"] or {}

    @property
    def refresh_token(self):
        return self._saved.get("refresh_token")

    @property
    def email(self):
        return self._saved.get("email") if self.refresh_token else None

    def keep(self, values):
        self.state.update(kay2do={**self._saved, **values})

    def tasks(self, scope, now):
        """The open tasks for the morning screen."""
        page, rows = 1000, []
        while True:
            batch = self._rows("GET", f"/rest/v1/tasks?done=eq.false&select={COLUMNS}&order=id&limit={page}&offset={len(rows)}")
            rows += batch
            if len(batch) < page:
                return for_morning(rows, scope, self._saved.get("user_id"), now)


def proof(pasted, email):
    """What `verify` wants, from the code or the whole link in the sign-in email. None if it's neither."""
    pasted = pasted.strip().strip("<>")
    if "://" in pasted:
        query = urllib.parse.parse_qs(urllib.parse.urlparse(pasted).query)
        token = (query.get("token_hash") or query.get("token") or [None])[0]
        return token and {"type": query.get("type", ["magiclink"])[0], "token_hash": token}
    digits = re.sub(r"[\s-]", "", pasted)
    return {"type": "email", "email": email, "token": digits} if re.fullmatch(r"[0-9]{6,10}", digits) else None


def _time(text):
    try:
        return dt.datetime.fromisoformat(text) if text else None
    except ValueError:
        return None


def for_morning(tasks, scope, user_id, now):
    """The signed-in person's open tasks, in Kay2-Do's own order: starred, then soonest due, then oldest.
    With scope "today", only ones that are starred, due, late or booked for today."""
    today = now.date().isoformat()

    def is_mine(task):
        shared = task.get("shared")
        people = [p for p in [task.get("owner"), *(shared if isinstance(shared, list) else [])] if isinstance(p, dict)]
        return any(p.get("id") == user_id for p in people) if people else task.get("created_by") == user_id

    def is_wanted(task):
        snoozed, booked = _time(task.get("snoozed_until")), _time(task.get("scheduled_start"))
        if (snoozed and snoozed > now) or not is_mine(task):
            return False
        return bool(scope == "all" or task.get("priority") or (task.get("due") and task["due"][:10] <= today)
                    or (booked and booked.astimezone(now.tzinfo).date() == now.date()))

    return sorted(filter(is_wanted, tasks), key=lambda task: (
        not task.get("priority"), task.get("due") or "9999", task.get("created_at") or ""))
