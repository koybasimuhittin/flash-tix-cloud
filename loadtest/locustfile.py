"""FlashTix load test: three user types against one target event.

Environment:
  FLASHTIX_EVENT_ID   target event (run_experiment.sh creates a fresh one per run)
  FLASHTIX_SHAPE      ramp | steady | flash (see shapes.py); unset = plain -u/-r
  FLASHTIX_USER_COUNT how many pre-created buyer accounts exist (seed_users.py)
  LOADTEST_PASSWORD   their shared password

End-to-end ticket latency (purchase response → PDF downloadable, i.e. Pub/Sub → function →
GCS → booking) goes to out/e2e_<pid>.csv, one line per purchase, and not into Locust's own
stats: there it would distort the aggregated HTTP percentiles.
"""

import os
import random
import time
from pathlib import Path

import shapes
from locust import FastHttpUser, between, events, task
from seed_users import account

EVENT_ID = int(os.environ.get("FLASHTIX_EVENT_ID", "0"))
USER_COUNT = int(os.environ.get("FLASHTIX_USER_COUNT", "2000"))
PASSWORD = os.environ.get("LOADTEST_PASSWORD", "loadtest-password")
TICKET_TIMEOUT_S = 60
HOLD_RETRIES = 3


def record_e2e(seconds: float, ok: bool) -> None:
    # pid read per call: --processes forks the workers after this module is imported.
    with (Path("out") / f"e2e_{os.getpid()}.csv").open("a") as fh:
        fh.write(f"{time.time():.3f},{seconds * 1000:.0f},{int(ok)}\n")


# Locust uses the single LoadTestShape subclass it finds in this module.
if os.environ.get("FLASHTIX_SHAPE"):
    Shape = shapes.SHAPES[os.environ["FLASHTIX_SHAPE"]]


@events.test_start.add_listener
def _check(environment, **_):
    if not EVENT_ID:
        raise SystemExit("set FLASHTIX_EVENT_ID (run_experiment.sh does)")


class Seats:
    """The event's seat map, fetched once per user (seat ids look like B-3-12)."""

    def __init__(self, event: dict):
        self.ids = [
            f"{s['code']}-{row}-{seat}"
            for s in event["sections"]
            for row in range(1, s["rows"] + 1)
            for seat in range(1, s["seats_per_row"] + 1)
        ]

    def pick(self, taken: set[str], n: int) -> list[str]:
        """n adjacent free seats in one row, like a real buyer; [] if none are left."""
        for _ in range(20):
            start = random.randrange(len(self.ids))
            block = self.ids[start : start + n]
            same_row = len(block) == n and len({s.rsplit("-", 1)[0] for s in block}) == 1
            if same_row and not taken.intersection(block):
                return block
        free = [s for s in self.ids if s not in taken]
        return random.sample(free, min(n, len(free)))


class BrowserUser(FastHttpUser):
    """70 %: browses the catalog and watches the seat map. Read path: gateway → catalog
    (Redis cache) and booking availability (Redis + Postgres)."""

    weight = 70
    wait_time = between(1, 4)

    @task(3)
    def list_events(self):
        city = random.choice([None, None, "İstanbul", "Ankara", "İzmir"])
        self.client.get("/api/events" + (f"?city={city}" if city else ""), name="/api/events?city")

    @task(2)
    def event_detail(self):
        self.client.get(f"/api/events/{EVENT_ID}", name="/api/events/{id}")

    @task(5)
    def availability(self):
        self.client.get(
            f"/api/booking/events/{EVENT_ID}/availability",
            name="/api/booking/events/{id}/availability",
        )


class BuyerUser(FastHttpUser):
    """25 %: logs in once, then holds 1-4 seats, buys them and waits for the PDF ticket.
    Write path: Redis Lua holds, Postgres UNIQUE(event, seat), Pub/Sub, Cloud Function."""

    weight = 25
    wait_time = between(2, 5)

    def on_start(self):
        email = account(random.randrange(USER_COUNT))
        with self.client.post(
            "/api/auth/login",
            json={"email": email, "password": PASSWORD},
            name="/api/auth/login",
            catch_response=True,
        ) as r:
            if r.status_code != 200:
                r.failure(f"login {r.status_code}")
                self.auth = None
                return
            self.auth = {"Authorization": f"Bearer {r.json()['access_token']}"}
        r = self.client.get(f"/api/events/{EVENT_ID}", name="/api/events/{id}")
        self.seats = Seats(r.json())
        self.sold_out = False

    @task
    def buy(self):
        if not self.auth or self.sold_out:
            return
        seats = self._hold()
        if not seats:
            return
        with self.client.post(
            "/api/booking/purchase",
            json={"event_id": EVENT_ID, "seats": seats, "payment": {"method": "mock"}},
            headers=self.auth,
            name="/api/booking/purchase",
            catch_response=True,
        ) as r:
            if r.status_code != 201:
                r.failure(f"purchase {r.status_code}")
                return
            booking_id = r.json()["id"]
        self._wait_for_ticket(booking_id)

    def _hold(self) -> list[str]:
        for _ in range(HOLD_RETRIES):
            r = self.client.get(
                f"/api/booking/events/{EVENT_ID}/availability",
                name="/api/booking/events/{id}/availability",
            )
            if r.status_code != 200:
                return []
            body = r.json()
            seats = self.seats.pick(set(body["sold"]) | set(body["held"]), random.randint(1, 4))
            if not seats:
                self.sold_out = True
                return []
            with self.client.post(
                "/api/booking/holds",
                json={"event_id": EVENT_ID, "seats": seats},
                headers=self.auth,
                name="/api/booking/holds",
                catch_response=True,
            ) as r:
                if r.status_code == 200:
                    return seats
                if r.status_code == 409:
                    r.success()  # someone was faster: expected contention, try other seats
                    continue
                if r.status_code == 403:
                    r.success()  # SALES_NOT_OPEN before T0 (flash sale): expected
                    return []
                if r.status_code == 429:
                    r.success()  # per-user rate limit: back off
                    time.sleep(1)
                    return []
                r.failure(f"hold {r.status_code}")
                return []
        return []

    def _wait_for_ticket(self, booking_id: str):
        start = time.monotonic()
        while time.monotonic() - start < TICKET_TIMEOUT_S:
            r = self.client.get(
                f"/api/booking/{booking_id}/ticket",
                headers=self.auth,
                name="/api/booking/{id}/ticket",
                catch_response=True,
            )
            with r:
                if r.status_code == 200:
                    record_e2e(time.monotonic() - start, ok=True)
                    return
                r.success()  # 202 "pending" until the function has written the PDF
            time.sleep(1)
        record_e2e(TICKET_TIMEOUT_S, ok=False)


class RegistrantUser(FastHttpUser):
    """5 %: signs up and logs in. bcrypt makes this the CPU-heavy path (auth-service)."""

    weight = 5
    wait_time = between(5, 10)

    @task
    def register_and_login(self):
        email = f"reg-{random.getrandbits(64):016x}@example.com"
        body = {"email": email, "password": PASSWORD, "name": "Load Test"}
        r = self.client.post("/api/auth/register", json=body, name="/api/auth/register")
        if r.status_code == 201:
            self.client.post(
                "/api/auth/login",
                json={"email": email, "password": PASSWORD},
                name="/api/auth/login",
            )
