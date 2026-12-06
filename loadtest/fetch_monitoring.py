"""After a run: pull Cloud Monitoring series for the run window into monitoring.csv.
Covers what kubectl cannot see: data-vm CPU, the Pub/Sub backlog and the ticket function.

    python3 loadtest/fetch_monitoring.py <out.csv> <start_epoch> <end_epoch>
"""

import csv
import json
import subprocess
import sys
import urllib.parse
import urllib.request
from datetime import UTC, datetime

SERIES = {
    "data_vm_cpu": 'metric.type="compute.googleapis.com/instance/cpu/utilization" '
    'AND metric.labels.instance_name="data-vm"',
    "locust_vm_cpu": 'metric.type="compute.googleapis.com/instance/cpu/utilization" '
    'AND metric.labels.instance_name="locust"',
    "pubsub_backlog": 'metric.type="pubsub.googleapis.com/subscription/num_undelivered_messages" '
    'AND resource.labels.subscription_id="booking-confirmed-ticket-pdf"',
    "pubsub_oldest_age_s": 'metric.type="pubsub.googleapis.com/subscription/'
    'oldest_unacked_message_age" '
    'AND resource.labels.subscription_id="booking-confirmed-ticket-pdf"',
    "dlq_messages": 'metric.type="pubsub.googleapis.com/topic/send_message_operation_count" '
    'AND resource.labels.topic_id="booking-confirmed-dlq"',
    "ticket_fn_instances": 'metric.type="run.googleapis.com/container/instance_count" '
    'AND resource.labels.service_name="ticket-pdf"',
}


def gcloud(*args: str) -> str:
    result = subprocess.run(["gcloud", *args], capture_output=True, text=True, check=True)
    return result.stdout.strip()


def rfc3339(epoch: float) -> str:
    return datetime.fromtimestamp(epoch, UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def main() -> None:
    out, start, end = sys.argv[1], float(sys.argv[2]), float(sys.argv[3])
    project = gcloud("config", "get-value", "project")
    token = gcloud("auth", "print-access-token")
    with open(out, "w", newline="") as fh:
        writer = csv.writer(fh)
        writer.writerow(["ts", "series", "labels", "value"])
        for name, flt in SERIES.items():
            query = urllib.parse.urlencode(
                {
                    "filter": flt,
                    "interval.startTime": rfc3339(start - 60),
                    "interval.endTime": rfc3339(end + 120),
                }
            )
            url = f"https://monitoring.googleapis.com/v3/projects/{project}/timeSeries?{query}"
            request = urllib.request.Request(url, headers={"Authorization": f"Bearer {token}"})
            with urllib.request.urlopen(request, timeout=30) as response:
                body = json.load(response)
            for series in body.get("timeSeries", []):
                labels = json.dumps(series["metric"].get("labels", {}), sort_keys=True)
                for point in series["points"]:
                    ts = point["interval"]["endTime"]
                    value = next(iter(point["value"].values()))
                    writer.writerow([ts, name, labels, value])


if __name__ == "__main__":
    main()
