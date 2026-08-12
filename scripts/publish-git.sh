#!/usr/bin/env bash
# Re-publish the local git repo to the in-cluster dumb-HTTP git server.
# Run after committing changes so Argo CD can pick them up.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT}"

PROFILE="${MINIKUBE_PROFILE:-db-o11y}"
kubectl config use-context "${PROFILE}" >/dev/null

"${ROOT}/scripts/sync-values.sh"

if ! git diff --quiet || ! git diff --cached --quiet; then
  echo "Uncommitted changes detected. Commit them first (or stash)." >&2
  git status --short >&2
  exit 1
fi

BARE_DIR="$(mktemp -d)/alloy-db-o11y.git"
git clone --bare "${ROOT}" "${BARE_DIR}"
git --git-dir="${BARE_DIR}" update-server-info

POD="$(kubectl -n git-server get pod -l app=git-server -o jsonpath='{.items[0].metadata.name}')"
kubectl -n git-server exec "${POD}" -- rm -rf /git/alloy-db-o11y.git
kubectl -n git-server cp "${BARE_DIR}" "${POD}:/git/alloy-db-o11y.git"
kubectl -n git-server exec "${POD}" -- git --git-dir=/git/alloy-db-o11y.git update-server-info
rm -rf "$(dirname "${BARE_DIR}")"

echo "Published to http://git-server.git-server.svc.cluster.local/alloy-db-o11y.git"
kubectl -n argocd patch application alloy-db-o11y --type merge \
  -p '{"operation":{"initiatedBy":{"username":"admin"},"sync":{"revision":"HEAD"}}}' \
  >/dev/null 2>&1 || true
echo "Triggered Argo CD sync for alloy-db-o11y"
