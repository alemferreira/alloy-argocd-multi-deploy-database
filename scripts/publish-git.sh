#!/usr/bin/env bash
# Re-publish the local git repo to the in-cluster SSH git server.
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

BARE_PARENT="$(mktemp -d)"
BARE_DIR="${BARE_PARENT}/alloy-db-o11y.git"
git clone --bare "${ROOT}" "${BARE_DIR}"

POD="$(kubectl -n git-server get pod -l app=git-server -o jsonpath='{.items[0].metadata.name}')"
kubectl -n git-server exec "${POD}" -- rm -rf /srv/git/alloy-db-o11y.git
kubectl -n git-server cp "${BARE_DIR}" "${POD}:/srv/git/alloy-db-o11y.git"
kubectl -n git-server exec "${POD}" -- sh -c 'chown -R git:git /srv/git/alloy-db-o11y.git 2>/dev/null || true'
rm -rf "${BARE_PARENT}"

echo "Published bare repo to git-server:/srv/git/alloy-db-o11y.git"
kubectl -n argocd patch application alloy-db-o11y --type merge \
  -p '{"operation":{"initiatedBy":{"username":"admin"},"sync":{"revision":"HEAD"}}}' \
  >/dev/null 2>&1 || true
echo "Triggered Argo CD sync for alloy-db-o11y"
