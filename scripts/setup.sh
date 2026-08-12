#!/usr/bin/env bash
# Bootstrap minikube + ArgoCD + databases + sharded Alloy (DB Observability).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT}"

PROFILE="${MINIKUBE_PROFILE:-db-o11y}"
ARGOCD_NS="argocd"
ALLOY_NS="alloy"

log() { printf '\n==> %s\n' "$*"; }

# Refresh Grafana Cloud credentials from zsh without sourcing oh-my-zsh into bash.
log "Loading Grafana Cloud env vars from ~/.zshrc (via zsh)"
for var in REMOTE_WIRTE_ENDPOINT REMOTE_WRITE_ENDPOINT PROMETHEUS_USERNAME \
           REMOTE_WRITE_TOKEN LOKI_ENDPOINT LOKI_USER LOKI_TOKEN; do
  if [[ -z "${!var:-}" ]] && [[ -f "${HOME}/.zshrc" ]]; then
    val="$(zsh -c "source ~/.zshrc >/dev/null 2>&1; print -r -- \${${var}-}" 2>/dev/null || true)"
    if [[ -n "${val}" ]]; then
      export "${var}=${val}"
    fi
  fi
done

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "Required command not found: $1" >&2
    exit 1
  }
}

need_cmd minikube
need_cmd kubectl
need_cmd helm
need_cmd git
need_cmd python3

chmod +x "${ROOT}/scripts/"*.sh

log "Syncing databases.json into Helm values"
"${ROOT}/scripts/sync-values.sh"

log "Starting minikube profile '${PROFILE}'"
if minikube status -p "${PROFILE}" >/dev/null 2>&1; then
  echo "Minikube profile ${PROFILE} already running"
else
  minikube start -p "${PROFILE}" \
    --cpus="${MINIKUBE_CPUS:-4}" \
    --memory="${MINIKUBE_MEMORY:-6144}" \
    --driver="${MINIKUBE_DRIVER:-docker}"
fi
kubectl config use-context "${PROFILE}"

log "Installing Argo CD"
kubectl create namespace "${ARGOCD_NS}" --dry-run=client -o yaml | kubectl apply -f -
# Server-side apply avoids CRD annotation size limits on newer Argo CD manifests.
kubectl apply --server-side --force-conflicts -n "${ARGOCD_NS}" \
  -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml

log "Waiting for Argo CD server"
kubectl -n "${ARGOCD_NS}" rollout status deployment/argocd-server --timeout=300s
kubectl -n "${ARGOCD_NS}" wait --for=condition=Available deployment/argocd-repo-server --timeout=300s

log "Creating namespaces and Grafana Cloud secret"
kubectl create namespace "${ALLOY_NS}" --dry-run=client -o yaml | kubectl apply -f -
"${ROOT}/scripts/create-grafana-secret.sh"

log "Deploying MySQL x2 and PostgreSQL x2"
kubectl apply -f "${ROOT}/manifests/databases/"

log "Copying DB credentials into alloy namespace"
kubectl get secret db-credentials -n databases -o yaml \
  | sed "s/namespace: databases/namespace: ${ALLOY_NS}/" \
  | grep -v 'resourceVersion:\|uid:\|creationTimestamp:' \
  | kubectl apply -f -

log "Deploying in-cluster git server for Argo CD"
kubectl apply -f "${ROOT}/manifests/git-server/"
kubectl -n git-server rollout status deployment/git-server --timeout=180s

log "Ensuring git commit exists"
if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  git init
fi
git add -A
if git diff --cached --quiet && git rev-parse HEAD >/dev/null 2>&1; then
  echo "Working tree already committed"
else
  git -c user.email="demo@localhost" -c user.name="demo" commit -m "chore: alloy-db-o11y demo manifests" || true
fi

# Ensure there is at least one commit
if ! git rev-parse HEAD >/dev/null 2>&1; then
  git -c user.email="demo@localhost" -c user.name="demo" commit --allow-empty -m "chore: initial commit"
fi

log "Publishing bare repo to git-server (dumb HTTP)"
BARE_DIR="$(mktemp -d)/alloy-db-o11y.git"
git clone --bare "${ROOT}" "${BARE_DIR}"
git --git-dir="${BARE_DIR}" update-server-info
# Enable dumb HTTP fetch of refs
ln -sf ../hooks/post-update.sample "${BARE_DIR}/hooks/post-update" 2>/dev/null || true
chmod +x "${BARE_DIR}/hooks/post-update" 2>/dev/null || true
git --git-dir="${BARE_DIR}" update-server-info

POD="$(kubectl -n git-server get pod -l app=git-server -o jsonpath='{.items[0].metadata.name}')"
kubectl -n git-server exec "${POD}" -- rm -rf /git/alloy-db-o11y.git
kubectl -n git-server cp "${BARE_DIR}" "${POD}:/git/alloy-db-o11y.git"
kubectl -n git-server exec "${POD}" -- git --git-dir=/git/alloy-db-o11y.git update-server-info
rm -rf "$(dirname "${BARE_DIR}")"

log "Verifying Argo CD can reach the git HTTP endpoint"
kubectl -n argocd delete pod -l app.kubernetes.io/name=argocd-repo-server --ignore-not-found
kubectl -n argocd wait --for=condition=Available deployment/argocd-repo-server --timeout=180s
# Quick connectivity check from a throwaway pod
kubectl run git-curl --rm -i --restart=Never --image=curlimages/curl:8.5.0 -- \
  -sfI "http://git-server.git-server.svc.cluster.local/alloy-db-o11y.git/HEAD" \
  || echo "WARN: HEAD check failed; Argo CD may still succeed after repo-server restart"

log "Registering repo with Argo CD (insecure HTTP)"
# Declarative repo secret for plain HTTP git
kubectl apply -f - <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: repo-alloy-db-o11y
  namespace: argocd
  labels:
    argocd.argoproj.io/secret-type: repository
stringData:
  type: git
  url: http://git-server.git-server.svc.cluster.local/alloy-db-o11y.git
  insecure: "true"
EOF

log "Applying Argo CD Application (Alloy Helm chart)"
kubectl apply -f "${ROOT}/argocd/applications/alloy-db-o11y.yaml"

log "Waiting for databases to become ready"
for dep in mysql-1 mysql-2 postgres-1 postgres-2; do
  kubectl -n databases rollout status "deployment/${dep}" --timeout=300s
done

log "Waiting for Alloy shards"
# Give Argo CD a moment to sync
sleep 15
for i in $(seq 1 60); do
  READY="$(kubectl -n "${ALLOY_NS}" get deploy -l app.kubernetes.io/name=alloy-db-o11y \
    -o jsonpath='{range .items[*]}{.status.readyReplicas}{"\n"}{end}' 2>/dev/null | awk '{s+=$1} END {print s+0}')"
  WANT="$(kubectl -n "${ALLOY_NS}" get deploy -l app.kubernetes.io/name=alloy-db-o11y \
    -o jsonpath='{range .items[*]}{.spec.replicas}{"\n"}{end}' 2>/dev/null | awk '{s+=$1} END {print s+0}')"
  if [[ "${WANT}" -gt 0 && "${READY}" -eq "${WANT}" ]]; then
    echo "Alloy deployments ready: ${READY}/${WANT}"
    break
  fi
  echo "Waiting for Alloy... (${READY:-0}/${WANT:-?} ready), Argo CD sync attempt ${i}"
  kubectl -n argocd patch application alloy-db-o11y --type merge \
    -p '{"operation":{"initiatedBy":{"username":"admin"},"sync":{"revision":"HEAD"}}}' 2>/dev/null || true
  sleep 10
done

log "Status summary"
kubectl -n databases get pods,svc
kubectl -n "${ALLOY_NS}" get deploy,pods,cm
kubectl -n argocd get application alloy-db-o11y -o wide 2>/dev/null || true

cat <<EOF

Setup complete.

Next steps:
  1. Open Grafana Cloud → Database Observability and confirm mysql-1/2 and postgres-1/2 appear.
  2. Change spread: edit databases.json databasesPerAlloy (e.g. 1 or 4), then:
       ./scripts/sync-values.sh
       git add -A && git commit -m "chore: retune alloy spread"
       ./scripts/publish-git.sh
       # Argo CD will auto-sync and rescale Alloy shards
  3. Argo CD UI (optional):
       kubectl -n argocd port-forward svc/argocd-server 8080:443
       # password: kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d

EOF
