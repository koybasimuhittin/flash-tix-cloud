"""ticket-pdf: Pub/Sub push → PDF ticket in GCS.

Deployed with worker_svc/tickets.py next to it (see functions/README.md)."""

import base64
import json
import os
import time

import functions_framework
from google.cloud import storage

from worker_svc.tickets import BookingConfirmed, render_pdf, ticket_name

_bucket = None


def bucket():
    """One client per instance, created on first use (not at import, so tests can swap it)."""
    global _bucket
    if _bucket is None:
        _bucket = storage.Client().bucket(os.environ["GCS_BUCKET"])
    return _bucket


def log(severity: str, message: str, **fields) -> None:
    """One JSON line on stdout = one structured Cloud Logging entry."""
    print(json.dumps({"severity": severity, "message": message, **fields}), flush=True)


def parse_push(envelope: dict) -> BookingConfirmed:
    """Push envelope: {"message": {"data": <base64 JSON>, "messageId": ...}, "subscription": ...}"""
    data = base64.b64decode(envelope["message"]["data"], validate=True)
    return BookingConfirmed.model_validate_json(data)


@functions_framework.http
def handle_push(request):
    envelope = request.get_json(silent=True) or {}
    message = envelope.get("message") or {}
    try:
        booking = parse_push(envelope)
    except (KeyError, TypeError, ValueError) as exc:  # pydantic and base64 errors are ValueErrors
        # Acknowledge: a malformed event can never succeed, so retrying would only loop.
        log(
            "ERROR",
            "invalid booking.confirmed message",
            message_id=message.get("messageId"),
            error=str(exc)[:500],
        )
        return ("", 204)

    started = time.perf_counter()
    pdf = render_pdf(booking)
    render_ms = round((time.perf_counter() - started) * 1000, 1)
    # Any storage error propagates → HTTP 500 → Pub/Sub retries (then the dead-letter topic).
    bucket().blob(ticket_name(booking.booking_id)).upload_from_string(
        pdf, content_type="application/pdf"
    )
    log(
        "INFO",
        "ticket rendered",
        booking_id=str(booking.booking_id),
        seat_count=len(booking.seats),
        render_ms=render_ms,
        bytes=len(pdf),
        message_id=message.get("messageId"),
        delivery_attempt=envelope.get("deliveryAttempt"),
        request_id=booking.request_id,
    )
    return ("", 204)
