"""daily-report: Cloud Scheduler → CSV of yesterday's sales (Europe/Istanbul) in GCS.

Deployed with worker_svc/reports.py next to it (see functions/README.md). Reaches the data VM's
private IP through Direct VPC egress, as the read-only report_reader role."""

import asyncio
import json
import os
import time

import functions_framework
from google.cloud import storage
from sqlalchemy.ext.asyncio import create_async_engine
from sqlalchemy.pool import NullPool

from worker_svc.reports import fetch_rows, report_day, report_name, to_csv


async def _rows(day):
    # A daily job: one short-lived connection, no pool kept between invocations.
    engine = create_async_engine(os.environ["REPORT_DATABASE_URL"], poolclass=NullPool)
    try:
        return await fetch_rows(engine, day)
    finally:
        await engine.dispose()


@functions_framework.http
def generate_report(request):
    try:
        day = report_day(request.args.get("date"))  # default: yesterday in Istanbul
    except ValueError:
        return ({"code": "INVALID_DATE"}, 422)

    started = time.perf_counter()
    rows = asyncio.run(_rows(day))
    name = report_name(day)
    storage.Client().bucket(os.environ["GCS_BUCKET"]).blob(name).upload_from_string(
        to_csv(rows), content_type="text/csv"
    )
    summary = {
        "date": day.isoformat(),
        "object": name,
        "events": len(rows),
        "bookings": sum(row[2] for row in rows),
        "seats": sum(row[3] for row in rows),
        "revenue_cents": sum(row[4] for row in rows),
        "duration_ms": round((time.perf_counter() - started) * 1000, 1),
    }
    print(json.dumps({"severity": "INFO", "message": "report written", **summary}), flush=True)
    return summary
