# Alloy + Argo CD multi-deploy Database Observability (minikube)

Take a JSON inventory of databases, shard them across multiple Grafana Alloy
Deployments (`databasesPerAlloy`), and sync those Deployments with **one Argo CD
Application**. Alloy ships metrics and query telemetry to Grafana Cloud Database
Observability.

## What gets deployed

| Component | Details |
|-----------|---------|
| Minikube profile | `db-o11y` |
| Databases | 2× MySQL 8.0 + 2× PostgreSQL 16 (tiny resource limits) |
| Alloy | Helm chart `charts/alloy-db-o11y` → N Deployments (default **2**, one per 2 DBs) |
| Argo CD | Official install + Application `alloy-db-o11y` |
| Git (in-cluster) | Alpine SSH + git bare repo so Argo CD can sync without GitHub |

Default spread with 4 databases and `databasesPerAlloy: 2`:

- **shard-0** → `mysql-1`, `mysql-2`
- **shard-1** → `postgres-1`, `postgres-2`

## Prerequisites

- `minikube`, `kubectl`, `helm`, `git`, `python3`
- Grafana Cloud stack credentials in your environment (typically `~/.zshrc`):

| Env var | Used for |
|---------|----------|
| `REMOTE_WIRTE_ENDPOINT` (or `REMOTE_WRITE_ENDPOINT`) | Prometheus remote write URL |
| `PROMETHEUS_USERNAME` | Metrics instance ID |
| `REMOTE_WRITE_TOKEN` | Metrics API token |
| `LOKI_ENDPOINT` | Loki push URL (base host or full `.../loki/api/v1/push`) |
| `LOKI_USER` | Logs instance ID |
| `LOKI_TOKEN` | Logs API token |

`scripts/create-grafana-secret.sh` appends `/loki/api/v1/push` when missing.

## Quick start

```bash
./scripts/setup.sh
```

The script will:

1. Source `~/.zshrc` and create Secret `grafana-cloud-credentials` in `alloy`
2. Start minikube (`db-o11y`) and install Argo CD
3. Deploy the four databases (with `db-o11y` users + Performance Schema / `pg_stat_statements`)
4. Publish this repo to an in-cluster git server
5. Apply the Argo CD Application that renders the Alloy Helm chart

## Configure spread

Edit [`databases.json`](databases.json):

```json
{
  "databasesPerAlloy": 2,
  "databases": [ ... ]
}
```

Examples:

| `databasesPerAlloy` | Alloy Deployments |
|---------------------|-------------------|
| `1` | 4 (one DB each) |
| `2` | 2 (default) |
| `4` | 1 (all DBs on one Alloy) |

Then republish:

```bash
./scripts/sync-values.sh
git add databases.json charts/alloy-db-o11y/values.yaml
git commit -m "chore: change alloy spread"
./scripts/publish-git.sh
```

Argo CD auto-syncs and recreates shards.

## Layout

```
databases.json                 # inventory + databasesPerAlloy
charts/alloy-db-o11y/          # Helm chart (shards Alloy Deployments)
argocd/applications/           # single Application for Alloy
manifests/databases/           # MySQL + Postgres
manifests/git-server/          # in-cluster git for Argo CD
scripts/setup.sh               # full bootstrap
scripts/create-grafana-secret.sh
scripts/sync-values.sh
scripts/publish-git.sh
```

## Verify

```bash
kubectl -n databases get pods
kubectl -n alloy get deploy,pods
kubectl -n argocd get application alloy-db-o11y
kubectl -n alloy logs deploy/alloy-db-o11y-shard-0 -c alloy --tail=50
```

In Grafana Cloud → **Database Observability** → confirm instances `mysql-1`, `mysql-2`,
`postgres-1`, and `postgres-2` show healthy telemetry (may take a few minutes).

Optional Argo CD UI:

```bash
kubectl -n argocd port-forward svc/argocd-server 8080:443
# user: admin
# pass: kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
```

## Notes

- Alloy image is `grafana/alloy:v1.17.0` (minimum for Database Observability).
- DB passwords and Cloud tokens are **not** committed; secrets are created by the setup scripts.
- Demo DB password for `db-o11y` is `dbo11ypass` (local minikube only).
