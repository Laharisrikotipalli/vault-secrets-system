# Architecture and Security Design

## 1. Trust Model

The system has exactly one trust anchor: the Kubernetes API server. Every other credential in the system is derived, short-lived, and scoped.

```
Kubernetes API Server (TokenReview)
        │
        ▼
Vault (validates Service Account JWTs)
        │
        ▼
Scoped Vault Token (policy-bound)
        │
        ▼
Static KV Secret  /  Dynamic DB Credential  /  Transit Operation
```

No component above the Vault token line ever holds a credential that outlives its lease or its pod.

## 2. High Availability Design

Vault runs as a 3-node StatefulSet using Integrated Storage (Raft). At any time, exactly one node holds the Raft leadership and serves all client requests directly; the other two replicate the write-ahead log and stand ready to win a new election if the leader becomes unreachable.

This was chosen over an external Consul backend for two reasons:

1. **Reduced operational surface.** There is no second distributed system to operate, upgrade, and secure.
2. **Tighter consistency guarantees.** Storage and consensus live in the same process, removing a class of split-brain failure modes that can occur when the storage backend and the HA coordination layer are separate systems.

The tradeoff is portability: Raft storage is Vault-specific, so this storage layer cannot be reused by other applications the way a shared Consul cluster could.

Quorum is 2 of 3. The cluster can lose exactly one node without losing write availability. Losing two nodes loses quorum and the cluster cannot accept writes until a node rejoins.

## 3. Initialization and Unsealing

Vault's storage backend is encrypted at rest with a master key. That master key is never written to disk in plaintext. On `vault operator init`, Vault generates the master key and immediately splits it into Shamir secret shares (3 shares, threshold 2 in this deployment). No single share — and no single operator holding one share — can unseal Vault alone.

This project performs manual unsealing for transparency: it is important to understand the mechanism before delegating it. In a real production environment this step would be automated via Cloud KMS auto-unseal (AWS KMS, GCP Cloud KMS, Azure Key Vault, or an HSM), which removes the operational burden of manually distributing and re-entering key shares every time a node restarts, while preserving the property that the master key is never persisted unencrypted.

## 4. Authentication: Kubernetes Auth Method

When a pod authenticates, the flow is:

1. The Vault Agent sidecar reads its own projected Service Account JWT from `/var/run/secrets/kubernetes.io/serviceaccount/token`.
2. It POSTs that JWT, plus the target Vault role name, to `/v1/auth/kubernetes/login`.
3. Vault sends a `TokenReview` request to the Kubernetes API server (using its own delegated `system:auth-delegator` credential) to verify the JWT is valid, unexpired, and matches the claimed Service Account and namespace.
4. If valid, Vault checks the role's `bound_service_account_names` and `bound_service_account_namespaces` against the JWT's claims.
5. On a match, Vault issues a client token scoped to the policies attached to that role.

The application itself never handles or sees a static secret to authenticate with — its identity is whatever Kubernetes already says it is.

## 5. Authorization: Least-Privilege Policy Design

Two policies are defined, and both deliberately avoid two anti-patterns that the verification contracts explicitly check for: wildcard capabilities (`"*"`) and root-level path grants (`path "*"`).

**`app-kv-read`** grants `read` and `list` only, scoped to `secret/data/app/*` and its metadata path. The application can read its own configuration; it cannot write, delete, or read any other application's secrets.

**`app-db-read`** grants `read` only, scoped to the single path `database/creds/app-role`. Reading this path is what triggers Vault to generate a new dynamic credential — there is no broader database administration capability granted.

The Vault role `app-role` binds these two policies to exactly one Kubernetes identity: the `app-sa` Service Account in the `default` namespace. An attacker who compromises the application pod and steals its JWT gains nothing beyond what `app-kv-read` and `app-db-read` already permit — they cannot pivot to other applications' secrets or to Vault's administrative functions.

## 6. Dynamic Secrets: Database Engine

Static database passwords are a liability because they are valid indefinitely until someone notices and rotates them. The Database Secrets Engine inverts this: every credential request creates a brand-new PostgreSQL role with a randomly generated username and password, governed by `creation_statements` that grant only `SELECT, INSERT, UPDATE, DELETE` on the application's schema — no `CREATE`, `DROP`, or superuser privileges.

The role enforces `default_ttl=1h` and `max_ttl=24h`. At the 1-hour mark, Vault automatically executes the corresponding revocation against PostgreSQL, dropping the role. If an attacker captures a leaked credential, their access window is bounded and shrinking from the moment it was issued, not from the moment someone notices the breach.

## 7. Encryption as a Service: Transit Engine

The Transit engine lets the application send plaintext to Vault and receive ciphertext back, without the application ever holding, generating, or storing the encryption key. Key management — rotation, versioning, access control — is centralized in Vault rather than scattered across application codebases. The named key `payment-key` is created with Vault's default key type; in a production deployment, periodic rotation (`vault write -f transit/keys/payment-key/rotate`) would be scheduled, and old key versions retained only as long as `min_decryption_version` policy allows.

## 8. Auditability

The file audit device is configured to block on write failure: if the audit log cannot be written, Vault refuses the underlying request entirely. This is a deliberate fail-closed design — there is no path where a sensitive operation succeeds without leaving a forensic trail. Every authentication attempt, secret read, and policy evaluation produces a structured JSON log entry suitable for ingestion into a SIEM in a production environment.

## 9. Secret Delivery: Vault Agent Injector

The Injector is a Kubernetes Mutating Admission Webhook. It intercepts pod creation for any pod carrying `vault.hashicorp.com/agent-inject: "true"` and rewrites the pod spec to add:

- An init container that authenticates and performs the first secret fetch before the main container is allowed to start (this is why a misconfigured role manifests as the pod hanging in `Init:0/1`)
- A long-running sidecar container that keeps secrets renewed/refreshed for the pod's lifetime
- A shared, memory-backed `emptyDir` volume mounted into both the sidecar and the application container at `/vault/secrets`

The application container's only contract with this entire system is: read a file from a known path. It links no Vault SDK, holds no Vault token, and would behave identically if the files were populated by any other mechanism — which is precisely the portability this pattern is designed to achieve.

## 10. Known Limitations of This Local Deployment

- **TLS is disabled** on the Vault listener for local-cluster simplicity. Production deployments must terminate TLS at the listener, typically provisioned via cert-manager with a private CA or a public one if Vault is externally reachable.
- **Manual Shamir unsealing** is used instead of Cloud KMS auto-unseal, for pedagogical clarity about the underlying mechanism.
- **Single-replica PostgreSQL** has no HA of its own; this is acceptable for a credential-generation backend in a demo environment but would need its own replication strategy in production.
- **No network policies** are defined to restrict pod-to-pod traffic; a production cluster should restrict which namespaces can reach the Vault service at the network layer in addition to the Vault auth layer.