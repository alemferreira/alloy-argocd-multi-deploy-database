#!/usr/bin/env bash
# Sync databases.json into charts/alloy-db-o11y/values.yaml (databases + databasesPerAlloy).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
JSON="${ROOT}/databases.json"
VALUES="${ROOT}/charts/alloy-db-o11y/values.yaml"

if ! command -v python3 >/dev/null 2>&1; then
  echo "python3 is required to sync values from databases.json" >&2
  exit 1
fi

python3 - <<'PY' "${JSON}" "${VALUES}"
import json
import sys
from pathlib import Path

json_path, values_path = Path(sys.argv[1]), Path(sys.argv[2])
data = json.loads(json_path.read_text())

alloy_block = """alloy:
  image:
    repository: grafana/alloy
    tag: "v1.17.0"
    pullPolicy: IfNotPresent
  resources:
    requests:
      cpu: 50m
      memory: 64Mi
    limits:
      cpu: 200m
      memory: 256Mi
  # Secret created by scripts/create-grafana-secret.sh
  grafanaCloudSecretName: grafana-cloud-credentials
  # Secret with DB passwords (copied into alloy namespace by setup.sh)
  dbCredentialsSecretName: db-credentials
"""

lines = [
    "# Generated/synced from databases.json — edit databases.json then run scripts/sync-values.sh\n",
    "\n",
    alloy_block,
    "\n",
    f"databasesPerAlloy: {int(data['databasesPerAlloy'])}\n",
    "\n",
    "databases:\n",
]
for db in data["databases"]:
    lines.append(f"  - name: {db['name']}\n")
    lines.append(f"    engine: {db['engine']}\n")
    lines.append(f"    host: {db['host']}\n")
    lines.append(f"    port: {db['port']}\n")
    lines.append(f"    database: {db['database']}\n")
    lines.append(f"    username: {db['username']}\n")
    lines.append(f"    passwordSecret: {db['passwordSecret']}\n")
    lines.append(f"    passwordKey: {db['passwordKey']}\n")
    if "sslmode" in db:
        lines.append(f"    sslmode: {db['sslmode']}\n")

values_path.write_text("".join(lines))
print(f"Synced {json_path} -> {values_path}")
PY
