#!/usr/bin/env bash
# data-vm startup script (Ubuntu 24.04). Runs on every boot, so every step is idempotent:
#   1. read the passwords from Secret Manager (never from metadata)
#   2. install PostgreSQL 16 + Redis 7 on the first boot
#   3. (re)write their config: private access only, sized to the machine
#   4. (re)create the per-service databases and roles (infra/postgres/init-databases.sh)
set -euo pipefail
# stdout/stderr are forwarded to the serial console and Cloud Logging by the script runner.

MD="http://metadata.google.internal/computeMetadata/v1"
md() { curl -fsS -H "Metadata-Flavor: Google" "$MD/$1"; }
attr() { md "instance/attributes/$1"; }

PROJECT=$(md project/project-id)
SECRET=$(attr secret-name)
ALLOWED_RANGES=$(attr allowed-ranges)
REDIS_MAXMEMORY=$(attr redis-maxmemory)

# ── 1. Passwords ──────────────────────────────────────────────────────────
TOKEN=$(md instance/service-accounts/default/token |
  python3 -c 'import json, sys; print(json.load(sys.stdin)["access_token"])')
umask 077
curl -fsS -H "Authorization: Bearer $TOKEN" \
  "https://secretmanager.googleapis.com/v1/projects/$PROJECT/secrets/$SECRET/versions/latest:access" |
  python3 -c 'import base64, json, sys; print(base64.b64decode(json.load(sys.stdin)["payload"]["data"]).decode())' \
    >/root/flashtix.env
set -a
# shellcheck disable=SC1091
. /root/flashtix.env
set +a
umask 022

# ── 2. Packages (first boot only) ─────────────────────────────────────────
if ! command -v pg_ctlcluster >/dev/null || ! command -v redis-server >/dev/null; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -q
  apt-get install -yq postgresql-16 redis-server
fi

# ── 3a. PostgreSQL config ─────────────────────────────────────────────────
PGCONF=/etc/postgresql/16/main
MEM_MB=$(awk '/MemTotal/ {print int($2 / 1024)}' /proc/meminfo)
cat >"$PGCONF/conf.d/flashtix.conf" <<EOF
# Managed by the flashtix startup script; rewritten on every boot.
listen_addresses = '*'
max_connections = 300          # sum of all service pools at max replicas fits under this
shared_buffers = $((MEM_MB / 4))MB
effective_cache_size = $((MEM_MB / 2))MB
password_encryption = scram-sha-256
EOF

# Only the VPC ranges may connect, with a password. Our block is replaced on every boot.
HBA="$PGCONF/pg_hba.conf"
sed -i '/^# flashtix-begin$/,/^# flashtix-end$/d' "$HBA"
{
  echo "# flashtix-begin"
  for cidr in $ALLOWED_RANGES; do echo "host all all $cidr scram-sha-256"; done
  echo "# flashtix-end"
} >>"$HBA"

systemctl restart postgresql
until pg_isready -q; do sleep 1; done

# ── 4. Databases and roles ────────────────────────────────────────────────
attr init-databases >/tmp/init-databases.sh
sudo -u postgres env \
  AUTH_DB_PASSWORD="$AUTH_DB_PASSWORD" CATALOG_DB_PASSWORD="$CATALOG_DB_PASSWORD" \
  BOOKING_DB_PASSWORD="$BOOKING_DB_PASSWORD" REPORT_DB_PASSWORD="$REPORT_DB_PASSWORD" \
  bash /tmp/init-databases.sh
rm -f /tmp/init-databases.sh

# ── 3b. Redis config ──────────────────────────────────────────────────────
# Included last, so these settings override the distribution defaults.
umask 027
cat >/etc/redis/flashtix.conf <<EOF
# Managed by the flashtix startup script; rewritten on every boot.
# (Redis config allows comments only on their own lines.)
bind 0.0.0.0
# Access is limited by requirepass and the VPC firewall.
protected-mode no
requirepass $REDIS_PASSWORD
appendonly yes
appendfsync everysec
maxmemory $REDIS_MAXMEMORY
# Never drop seat holds silently: a full Redis rejects writes instead.
maxmemory-policy noeviction
EOF
umask 022
chown redis:redis /etc/redis/flashtix.conf
grep -qx "include /etc/redis/flashtix.conf" /etc/redis/redis.conf ||
  echo "include /etc/redis/flashtix.conf" >>/etc/redis/redis.conf
systemctl restart redis-server

echo "data-vm ready: postgres + redis configured"
