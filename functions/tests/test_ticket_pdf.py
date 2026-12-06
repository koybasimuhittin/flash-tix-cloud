"""ticket-pdf's push-envelope handling, with a fake bucket (no cloud access)."""

import base64
import importlib.util
import json
import uuid
from pathlib import Path

import pytest

MAIN = Path(__file__).parents[1] / "ticket_pdf" / "main.py"


@pytest.fixture
def fn():
    spec = importlib.util.spec_from_file_location("ticket_pdf_main", MAIN)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class FakeBucket:
    def __init__(self) -> None:
        self.objects: dict[str, bytes] = {}

    def blob(self, name: str):
        bucket = self

        class Blob:
            def upload_from_string(self, data: bytes, content_type: str) -> None:
                bucket.objects[name] = data

        return Blob()


class FakeRequest:
    def __init__(self, body: dict) -> None:
        self.body = body

    def get_json(self, silent: bool = False) -> dict:
        return self.body


def envelope(payload: dict) -> dict:
    data = base64.b64encode(json.dumps(payload).encode()).decode()
    return {"message": {"data": data, "messageId": "m1"}, "subscription": "s", "deliveryAttempt": 1}


EVENT = {
    "type": "booking.confirmed",
    "version": 1,
    "booking_id": str(uuid.uuid4()),
    "buyer_name": "Ayşe Gül Şahin",
    "event": {
        "id": 7,
        "title": "Rock Night",
        "venue": "Big Hall",
        "city": "İstanbul",
        "starts_at": "2026-12-20T17:00:00+00:00",
    },
    "seats": [{"seat_id": "A-3-12", "section_name": "Front", "price_cents": 150_000}],
}


def test_valid_push_writes_the_pdf_and_acknowledges(fn):
    bucket = FakeBucket()
    fn._bucket = bucket

    body, status = fn.handle_push(FakeRequest(envelope(EVENT)))

    assert status == 204
    assert bucket.objects[f"tickets/{EVENT['booking_id']}.pdf"].startswith(b"%PDF")


def test_malformed_message_is_acknowledged_without_writing(fn):
    bucket = FakeBucket()
    fn._bucket = bucket

    body, status = fn.handle_push(FakeRequest(envelope({**EVENT, "booking_id": "../etc"})))

    assert status == 204  # acknowledged: retrying a bad payload can never succeed
    assert bucket.objects == {}
