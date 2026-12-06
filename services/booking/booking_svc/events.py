"""`booking.confirmed` events.

EVENT_BACKEND picks the publisher: `log` only logs, `http` sends the event to the worker service,
`pubsub` publishes it to a Pub/Sub topic (a push subscription delivers it to the ticket function).
Publishing is best effort and runs after the response: a failed publish is logged with the
booking id and can be redone via /republish.
"""

import asyncio
import json
import logging
from datetime import UTC, datetime
from typing import Any, Protocol

import httpx

from booking_svc.models import Booking

logger = logging.getLogger("booking_svc.events")

EVENT_TYPE = "booking.confirmed"
EVENT_VERSION = 1


class EventPublisher(Protocol):
    async def publish(self, payload: dict) -> None: ...

    async def aclose(self) -> None: ...


class LogPublisher:
    """Logs the event instead of sending it (EVENT_BACKEND=log)."""

    async def publish(self, payload: dict) -> None:
        logger.info(
            EVENT_TYPE,
            extra={"booking_id": payload["booking_id"], "seat_count": len(payload["seats"])},
        )

    async def aclose(self) -> None:
        return None


class WorkerPublisher:
    """EVENT_BACKEND=http: POSTs the event to the worker service, which renders the ticket.

    5xx and network errors raise, so publish_with_retries tries again. A 4xx means the event
    itself is invalid; retrying can't help, so it is logged and dropped."""

    def __init__(self, worker_url: str, transport: httpx.AsyncBaseTransport | None = None) -> None:
        self.url = f"{worker_url.rstrip('/')}/tickets"
        self.client = httpx.AsyncClient(timeout=10.0, transport=transport)

    async def publish(self, payload: dict) -> None:
        response = await self.client.post(self.url, json=payload)
        if 400 <= response.status_code < 500:
            logger.error(
                "worker rejected the event",
                extra={"booking_id": payload["booking_id"], "status": response.status_code},
            )
            return
        response.raise_for_status()

    async def aclose(self) -> None:
        await self.client.aclose()


class PubSubPublisher:
    """EVENT_BACKEND=pubsub: publishes the event as JSON to PUBSUB_TOPIC.

    One client per process (it batches and keeps gRPC channels open). Its publish() returns a
    concurrent future that resolves on a background thread; wrapping it keeps the event loop
    free while Pub/Sub acknowledges. Credentials come from the environment (Workload Identity
    on GKE), never from a key file."""

    def __init__(self, topic: str, client: Any = None) -> None:
        if not topic:
            raise ValueError("EVENT_BACKEND=pubsub needs PUBSUB_TOPIC (projects/<p>/topics/<t>)")
        if client is None:
            from google.cloud import pubsub_v1  # imported only when this backend is used

            client = pubsub_v1.PublisherClient()
        self.topic = topic
        self.client = client

    async def publish(self, payload: dict) -> None:
        future = self.client.publish(
            self.topic,
            json.dumps(payload).encode(),
            type=payload["type"],
            version=str(payload["version"]),
            request_id=payload.get("request_id") or "",
        )
        await asyncio.wrap_future(future)  # raises on failure, so publish_with_retries retries

    async def aclose(self) -> None:
        # stop() flushes pending batches and blocks, so it runs off the event loop.
        await asyncio.to_thread(self.client.stop)


def make_publisher(backend: str, worker_url: str = "", pubsub_topic: str = "") -> EventPublisher:
    if backend == "log":
        return LogPublisher()
    if backend == "http":
        return WorkerPublisher(worker_url)
    if backend == "pubsub":
        return PubSubPublisher(pubsub_topic)
    raise NotImplementedError(f"EVENT_BACKEND={backend!r} is not supported")


def build_payload(booking: Booking, request_id: str | None) -> dict:
    """The v1 event contract."""
    return {
        "type": EVENT_TYPE,
        "version": EVENT_VERSION,
        "booking_id": str(booking.id),
        "user_id": booking.user_id,
        "buyer_email": booking.user_email,
        "buyer_name": booking.user_name,
        "event": {
            "id": booking.event_id,
            "title": booking.event_title,
            "venue": booking.venue,
            "city": booking.city,
            "starts_at": booking.event_starts_at.isoformat(),
        },
        "seats": [
            {"seat_id": s.seat_id, "section_name": s.section_name, "price_cents": s.price_cents}
            for s in booking.seats
        ],
        "total_price_cents": booking.total_price_cents,
        "confirmed_at": booking.created_at.astimezone(UTC).isoformat(),
        "request_id": request_id,
    }


async def publish_with_retries(
    publisher: EventPublisher, payload: dict, attempts: int = 3, base_delay_s: float = 0.5
) -> bool:
    """Best effort: retry with exponential backoff, never raise into the request."""
    for attempt in range(1, attempts + 1):
        try:
            await publisher.publish(payload)
            return True
        except Exception:
            logger.warning(
                "publish failed",
                exc_info=True,
                extra={"booking_id": payload["booking_id"], "attempt": attempt},
            )
            if attempt < attempts:
                await asyncio.sleep(base_delay_s * 2 ** (attempt - 1))
    logger.error(
        "booking.confirmed not published; ticket must be recovered by republishing",
        extra={"booking_id": payload["booking_id"], "at": datetime.now(UTC).isoformat()},
    )
    return False
