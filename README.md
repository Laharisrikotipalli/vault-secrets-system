# Production-Grade Secrets Management with HashiCorp Vault on Kubernetes

A fully automated, high-availability HashiCorp Vault deployment on Kubernetes implementing Integrated Storage (Raft), Kubernetes-native authentication, dynamic database credentials, encryption-as-a-service, and the Vault Agent Injector sidecar pattern.

One command brings up a local Kubernetes cluster, deploys a 3-node Vault HA cluster, initializes and unseals it, configures authentication and secrets engines, deploys PostgreSQL and a sample application, and verifies the entire system end-to-end.

## Why This Exists

Hardcoded credentials in source code, config files, and environment variables are one of the most common root causes of data breaches. This project replaces that pattern with an identity-based secrets management system: applications never see a long-lived password. Instead, they present a Kubernetes Service Account identity, and Vault hands back short-lived, scoped credentials that expire automatically.

## Architecture

```mermaid
flowchart TB
    subgraph K8sCluster["Kubernetes Cluster (Kind)"]
        subgraph SupportingInfra["Supporting Infrastructure"]
            APIServer["K8s API Server<br/>(TokenReview API)"]
            Postgres["PostgreSQL<br/>(StatefulSet, PVC)"]
        end

        subgraph VaultNS["vault namespace"]
            Vault0["vault-0<br/>(Raft Leader)"]
            Vault1["vault-1<br/>(Raft Follower)"]
            Vault2["vault-2<br/>(Raft Follower)"]
            Injector["Vault Agent Injector<br/>(Mutating Webhook)"]

            Vault0 <-->|Raft Consensus :8201| Vault1
            Vault0 <-->|Raft Consensus :8201| Vault2
            Vault1 <-->|Raft Consensus :8201| Vault2
        end

        subgraph AppNS["default namespace"]
            AppPod["target-app Pod"]
            Sidecar["Vault Agent Sidecar"]
            AppContainer["app-container"]
            SharedVol[("/vault/secrets<br/>tmpfs volume")]

            AppPod --> Sidecar
            AppPod --> AppContainer
            Sidecar -->|writes| SharedVol
            AppContainer -->|reads| SharedVol
        end

        Vault0 -->|"2. TokenReview JWT"| APIServer
        Sidecar -->|"1. Authenticate with SA JWT"| Vault0
        Vault0 -->|"3. CREATE ROLE (dynamic creds)"| Postgres
        Injector -.->|injects sidecar| AppPod
    end

    Client["Test Client / Operator"] -->|HTTP API + kubectl exec| Vault0
```

### Component Roles

| Component | Role |
|---|---|
| **Vault (3 replicas, Raft)** | Identity-based secrets store. One node is the active Raft leader; the other two are warm standbys ready to take over on failure. |
| **Integrated Storage (Raft)** | Eliminates the need for an external Consul/etcd backend. Data is replicated across all 3 nodes via the Raft consensus protocol. |
| **Vault Agent Injector** | A Kubernetes Mutating Admission Webhook. Watches for pod creation requests with `vault.hashicorp.com/agent-inject: "true"` annotations and injects a sidecar container that authenticates to Vault and renders secrets to a shared `emptyDir` (memory-backed) volume. |
| **Kubernetes Auth Method** | Lets pods authenticate using their own Service Account JWT — no static credentials are ever distributed to applications. |
| **KV v2 Engine** | Stores versioned static configuration (API keys, feature flags). |
| **Database Secrets Engine** | Generates short-lived, unique PostgreSQL credentials on demand, each with a 1-hour TTL, automatically revoked on expiry. |
| **Transit Engine** | Encryption-as-a-Service. Applications send plaintext to Vault and receive ciphertext; the encryption key itself never leaves Vault. |
| **File Audit Device** | Every request, response, and authentication attempt is logged as a structured JSON entry for forensic traceability. |

## Repository Structure

```
project-root/
├── docker-compose.yml          One-command orchestration entrypoint
├── .env.example                 Documented environment variable template
├── .dockerignore                 Excludes secrets and non-build files from image context
├── Dockerfile                   Multi-stage build for the sample application
├── README.md                    This file
├── ARCHITECTURE.md              Detailed security model and design rationale
├── k8s-manifests/
│   ├── postgres.yaml             PostgreSQL StatefulSet, PVC, Service, Secret
│   ├── app-deployment.yaml       Sample app Deployment with injector annotations
│   └── rbac.yaml                 ServiceAccounts and RBAC bindings
├── vault-config/
│   ├── values.yaml                Vault Helm chart HA/Raft overrides
│   ├── kind-config.yaml           Kind cluster topology
│   ├── db-connection.json         PostgreSQL connection config payload (avoids shell quoting)
│   ├── db-role.json               Dynamic database role definition payload
│   ├── policies/
│   │   ├── kv-read.hcl              Least-privilege KV read-only policy
│   │   └── db-dynamic.hcl           Least-privilege dynamic DB credential policy
│   └── setup.sh                   Initializes, unseals, and configures Vault
├── scripts/
│   └── bootstrap.sh               Creates the Kind cluster and drives the full deployment
├── src/
│   ├── app.py                     Sample application (reads injected secrets)
│   └── requirements.txt
└── tests/
    ├── test_helpers.sh
    ├── run-all-tests.sh           Master test runner
    └── test_01..13_*.sh          One script per core requirement
```

## Prerequisites

- Docker Engine with the ability to run privileged containers (Docker-in-Docker)
- Approximately 4 GB of free memory and 2 CPU cores for the local cluster
- Outbound network access to `helm.releases.hashicorp.com`, `dl.k8s.io`, and `kind.sigs.k8s.io`

## Setup Instructions

1. Copy the environment template and adjust values if needed:

   ```bash
   cp .env.example .env
   ```

2. Bring up the entire stack:

   ```bash
   docker compose up -d
   ```

   This single command will:
   - Start a Docker-in-Docker control container
   - Create a local Kind Kubernetes cluster
   - Build and load the sample application image
   - Deploy PostgreSQL with persistent storage
   - Install the Vault Helm chart in HA/Raft mode (3 replicas)
   - Initialize Vault, capture unseal keys and root token, and unseal all 3 nodes
   - Verify Raft leader election
   - Enable and configure the Kubernetes auth method, KV v2, Database, Transit, and Audit engines
   - Apply least-privilege policies and bind them to a Vault role
   - Deploy the sample application with Vault Agent Injector annotations

3. Watch progress:

   ```bash
   docker compose logs -f vault-setup
   ```

4. Run the full verification suite once setup reports completion:

   ```bash
   docker compose exec vault-setup-tests bash /workspace/tests/run-all-tests.sh
   ```

5. Tear down:

   ```bash
   docker compose down -v
   ```

## Technology Justifications

**Why Raft instead of Consul for storage?** Integrated Storage removes an entire external dependency. Fewer moving parts means fewer failure modes and a simpler operational surface, at the cost of being Vault-specific rather than a shared, general-purpose store.

**Why Kubernetes auth instead of AppRole or static tokens?** Kubernetes auth ties Vault identity directly to the platform's own identity primitive (the Service Account JWT). There is nothing to provision, rotate, or leak — the trust boundary is the Kubernetes API server itself, validated via TokenReview.

**Why dynamic database credentials instead of a shared application password?** A static password is a single point of compromise with no expiry. Dynamic credentials are unique per lease, automatically revoked at TTL expiry, and individually attributable in the audit log — a compromised application only grants an attacker a narrow, time-boxed window.

**Why the Agent Injector instead of an SDK in the application?** It keeps the application free of any Vault-specific code or dependency. The application's contract is "read this file," which is portable across languages and trivially testable.

**Why Kind for the local cluster?** Kind runs a full, conformant Kubernetes control plane inside Docker with no additional VM overhead, which matches well with a docker-compose-driven, single-command setup.

## Troubleshooting Guide

**Vault pods are `Running` but the application pod is stuck in `Init:0/1`.**
The Vault Agent Injector sidecar runs as an init container that must successfully authenticate and fetch secrets before the main container starts. Check sidecar logs:
```bash
kubectl logs <app-pod-name> -c vault-agent-init -n default
```
Common causes: the bound Service Account name/namespace doesn't match the Vault role, or the Kubernetes auth method isn't configured yet.

**Raft cluster never elects a leader.**
Confirm all 3 pods are unsealed (`vault status` on each) and that the StatefulSet's pods can resolve each other via the headless service (`vault-0.vault-internal`, etc.). Raft communicates over port 8201; if that port isn't reachable between pods, no quorum will form.

**`vault operator init` was already run and you've lost `cluster-keys.json`.**
There's no recovery path here by design — the unseal keys and root token are not retrievable after the fact. Destroy the StatefulSet's PVCs and reinitialize. This is exactly why production deployments use Cloud KMS auto-unseal rather than manual Shamir shares.

**Dynamic credential test fails to connect to PostgreSQL.**
Verify the `connection_url` in `database/config/postgresql` resolves inside the cluster (`postgres.default.svc.cluster.local`), and that the PostgreSQL pod's readiness probe is passing before Vault attempts the connection.

**Database role or connection config write fails with a parsing error.**
`setup.sh` copies `db-connection.json` and `db-role.json` into the `vault-0` pod and loads them with `vault write <path> @/tmp/<file>.json`, rather than passing `creation_statements` and the connection URL as inline `key=value` shell arguments. This is deliberate: the SQL in `creation_statements` mixes double and single quotes, and passing that through `kubectl exec -- sh -c "..."` would require three nested layers of shell escaping — a real source of silent breakage. The bare `@filename` argument (confirmed against Vault's own `kv-builder` source) reads the file's entire JSON contents as the request body, sidestepping shell quoting entirely. If you modify either JSON file, validate it with `python3 -m json.tool vault-config/db-role.json` before re-running setup.

**Audit log test finds no new entries.**
Audit logging is fail-closed — if the audit device can't write, Vault will refuse requests entirely. Check disk space on the `vault-audit` PVC and confirm the `file_path` matches what the test script reads.

## Security Posture Summary

- No long-lived application credentials exist anywhere in the system.
- Both HCL policies enforce least privilege: read/list only, scoped to specific paths, no wildcards.
- The Vault role strictly binds to a single named Service Account in a single namespace.
- All Vault API activity is captured by a file-based audit device in structured JSON.
- TLS is disabled on the internal listener only for local-cluster simplicity; `ARCHITECTURE.md` documents the production TLS posture via cert-manager.
- Manual Shamir unsealing is used here for pedagogical transparency; production guidance for Cloud KMS auto-unseal is included in `ARCHITECTURE.md`.
