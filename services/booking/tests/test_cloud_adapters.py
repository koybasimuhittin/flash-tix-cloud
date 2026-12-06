"""The Pub/Sub publisher and GCS storage adapters, with fake clients (no cloud access)."""

import json
from concurrent.futures import Future

import pytest

from booking_svc.events import PubSubPublisher
from booking_svc.storage import GcsStorage


class FakePublisherClient:
    def __init__(self) -> None:
        self.published: list[tuple[str, bytes, dict]] = []
        self.stopped = False

    def publish(self, topic: str, data: bytes, **attrs: str) -> Future:
        self.published.append((topic, data, attrs))
        future: Future = Future()
        future.set_result("message-id-1")
        return future

    def stop(self) -> None:
        self.stopped = True


@pytest.mark.anyio
async def test_pubsub_publisher_sends_json_with_attributes_and_flushes_on_close():
    client = FakePublisherClient()
    publisher = PubSubPublisher("projects/p/topics/booking-confirmed", client=client)
    payload = {"type": "booking.confirmed", "version": 1, "booking_id": "b1", "request_id": "r1"}

    await publisher.publish(payload)
    await publisher.aclose()

    topic, data, attrs = client.published[0]
    assert topic == "projects/p/topics/booking-confirmed"
    assert json.loads(data) == payload
    assert attrs == {"type": "booking.confirmed", "version": "1", "request_id": "r1"}
    assert client.stopped


class FakeBlob:
    def __init__(self, store: dict[str, bytes], name: str) -> None:
        self.store, self.name = store, name

    def exists(self) -> bool:
        return self.name in self.store

    def download_as_bytes(self) -> bytes:
        return self.store[self.name]


class FakeStorageClient:
    def __init__(self, store: dict[str, bytes]) -> None:
        self.store = store

    def bucket(self, name: str) -> "FakeStorageClient":
        return self

    def blob(self, name: str) -> FakeBlob:
        return FakeBlob(self.store, name)


@pytest.mark.anyio
async def test_gcs_storage_reads_objects_like_local_storage():
    storage = GcsStorage("bucket", client=FakeStorageClient({"tickets/x.pdf": b"%PDF"}))

    assert await storage.exists("tickets/x.pdf")
    assert not await storage.exists("tickets/missing.pdf")
    assert await storage.read("tickets/x.pdf") == b"%PDF"
