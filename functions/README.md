# Cloud Functions

Two HTTP functions (Cloud Run functions, gen2, Python 3.12). Neither has a copy of the ticket or
report logic: Terraform zips each `main.py` + `requirements.txt` together with the worker's own
`worker_svc/tickets.py` and `worker_svc/reports.py`, so local (worker service) and cloud
(functions) render identical files.

| Function | Trigger | Does |
|---|---|---|
| `ticket_pdf` (entry `handle_push`) | Pub/Sub **push** subscription on `booking-confirmed` (OIDC) | decode the push envelope → validate the v1 event → render the PDF → `tickets/<booking_id>.pdf` in GCS |
| `daily_report` (entry `generate_report`) | Cloud Scheduler, daily 03:00 Europe/Istanbul (OIDC) | query `bookingdb` as the read-only `report_reader` → `reports/<date>.csv` in GCS |

**Retry contract of `ticket_pdf`:**
- A malformed message gets **204**, which acknowledges it, plus an ERROR log. Retrying can't fix a bad payload, and this avoids poison retries.
- A storage failure raises, so the function returns **500**. Pub/Sub then retries with backoff and dead-letters the message after 5 attempts.
- Writing the same booking again overwrites the same object, so redeliveries are harmless.

Tests: `pytest functions/` (fake bucket, no cloud access).
