# Vault Secrets Management on Kubernetes

A production-grade secrets management system using HashiCorp Vault on Kubernetes. No hardcoded passwords anywhere — the app gets all its credentials from Vault at runtime.

Runs fully locally with one command.

## What it does

- Deploys a 3-node Vault cluster with high availability (Raft storage)
- App authenticates to Vault using its Kubernetes identity — no static tokens
- Vault generates fresh database credentials every hour, then expires them
- Secrets are delivered to the app as files — no code changes needed
- Every secret access is logged for audit
- Data can be encrypted and decrypted through Vault's Transit engine

## How it works

```mermaid
flowchart TB
    subgraph K8sCluster["Kubernetes Cluster (Kind)"]
        subgraph VaultNS["vault namespace"]
            Vault0["vault-0 (Leader)"]
            Vault1["vault-1 (Follower)"]
            Vault2["vault-2 (Follower)"]
            Injector["Vault Agent Injector"]
            Vault0 <-->|Raft| Vault1
            Vault0 <-->|Raft| Vault2
            Vault1 <-->|Raft| Vault2
        end

        subgraph AppNS["default namespace"]
            App["app-container"]
            Agent["vault-agent sidecar"]
            Secrets["/vault/secrets/"]
            Agent -->|writes| Secrets
            App -->|reads| Secrets
        end

        APIServer["K8s API Server"]
        Postgres["PostgreSQL"]

        Agent -->|1. sends JWT| Vault0
        Vault0 -->|2. verifies JWT| APIServer
        Vault0 -->|3. creates DB user| Postgres
        Injector -.->|injects sidecar into pod| App
    end
```

The app has a Kubernetes Service Account. The Vault Agent sidecar uses that to log into Vault, fetches the secrets, and writes them to `/vault/secrets/` before the app starts. The app reads a file — it never talks to Vault directly.

## Project structure

```
docker-compose.yml
.env.example
Dockerfile
README.md
ARCHITECTURE.md
k8s-manifests/
  rbac.yaml
  postgres.yaml
  app-deployment.yaml
vault-config/
  values.yaml
  kind-config.yaml
  policies/
    kv-read.hcl
    db-dynamic.hcl
  setup.sh
  db-role.json
  db-connection.json
scripts/
  bootstrap.sh
src/
  app.py
  requirements.txt
tests/
  run-all-tests.sh
  test_01_ha_statefulset.sh
  test_02_init_unseal.sh
  test_03_raft_consensus.sh
  test_04_k8s_auth.sh
  test_05_policies.sh
  test_06_role_binding.sh
  test_07_kv_engine.sh
  test_08_database_connection.sh
  test_09_dynamic_credentials.sh
  test_10_injector_annotations.sh
  test_11_secret_consumption.sh
  test_12_audit_logging.sh
  test_13_transit_engine.sh
```

## Requirements

- Docker Desktop with at least 6 GB memory and privileged container support
- Works on Linux, macOS, and Windows (WSL2)

## Setup

```bash
cp .env.example .env
docker compose up -d
```

Watch the setup:

```bash
docker compose logs -f vault-setup
```

Wait for `[bootstrap] Bootstrap complete`.

## Run the tests

```bash
docker compose exec vault-setup /tests/run-all-tests.sh
```

All 35 tests across 13 suites should pass.

## Teardown

```bash
docker compose down -v
```

## Troubleshooting

**App pod stuck in `Init:0/1`**
The sidecar is waiting on Vault. Check its logs:
```bash
kubectl logs <pod-name> -c vault-agent-init -n default
```
Usually a Service Account mismatch or Vault not ready yet.

**Vault pods stuck in Pending**
If you are on a single-node cluster, the default pod anti-affinity blocks scheduling. The `values.yaml` already sets `affinity: ""` to fix this — make sure you are using the latest version.

**`docker compose up` fails on image download**
Network issue inside the Docker-in-Docker layer. Run `docker compose down -v` and try again. Also check Docker Desktop has enough memory (6 GB minimum).

**Vault sealed after restart**
The `bootstrap.sh` deletes and recreates the Kind cluster on every `docker compose up` to avoid stale state. Always run `docker compose down -v` before `up`.

**Dynamic credentials fail to connect to Postgres**
Check Postgres was fully ready before Vault tried to connect. The bootstrap waits for `pod/postgres-0 condition met` — if that did not appear, run again.

## Why these tools

| Tool | Reason |
|---|---|
| HashiCorp Vault | Industry-standard secrets manager with dynamic credentials, encryption, and audit logging built in |
| Kubernetes + Kind | Kind runs a real multi-node cluster locally inside Docker — no cloud needed |
| Helm | Official Vault Helm chart handles the HA StatefulSet, RBAC, and webhook setup |
| Raft storage | Built into Vault — no external Consul cluster needed |
| PostgreSQL | Shows dynamic credential generation — Vault creates a unique DB user per request |
| Vault Agent Injector | Delivers secrets to pods as files with zero changes to app code |
| Python | Simple app that reads from `/vault/secrets/` — shows the pattern works end to end |

## What is simplified for local use

- TLS is off on Vault's listener — fine locally, needs real certs in production
- Unsealing uses Shamir shares manually — production would use cloud KMS auto-unseal
- PostgreSQL runs as a single replica
- No Kubernetes network policies

See `ARCHITECTURE.md` for the full security design.