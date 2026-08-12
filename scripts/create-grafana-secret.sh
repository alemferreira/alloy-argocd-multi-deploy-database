#!/usr/bin/env bash
# Create / update the Grafana Cloud credentials Secret in the alloy namespace.
# Expects env vars (typically from ~/.zshrc):
#   REMOTE_WIRTE_ENDPOINT or REMOTE_WRITE_ENDPOINT
#   PROMETHEUS_USERNAME
#   REMOTE_WRITE_TOKEN
#   LOKI_ENDPOINT
#   LOKI_USER
#   LOKI_TOKEN

set -euo pipefail

NAMESPACE="${NAMESPACE:-alloy}"

# Load Grafana Cloud vars from zsh without sourcing oh-my-zsh into bash.
load_cloud_env() {
  local var
  for var in REMOTE_WIRTE_ENDPOINT REMOTE_WRITE_ENDPOINT PROMETHEUS_USERNAME \
             REMOTE_WRITE_TOKEN LOKI_ENDPOINT LOKI_USER LOKI_TOKEN; do
    if [[ -z "${!var:-}" ]] && [[ -f "${HOME}/.zshrc" ]]; then
      local val
      val="$(zsh -c "source ~/.zshrc >/dev/null 2>&1; print -r -- \${${var}-}" 2>/dev/null || true)"
      if [[ -n "${val}" ]]; then
        export "${var}=${val}"
      fi
    fi
  done
}
load_cloud_env

METRICS_URL="${REMOTE_WIRTE_ENDPOINT:-${REMOTE_WRITE_ENDPOINT:-}}"
METRICS_USER="${PROMETHEUS_USERNAME:-}"
METRICS_TOKEN="${REMOTE_WRITE_TOKEN:-}"
LOGS_URL="${LOKI_ENDPOINT:-}"
LOGS_USER="${LOKI_USER:-}"
LOGS_TOKEN="${LOKI_TOKEN:-}"

# Grafana Cloud Loki write API must end with /loki/api/v1/push
if [[ -n "${LOGS_URL}" && "${LOGS_URL}" != *"/loki/api/v1/push"* ]]; then
  LOGS_URL="${LOGS_URL%/}/loki/api/v1/push"
  echo "Normalized LOKI_ENDPOINT to include /loki/api/v1/push"
fi

# Prometheus remote write often already includes /api/prom/push; leave as-is.

missing=()
[[ -z "${METRICS_URL}" ]] && missing+=("REMOTE_WIRTE_ENDPOINT (or REMOTE_WRITE_ENDPOINT)")
[[ -z "${METRICS_USER}" ]] && missing+=("PROMETHEUS_USERNAME")
[[ -z "${METRICS_TOKEN}" ]] && missing+=("REMOTE_WRITE_TOKEN")
[[ -z "${LOGS_URL}" ]] && missing+=("LOKI_ENDPOINT")
[[ -z "${LOGS_USER}" ]] && missing+=("LOKI_USER")
[[ -z "${LOGS_TOKEN}" ]] && missing+=("LOKI_TOKEN")

if ((${#missing[@]} > 0)); then
  echo "Missing required Grafana Cloud env vars:" >&2
  printf '  - %s\n' "${missing[@]}" >&2
  echo "Source ~/.zshrc or export them, then re-run." >&2
  exit 1
fi

kubectl create namespace "${NAMESPACE}" --dry-run=client -o yaml | kubectl apply -f -

kubectl create secret generic grafana-cloud-credentials \
  --namespace "${NAMESPACE}" \
  --from-literal=GCLOUD_HOSTED_METRICS_URL="${METRICS_URL}" \
  --from-literal=GCLOUD_HOSTED_METRICS_ID="${METRICS_USER}" \
  --from-literal=GCLOUD_METRICS_API_KEY="${METRICS_TOKEN}" \
  --from-literal=GCLOUD_HOSTED_LOGS_URL="${LOGS_URL}" \
  --from-literal=GCLOUD_HOSTED_LOGS_ID="${LOGS_USER}" \
  --from-literal=GCLOUD_LOGS_API_KEY="${LOGS_TOKEN}" \
  --dry-run=client -o yaml | kubectl apply -f -

echo "Secret grafana-cloud-credentials applied in namespace ${NAMESPACE}"
