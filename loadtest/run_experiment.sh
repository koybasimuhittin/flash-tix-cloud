#!/usr/bin/env bash
# One load-test run, start to finish, with no manual steps in between:
#   1. a fresh target event (flash sale: sales open at T0)
#   2. Locust headless on the Locust VM (make loadtest-vm), cluster metrics polled from here
#   3. results copied back: Locust CSV/HTML, metrics.csv, monitoring.csv, config.json, oversell
#
#   loadtest/run_experiment.sh <experiment> <label>      e.g.  E1 run1
#
# Knobs (environment): SHAPE=ramp|steady|flash, USERS, DURATION, STEP, STEP_S, SPAWN_S,
# IDLE_USERS, T0_IN (s from now, flash), SPIKE_S, SECTIONS (1000 seats each), BUYER_ACCOUNTS.
set -euo pipefail
cd "$(dirname "$0")/.."

EXP=${1:?experiment id, e.g. E1}
LABEL=${2:?run label, e.g. run1}
SHAPE=${SHAPE:-steady}
SECTIONS=${SECTIONS:-$([ "$SHAPE" = flash ] && echo 1 || echo 20)}
BUYER_ACCOUNTS=${BUYER_ACCOUNTS:-2000}
ZONE=${ZONE:-us-central1-a}
SSH=(gcloud compute ssh locust --zone "$ZONE" --tunnel-through-iap --quiet)

LB_IP=$(kubectl -n flashtix get svc gateway -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
[ -n "$LB_IP" ] || { echo "no load balancer IP: run make cloud-up first" >&2; exit 1; }
export FLASHTIX_URL="http://$LB_IP"
set -a && . ./.env.cloud-client && set +a

OUT="loadtest/results/$EXP/$(date +%Y%m%d-%H%M%S)-$LABEL"
mkdir -p "$OUT"
echo "── $EXP/$LABEL → $OUT"

# 0. Same starting point for every run: each HPA back at its minimum (scale-down waits 300 s
#    after load stops). Nodes may still be 2; the start count is in metrics.csv and config.json.
for _ in $(seq 1 90); do
  extra=$(kubectl -n flashtix get hpa -o jsonpath='{range .items[*]}{.status.currentReplicas}{" "}{.spec.minReplicas}{"\n"}{end}' |
    awk '{s += $1 - $2} END {print s + 0}')
  [ "$extra" -le 0 ] && break
  [ "${announced:-}" ] || { echo "waiting for HPAs to scale back to their minimum..."; announced=1; }
  sleep 10
done
START_NODES=$(kubectl get nodes --no-headers | wc -l | tr -d ' ')

# 1. Target event. The flash sale opens at an absolute moment both sides agree on.
T0_EPOCH=0
OPENS_IN=0
if [ "$SHAPE" = flash ]; then
  OPENS_IN=${T0_IN:-120}
  T0_EPOCH=$(($(date +%s) + OPENS_IN))
fi
EVENT_ID=$(python3 loadtest/prepare_event.py --sections "$SECTIONS" --opens-in "$OPENS_IN" --label "$EXP $LABEL")
echo "event $EVENT_ID ($SECTIONS x 1000 seats)"

# 2. Locust VM: code + buyer accounts (created once; the database keeps them across sessions).
"${SSH[@]}" --command "mkdir -p ~/loadtest"
gcloud compute scp --zone "$ZONE" --tunnel-through-iap --quiet \
  loadtest/locustfile.py loadtest/shapes.py loadtest/seed_users.py locust:~/loadtest/
"${SSH[@]}" --command "cd ~/loadtest && FLASHTIX_URL=$FLASHTIX_URL python3 seed_users.py $BUYER_ACCOUNTS"

KNOBS="FLASHTIX_EVENT_ID=$EVENT_ID FLASHTIX_SHAPE=$SHAPE FLASHTIX_USER_COUNT=$BUYER_ACCOUNTS"
KNOBS+=" FLASHTIX_T0_EPOCH=$T0_EPOCH"
for knob in USERS DURATION STEP STEP_S SPAWN_S IDLE_USERS SPIKE_S; do
  [ -n "${!knob:-}" ] && KNOBS+=" FLASHTIX_$knob=${!knob}"
done

python3 loadtest/collect_metrics.py "$OUT/metrics.csv" 5 &
COLLECTOR=$!
trap 'kill $COLLECTOR 2>/dev/null || true' EXIT

START=$(date +%s)
"${SSH[@]}" --command "cd ~/loadtest && rm -rf out && mkdir out && ulimit -n 65535 && \
  env $KNOBS /opt/locust/bin/locust -f locustfile.py --headless -H $FLASHTIX_URL \
  --processes -1 --csv out/locust --csv-full-history --html out/report.html \
  --loglevel WARNING 2> out/locust.log" || echo "(locust exit code $? : failures were recorded)"
END=$(date +%s)
kill $COLLECTOR 2>/dev/null || true

# 3. Results. config.json comes first: a failing check below must not lose the run's record.
gcloud compute scp --zone "$ZONE" --tunnel-through-iap --quiet --recurse "locust:~/loadtest/out/*" "$OUT/"

python3 - "$OUT" <<PY
import json, subprocess, sys
def sh(*cmd):
    return subprocess.run(cmd, capture_output=True, text=True).stdout
def k(*args):
    return json.loads(sh("kubectl", "-n", "flashtix", *args, "-o", "json") or "{}")
config = {
    "experiment": "$EXP", "label": "$LABEL", "event_id": $EVENT_ID,
    "start_epoch": $START, "end_epoch": $END, "t0_epoch": $T0_EPOCH,
    "git_sha": sh("git", "rev-parse", "HEAD").strip(),
    "knobs": dict(kv.split("=", 1) for kv in "$KNOBS".split()),
    "seats": $SECTIONS * 1000,
    "start_nodes": $START_NODES,
    # What the cluster actually runs (the gateway's ConfigMap), not the local rendered file.
    "app_config": k("get", "cm", k("get", "deploy", "gateway")["spec"]["template"]["spec"]
                    ["containers"][0]["envFrom"][0]["configMapRef"]["name"]).get("data"),
    "mode": "monolith" if k("get", "deploy", "monolith", "--ignore-not-found").get("metadata")
            else "microservices",
    "hpa": {h["metadata"]["name"]: h["spec"] for h in k("get", "hpa").get("items", [])},
    "deployments": {
        d["metadata"]["name"]: {
            "image": d["spec"]["template"]["spec"]["containers"][0]["image"],
            "resources": d["spec"]["template"]["spec"]["containers"][0].get("resources"),
            # Experiment E8 removes the startup and readiness probes.
            "probes": sorted(p for p in d["spec"]["template"]["spec"]["containers"][0]
                             if p.endswith("Probe")),
        }
        for d in k("get", "deploy").get("items", [])
    },
    # Experiment E6: what the ticket function really runs with, read from the function itself.
    "ticket_fn": json.loads(sh("gcloud", "functions", "describe", "ticket-pdf",
        "--region", "${ZONE%-*}", "--format",
        "json(serviceConfig.maxInstanceCount,serviceConfig.maxInstanceRequestConcurrency,"
        "serviceConfig.availableCpu,serviceConfig.availableMemory)") or "{}").get("serviceConfig"),
    "node_pool": json.loads(sh("gcloud", "container", "node-pools", "describe", "main",
        "--cluster", "flashtix", "--zone", "$ZONE", "--format", "json(config.machineType,autoscaling)") or "{}"),
    "data_vm": sh("gcloud", "compute", "instances", "describe", "data-vm", "--zone", "$ZONE",
        "--format", "value(machineType.basename())").strip(),
}
json.dump(config, open(sys.argv[1] + "/config.json", "w"), indent=2)
PY

OVERSELL=0
FLASHTIX_DATA_VM=data-vm python3 scripts/check_oversell.py --strict | tee "$OUT/oversell.txt" || OVERSELL=1

# Cloud Monitoring publishes a sample minutes after it was taken (measured 2026-12-06: VM CPU
# ~230 s, Pub/Sub and the function ~50 s). Fetching right away would cut the end off every
# series. The wait overlaps with the HPA scale-down the next run waits for anyway.
LAG=${MONITORING_LAG_S:-270}
WAIT=$((END + LAG - $(date +%s)))
if [ "$WAIT" -gt 0 ]; then
  echo "waiting ${WAIT} s for Cloud Monitoring to catch up (MONITORING_LAG_S=0 skips this)"
  sleep "$WAIT"
fi
python3 loadtest/fetch_monitoring.py "$OUT/monitoring.csv" "$START" "$END" || echo "monitoring fetch failed"

echo "── done: $OUT ($((END - START)) s)"
[ "$OVERSELL" -eq 0 ] || { echo "OVERSELL CHECK FAILED: see $OUT/oversell.txt" >&2; exit 1; }
