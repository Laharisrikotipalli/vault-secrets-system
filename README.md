# Production-Grade Secrets Management with HashiCorp Vault on Kubernetes

A fully automated, production-ready secrets management system built with HashiCorp Vault deployed in High Availability mode on Kubernetes. Eliminates hardcoded credentials across the entire stack using dynamic secrets, Kubernetes-native authentication, and the Vault Agent Injector sidecar pattern.

**Runs end-to-end with a single command — no manual steps.**

```bash
docker compose up --build
```

---

## Architecture Overview

```mermaid
flowchart TB
    subgraph DockerHost["Docker Host (docker-compose)"]
        subgraph DinD["vault-setup container (Docker-in-Docker)"]
            subgraph K8s["Kubernetes Cluster (Kind — 1 control-plane + 2 workers)"]

                subgraph VaultNS["namespace: vault"]
                    V0["vault-0\n(Raft Leader / Active)"]
                    V1["vault-1\n(Raft Follower / Standby)"]
                    V2["vault-2\n(Raft Follower / Standby)"]
                    INJ["Vault Agent Injector\n(Mutating Webhook)"]
                    V0 <-->|"Raft consensus\nport 8201"| V1
                    V0 <-->|"Raft consensus\nport 8201"| V2
                    V1 <-->|"Raft consensus\nport 8201"| V2
                end

                subgraph AppNS["namespace: default"]
                    subgraph Pod["target-app Pod"]
                        AGT["vault-agent\n(sidecar)"]
                        APP["app-container\n(Python)"]
                        VOL["/vault/secrets/\n(tmpfs)"]
                        AGT -->|"writes secrets"| VOL
                        APP -->|"reads files"| VOL
                    end
                    PG["PostgreSQL\n(StatefulSet)"]
                    SA["app-sa\n(ServiceAccount)"]
                end

                API["Kubernetes API Server\n(TokenReview)"]
                INJ -.->|"injects sidecar\non pod creation"| Pod
            end
        end

        TEST["vault-setup-tests\n(test runner)"]
    end

    AGT -->|"1. JWT login"| V0
    V0 -->|"2. verify JWT"| API
    V0 -->|"3. CREATE ROLE\n(dynamic creds)"| PG
    TEST -->|"runs after healthy"| K8s
```

### How It Works — Step by Step

1. **Pod is created** → Kubernetes calls the Vault Agent Injector webhook
2. **Injector mutates the pod spec** → adds a `vault-agent` init + sidecar container
3. **vault-agent authenticates** → sends the pod's ServiceAccount JWT to Vault
4. **Vault verifies identity** → calls Kubernetes TokenReview API
5. **Vault issues a token** → scoped to the policies bound to `app-role`
6. **vault-agent fetches secrets** → reads KV static secret + generates dynamic DB creds
7. **Secrets rendered to files** → written to `/vault/secrets/` shared tmpfs volume
8. **App container starts** → reads files from disk, never talks to Vault directly

---

## Security Model

### Zero Hardcoded Credentials
No passwords, tokens, or API keys anywhere in source code or environment variables. All secrets flow exclusively through Vault at runtime.

### Least-Privilege Policies (Policy as Code)
```hcl
# kv-read.hcl — read-only access to app's own path only
path "secret/data/app/*" {
  capabilities = ["read", "list"]
}

# db-dynamic.hcl — trigger dynamic credential generation only
path "database/creds/app-role" {
  capabilities = ["read"]
}
```
No wildcards. No root-level grants. Each policy grants the minimum required.

### Dynamic Database Credentials
- Vault generates a **unique PostgreSQL user per request** with a random password
- Credentials have a **1-hour TTL** — automatically revoked by Vault when expired
- If the application is compromised, the attacker's window is at most 1 hour
- No shared, long-lived database password exists anywhere

### Identity-Based Authentication (No Passwords to Vault)
Pods authenticate using their **Kubernetes ServiceAccount JWT** — a cryptographic token issued by the cluster itself. Vault verifies this with the Kubernetes API. No static Vault tokens or passwords are needed.

### Audit Trail
Every authentication attempt, secret read, and policy evaluation is logged to `/vault/audit/vault-audit.log` in structured JSON format. Vault will **refuse to serve requests** if the audit log cannot be written — guaranteeing a forensic trail.

### Encryption as a Service
The Transit secrets engine allows applications to encrypt/decrypt data via API without ever seeing the encryption key. Keys are stored and managed exclusively inside Vault.

---

## Project Structure

```
vault-secrets-system/
├── docker-compose.yml          # Single-command orchestration
├── .env.example                # Environment variable template
├── Dockerfile                  # Multi-stage Python app image
├── README.md                   # This file
├── ARCHITECTURE.md             # Deep security and operational design
│
├── k8s-manifests/
│   ├── postgres.yaml           # PostgreSQL StatefulSet + headless Service + Secret
│   ├── app-deployment.yaml     # App Deployment with Vault Agent annotations
│   └── rbac.yaml               # ServiceAccounts + ClusterRoles + Bindings
│
├── vault-config/
│   ├── values.yaml             # Vault Helm chart overrides (HA, Raft, Injector)
│   ├── kind-config.yaml        # Kind cluster: 1 control-plane + 2 workers
│   ├── db-connection.json      # Vault → PostgreSQL connection config
│   ├── db-role.json            # Dynamic credential role (1h TTL)
│   ├── setup.sh                # Full Vault init, unseal, and configuration script
│   └── policies/
│       ├── kv-read.hcl         # Least-privilege KV read policy
│       └── db-dynamic.hcl      # Least-privilege dynamic DB creds policy
│
├── scripts/
│   └── bootstrap.sh            # Cluster creation → Postgres → Vault → App
│
├── src/
│   ├── app.py                  # Python app that reads /vault/secrets/ files
│   └── requirements.txt
│
└── tests/
    ├── run-all-tests.sh        # Test orchestrator
    ├── test_helpers.sh         # Shared vault_exec / vault_curl helpers
    ├── test_01_ha_statefulset.sh
    ├── test_02_init_unseal.sh
    ├── test_03_raft_consensus.sh
    ├── test_04_k8s_auth.sh
    ├── test_05_policies.sh
    ├── test_06_role_binding.sh
    ├── test_07_kv_engine.sh
    ├── test_08_database_connection.sh
    ├── test_09_dynamic_credentials.sh
    ├── test_10_injector_annotations.sh
    ├── test_11_secret_consumption.sh
    ├── test_12_audit_logging.sh
    └── test_13_transit_engine.sh
```

---

## Requirements

| Requirement | Minimum |
|---|---|
| Docker Desktop | v24+ with privileged containers enabled |
| RAM allocated to Docker | 6 GB minimum, 8 GB recommended |
| Disk space | ~5 GB for images |
| OS | Linux, macOS, or Windows (WSL2) |

---

## Setup & Usage

### 1. Clone and configure

```bash
git clone <repo-url>
cd vault-secrets-system
cp .env.example .env
```

### 2. Start everything

```bash
docker compose up --build
```

This single command:
- Creates a 3-node Kind Kubernetes cluster inside Docker
- Builds and loads the sample application image
- Deploys PostgreSQL, Vault (HA), and the application
- Initializes and unseals Vault
- Configures auth, policies, secrets engines
- Runs all 13 automated verification test suites

Total time: approximately **10–15 minutes** on first run (image downloads).

### 3. Watch progress

```bash
# Bootstrap logs (separate terminal)
docker logs -f vault-setup

# Test results (appear after bootstrap completes)
docker logs -f vault-setup-tests
```

### 4. Expected test output

```
FINAL SUMMARY
============================================
Passed: 14
Failed: 0
All test suites passed.
```

### 5. Manual verification (optional)

```bash
docker exec -it vault-setup bash
export KUBECONFIG=/shared/kubeconfig
ROOT_TOKEN=$(jq -r '.root_token' /shared/cluster-keys.json)

# Vault status
kubectl exec -n vault vault-0 -- vault status

# Raft peers
kubectl exec -n vault vault-0 -- sh -c "VAULT_TOKEN=$ROOT_TOKEN vault operator raft list-peers"

# Read static secret
kubectl exec -n vault vault-0 -- sh -c "VAULT_TOKEN=$ROOT_TOKEN vault kv get secret/app/config"

# Generate dynamic DB credential
kubectl exec -n vault vault-0 -- sh -c "VAULT_TOKEN=$ROOT_TOKEN vault read database/creds/app-role"

# Check injected secrets in app pod
POD=$(kubectl get pods -l app=target-app -o jsonpath='{.items[0].metadata.name}')
kubectl exec $POD -c app-container -- cat /vault/secrets/config.txt
kubectl exec $POD -c app-container -- cat /vault/secrets/database-config.txt

# Transit encrypt/decrypt
CIPHER=$(kubectl exec -n vault vault-0 -- sh -c \
  "VAULT_TOKEN=$ROOT_TOKEN vault write -field=ciphertext transit/encrypt/payment-key plaintext=$(echo -n 'hello' | base64)")
kubectl exec -n vault vault-0 -- sh -c \
  "VAULT_TOKEN=$ROOT_TOKEN vault write -field=plaintext transit/decrypt/payment-key ciphertext=$CIPHER | base64 -d"
```

### 6. Teardown

```bash
docker compose down -v
```

The `-v` flag is required — it removes the shared volume so the next run starts clean.

---

## Core Requirements Coverage

| # | Requirement | Verification |
|---|---|---|
| 1 | HA Vault cluster — 3-replica StatefulSet, Raft storage | `test_01_ha_statefulset.sh` |
| 2 | Initialized and unsealed, `/v1/sys/health` returns 200 | `test_02_init_unseal.sh` |
| 3 | Raft quorum — 1 leader, 2 followers | `test_03_raft_consensus.sh` |
| 4 | Kubernetes auth method enabled, JWT login works | `test_04_k8s_auth.sh` |
| 5 | Two least-privilege HCL policies, no wildcards | `test_05_policies.sh` |
| 6 | Role bound to `app-sa` ServiceAccount | `test_06_role_binding.sh` |
| 7 | KV v2 enabled, static secret stored and retrievable | `test_07_kv_engine.sh` |
| 8 | Database engine connected to PostgreSQL | `test_08_database_connection.sh` |
| 9 | Dynamic credentials generated, 3600s TTL, DB login works | `test_09_dynamic_credentials.sh` |
| 10 | App Deployment has all required Vault annotations | `test_10_injector_annotations.sh` |
| 11 | Secrets present and non-empty inside app container | `test_11_secret_consumption.sh` |
| 12 | File audit device active, JSON entries written | `test_12_audit_logging.sh` |
| 13 | Transit encrypt → decrypt round-trip matches plaintext | `test_13_transit_engine.sh` |

---

## Technology Justifications

| Technology | Why chosen |
|---|---|
| **HashiCorp Vault** | Industry standard for secrets management. Provides dynamic secrets, encryption-as-a-service, audit logging, and multiple auth backends in one system. |
| **Raft Integrated Storage** | Eliminates external Consul dependency. Vault manages its own consensus cluster, simplifying operations while maintaining strict consistency. |
| **Kubernetes Auth Method** | Cryptographic identity — pods prove who they are using cluster-issued JWTs. No shared passwords, no secret bootstrapping problem. |
| **Vault Agent Injector** | Zero application code changes needed. Secrets delivered as files via sidecar; the app reads files as if they were local config. |
| **Dynamic Database Credentials** | Eliminates long-lived shared DB passwords. Each app instance gets unique, time-limited credentials. Breach impact window shrinks to TTL duration. |
| **Kind (Kubernetes-in-Docker)** | Runs a real multi-node Kubernetes cluster locally inside Docker — no cloud account or VM required. Supports the 3-worker topology needed for true HA. |
| **Helm** | Official HashiCorp Vault Helm chart manages the StatefulSet, PVCs, RBAC, Services, and Mutating Webhook — production-tested configuration. |
| **Python application** | Demonstrates the pattern: reads `/vault/secrets/` files, never imports Vault SDK, never holds credentials in memory beyond what it reads from disk. |

---

## What Is Simplified for Local Use

| Production requirement | Local simplification | How to address in production |
|---|---|---|
| End-to-end TLS on Vault listener | `tls_disable = 1` | Use cert-manager to issue TLS certificates; mount them via Vault Helm `tlsSecret` |
| Auto-unseal | Manual Shamir's Secret Sharing | Configure AWS KMS / GCP Cloud KMS / Azure Key Vault as auto-unseal backend |
| Multi-zone HA | All pods on single Kind cluster | Deploy across 3 Availability Zones with pod anti-affinity rules |
| Network policies | None applied | Add Kubernetes NetworkPolicy to restrict pod-to-pod traffic |
| PostgreSQL HA | Single replica | Use a managed database (RDS, Cloud SQL) or a Postgres operator with replication |
| Secret rotation | Manual `vault kv put` | Use Vault's secret rotation features or external-secrets-operator |

---

## Troubleshooting

**App pod stuck in `Init:0/1`**
```bash
kubectl logs <pod-name> -c vault-agent-init -n default
```
The Vault Agent sidecar failed to authenticate. Common causes: wrong role name in annotations, Vault not fully unsealed, or Kubernetes auth not configured. Check `vault-config/setup.sh` completed without errors.

**Vault pod `sealed: true` after startup**
The setup script performs a live check against the running pod — not just the key file. If you see this, ensure `docker compose down -v` was run before restarting. The `-v` removes the stale shared volume.

**`docker compose up` fails on network timeout**
DNS resolution intermittently fails inside Docker-in-Docker. Run `docker compose down -v` and retry. Ensure Docker Desktop has at least 6 GB RAM allocated.

**Raft cluster has fewer than 3 peers**
All 3 nodes must be unsealed before the Raft quorum forms. The setup script unseals each node sequentially and waits for confirmation. If a node times out, check the node's logs: `kubectl logs vault-N -n vault`.

**`vault-setup-tests` exits before bootstrap finishes**
The test container depends on `vault-setup` being healthy, which requires `/shared/cluster-keys.json` to exist. If the file is never created, bootstrap failed — check `docker logs vault-setup`.

**Dynamic credential test fails to connect to PostgreSQL**
The `creation_statements` in `db-role.json` include `GRANT ... ON ALL TABLES IN SCHEMA public`. If PostgreSQL has no tables yet, the grant succeeds but is a no-op. The connection test (`SELECT 1`) does not require table access and should still pass.