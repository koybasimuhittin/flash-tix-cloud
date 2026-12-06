"""Create a fresh target event for one load-test run and print its id.

    python3 loadtest/prepare_event.py --sections 4 --opens-in 0

A fresh event per run means every run starts with all seats free, and its bookings can be
checked on their own afterwards (make cloud-oversell strict=1). A section is 25 rows x 40
seats = 1000 seats; the flash sale uses 1 section, as in the demo.
"""

import argparse
import sys
from datetime import UTC, datetime, timedelta
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from flashtix_client import api, fail, organizer_token  # noqa: E402


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--sections", type=int, default=4, help="1000 seats each (max 26)")
    parser.add_argument("--opens-in", type=float, default=0, help="seconds until sales open")
    parser.add_argument("--label", default="load test")
    args = parser.parse_args()

    now = datetime.now(UTC)
    sections = [
        {"code": chr(65 + i), "name": f"Block {chr(65 + i)}", "price_cents": 50_000 - 1000 * i}
        | {"rows": 25, "seats_per_row": 40}
        for i in range(args.sections)
    ]
    status, event = api(
        "POST",
        "/api/events",
        {
            "title": f"[{args.label}] {now:%Y-%m-%d %H:%M:%S}",
            "description": "Created by loadtest/prepare_event.py.",
            "venue": "Load Test Arena",
            "city": "İstanbul",
            "starts_at": (now + timedelta(days=30)).isoformat(),
            "sales_open_at": (now + timedelta(seconds=args.opens_in)).isoformat(),
            "sections": sections,
        },
        token=organizer_token(),
    )
    if status != 201:
        fail(f"create event: {status} {event}")
    print(event["id"])


if __name__ == "__main__":
    main()
