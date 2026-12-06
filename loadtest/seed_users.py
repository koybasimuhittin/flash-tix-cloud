"""Pre-create the buyer accounts Locust logs in with, so a buying test does not turn into a
registration (bcrypt) storm. Idempotent: existing accounts (409) count as done.

    FLASHTIX_URL=http://<lb-ip> python3 seed_users.py [count]

Stdlib only: runs on the Locust VM without extra packages.
"""

import json
import os
import sys
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor


def account(i: int) -> str:
    return f"lt-{i:05d}@example.com"


def register(i: int) -> int:
    url = os.environ.get("FLASHTIX_URL", "http://localhost:8080").rstrip("/")
    body = {
        "email": account(i),
        "password": os.environ.get("LOADTEST_PASSWORD", "loadtest-password"),
        "name": f"Load test {i}",
    }
    request = urllib.request.Request(
        url + "/api/auth/register",
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    for _ in range(5):
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                return response.status
        except urllib.error.HTTPError as error:
            if error.code in (201, 409):
                return error.code
        except OSError:
            pass
    return 0


def already_seeded(count: int) -> bool:
    """The last account can log in → an earlier run created them all (saves ~2000 bcrypts)."""
    url = os.environ.get("FLASHTIX_URL", "http://localhost:8080").rstrip("/")
    body = {
        "email": account(count - 1),
        "password": os.environ.get("LOADTEST_PASSWORD", "loadtest-password"),
    }
    request = urllib.request.Request(
        url + "/api/auth/login",
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            return response.status == 200
    except OSError:
        return False


def main() -> None:
    count = int(sys.argv[1]) if len(sys.argv) > 1 else 2000
    if already_seeded(count):
        print(f"{count} load-test accounts already exist")
        return
    with ThreadPoolExecutor(max_workers=16) as pool:
        statuses = list(pool.map(register, range(count)))
    failed = sum(1 for s in statuses if s not in (201, 409))
    print(f"{count - failed}/{count} load-test accounts ready")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
