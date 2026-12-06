"""Where ticket PDFs and report CSVs (written by the worker service) are read from.

STORAGE_BACKEND=local reads the folder shared with the worker; STORAGE_BACKEND=gcs reads the
private Cloud Storage bucket the functions write to.
"""

import asyncio
import datetime
import uuid
from pathlib import Path
from typing import Any, Protocol


class TicketStorage(Protocol):
    async def exists(self, name: str) -> bool: ...

    async def read(self, name: str) -> bytes: ...


class LocalStorage:
    def __init__(self, root: str) -> None:
        self.root = Path(root)

    async def exists(self, name: str) -> bool:
        return (self.root / name).is_file()

    async def read(self, name: str) -> bytes:
        # File I/O off the event loop (never block the event loop).
        return await asyncio.to_thread((self.root / name).read_bytes)


class GcsStorage:
    """Same interface as LocalStorage, backed by a GCS bucket.

    The client library is synchronous, so each call runs in a thread. Credentials come from the
    environment (Workload Identity on GKE); the bucket stays private and booking-service checks
    ownership before streaming a file, so no signed URLs are needed."""

    def __init__(self, bucket: str, client: Any = None) -> None:
        if not bucket:
            raise ValueError("STORAGE_BACKEND=gcs needs GCS_BUCKET")
        if client is None:
            from google.cloud import storage  # imported only when this backend is used

            client = storage.Client()
        self.bucket = client.bucket(bucket)

    async def exists(self, name: str) -> bool:
        return await asyncio.to_thread(self.bucket.blob(name).exists)

    async def read(self, name: str) -> bytes:
        return await asyncio.to_thread(self.bucket.blob(name).download_as_bytes)


def make_storage(backend: str, local_dir: str, gcs_bucket: str = "") -> TicketStorage:
    if backend == "local":
        return LocalStorage(local_dir)
    if backend == "gcs":
        return GcsStorage(gcs_bucket)
    raise NotImplementedError(f"STORAGE_BACKEND={backend!r} is not supported")


def report_name(day: datetime.date) -> str:
    """Built from the typed date, never from the raw path text (no traversal via the URL)."""
    return f"reports/{day.isoformat()}.csv"


def ticket_name(booking_id: uuid.UUID) -> str:
    """Object names are built from the typed booking id only, never from request text."""
    return f"tickets/{booking_id}.pdf"
