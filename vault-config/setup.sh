#!/usr/bin/env bash
set -euo pipefail

NAMESPACE="vault"
APP_NAMESPACE="default"
CLUSTER_KEYS_FILE="/shared/cluster-keys.json"
SETUP_COMPLETE_FILE="/shared/setup-complete"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

log() {
  echo "[setup] $1"
}

wait_for_pod_ready() {
  local pod="$1"
  local ns="$2"
  local timeout="${3:-180}"
  local waited=0
  until kubectl get pod "$pod" -n "$ns" -o jsonpath='{.status.phase}' 2>/dev/null | grep -q "Running"; do
    if [ "$waited" -ge "$timeout" ]; then
      log "Timed out waiting for pod $pod"
      kubectl describe pod "$pod" -n "$ns" || true
      exit 1
    fi
    sleep 3
    waited=$((waited + 3))
  done
}

# Remove any stale completion marker from a previous run so the
# vault-setup-tests healthcheck can't see a leftover file and start early.
rm -f "$SETUP_COMPLETE_FILE"

helm repo add hashicorp https://helm.releases.hashicorp.com >/dev/null 2>&1 || true
helm repo update >/dev/null 2>&1

log "Installing Vault Helm chart"
helm upgrade --install vault hashicorp/vault \
  -f "$PROJECT_ROOT/vault-config/values.yaml" \
  --namespace "$NAMESPACE" \
  --create-namespace \
  --wait \
  --timeout 5m || true

log "Waiting for vault-0 pod to exist"
waited=0
until kubectl get pod vault-0 -n "$NAMESPACE" >/dev/null 2>&1; do
  if [ "$waited" -ge 120 ]; then
    log "vault-0 pod never appeared"
    exit 1
  fi
  sleep 3
  waited=$((waited + 3))
done

wait_for_pod_ready vault-0 "$NAMESPACE" 300

# ---------------------------------------------------------------
# "Running" phase only means the container started -- it does NOT mean
# the Vault server process inside has finished starting up and is
# actually answering on 8200. There's no k8s "Ready" condition to lean
# on either, since Vault's own readiness probe never passes until after
# init+unseal. In a nested dind/kind setup under load, that gap between
# "container started" and "Vault is actually answering requests" is
# exactly where a bare `vault operator init` call races and dies with
# "context deadline exceeded". So explicitly wait here until the API
# responds at all (any well-formed status JSON, sealed or not) before
# deciding whether init is needed.
# ---------------------------------------------------------------
log "Waiting for Vault API on vault-0 to start responding"
api_waited=0
api_timeout=180
while true; do
  kubectl exec -n "$NAMESPACE" vault-0 -- vault status -format=json >/tmp/vault_status_probe 2>/tmp/vault_status_probe.err
  probe_exit=$?
  # vault status exit codes: 0 = unsealed/active, 2 = sealed/standby (both
  # mean the API is reachable and answering with valid JSON). Only other
  # codes (1, or kubectl-level failures) mean it isn't actually up yet.
  if [ "$probe_exit" -eq 0 ] || [ "$probe_exit" -eq 2 ]; then
    break
  fi
  if [ "$api_waited" -ge "$api_timeout" ]; then
    log "Vault API on vault-0 never responded after ${api_timeout}s. Diagnostics:"
    cat /tmp/vault_status_probe.err || true
    kubectl logs -n "$NAMESPACE" vault-0 --tail=50 || true
    exit 1
  fi
  sleep 3
  api_waited=$((api_waited + 3))
done
log "Vault API is responding"

# ---------------------------------------------------------------
# Check if vault-0 is actually initialized (not just key file exists)
# The key file may be stale from a previous run with a different cluster.
# Always trust the live Vault status over the cached file.
# ---------------------------------------------------------------
VAULT_INITIALIZED=$(jq -r 'if .initialized == null then "false" else (.initialized|tostring) end' \
  /tmp/vault_status_probe 2>/dev/null || echo "false")

if [ "$VAULT_INITIALIZED" = "true" ]; then
  log "Vault is already initialized (live check passed). Loading existing keys."
  if [ ! -f "$CLUSTER_KEYS_FILE" ]; then
    log "ERROR: Vault says initialized but no key file found at $CLUSTER_KEYS_FILE. Cannot unseal."
    exit 1
  fi
else
  log "Vault is NOT initialized. Running init now (deleting stale key file if present)."
  rm -f "$CLUSTER_KEYS_FILE"

  # Retry init a few times: even with the API-reachability wait above,
  # a "context deadline exceeded" can still happen transiently (raft
  # bootstrap, disk I/O contention in nested dind). A single unguarded
  # attempt turns any transient blip into a hard failure of the whole
  # bootstrap. Only give up after repeated real failures.
  init_attempt=0
  init_max_attempts=5
  until kubectl exec -n "$NAMESPACE" vault-0 -- vault operator init \
    -key-shares=3 \
    -key-threshold=2 \
    -format=json > "$CLUSTER_KEYS_FILE" 2>/tmp/vault_init.err; do
    init_attempt=$((init_attempt + 1))
    log "vault operator init attempt $init_attempt/$init_max_attempts failed:"
    cat /tmp/vault_init.err || true
    rm -f "$CLUSTER_KEYS_FILE"
    if [ "$init_attempt" -ge "$init_max_attempts" ]; then
      log "vault operator init failed after $init_max_attempts attempts. Giving up."
      exit 1
    fi
    sleep 5
  done
  log "Vault initialized. Keys saved to $CLUSTER_KEYS_FILE"
fi

UNSEAL_KEY_1=$(jq -r '.unseal_keys_b64[0]' "$CLUSTER_KEYS_FILE")
UNSEAL_KEY_2=$(jq -r '.unseal_keys_b64[1]' "$CLUSTER_KEYS_FILE")
ROOT_TOKEN=$(jq -r '.root_token' "$CLUSTER_KEYS_FILE")

log "Waiting for vault-1 and vault-2 pods"
for i in 1 2; do
  waited=0
  until kubectl get pod "vault-$i" -n "$NAMESPACE" >/dev/null 2>&1; do
    if [ "$waited" -ge 120 ]; then
      log "vault-$i pod never appeared"
      exit 1
    fi
    sleep 3
    waited=$((waited + 3))
  done
  wait_for_pod_ready "vault-$i" "$NAMESPACE" 300
done

unseal_node() {
  local node="$1"
  local waited=0
  local timeout=120

  # Wait until vault API responds with valid JSON
  local status_json=""
  until [ -n "$status_json" ]; do
    status_json=$(kubectl exec -n "$NAMESPACE" "$node" -- vault status -format=json 2>/dev/null || true)
    if [ -n "$status_json" ] && echo "$status_json" | jq -e . >/dev/null 2>&1; then
      break
    fi
    status_json=""
    if [ "$waited" -ge "$timeout" ]; then
      log "Timed out waiting for $node API to respond"
      exit 1
    fi
    sleep 2
    waited=$((waited + 2))
  done

  # Wait until the node has actually joined raft (initialized becomes true)
  # before ever attempting to unseal it -- a fresh follower answers with
  # valid JSON almost immediately, but initialized only flips true once
  # retry_join has completed.
  local init_waited=0
  local initialized
  initialized=$(echo "$status_json" | jq -r 'if .initialized == null then "false" else (.initialized|tostring) end' 2>/dev/null)
  until [ "$initialized" = "true" ]; do
    if [ "$init_waited" -ge 120 ]; then
      log "$node never joined the raft cluster (initialized stayed false). Diagnostics:"
      kubectl exec -n "$NAMESPACE" "$node" -- vault status || true
      kubectl logs -n "$NAMESPACE" "$node" --tail=50 || true
      exit 1
    fi
    sleep 3
    init_waited=$((init_waited + 3))
    status_json=$(kubectl exec -n "$NAMESPACE" "$node" -- vault status -format=json 2>/dev/null || true)
    initialized=$(echo "$status_json" | jq -r 'if .initialized == null then "false" else (.initialized|tostring) end' 2>/dev/null)
  done

  local sealed
  sealed=$(echo "$status_json" | jq -r 'if .sealed == null then "true" else (.sealed | tostring) end' 2>/dev/null)
  [ -n "$sealed" ] || sealed="true"

  if [ "$sealed" != "true" ]; then
    log "$node is already unsealed"
    return 0
  fi

  # ---------------------------------------------------------------
  # FIXED: each unseal key submission is retried and its real error
  # output is printed instead of being swallowed by `|| true`. The
  # old code silently ignored kubectl exec failures here, which is
  # why a slow/flaky raft catch-up on a node could show up as a
  # confusing "still sealed, 0/2 progress" with no explanation.
  # ---------------------------------------------------------------
  log "Unsealing $node"
  local key
  for key in "$UNSEAL_KEY_1" "$UNSEAL_KEY_2"; do
    local attempt=0
    local max_attempts=5
    local ok=false
    until [ "$ok" = "true" ]; do
      attempt=$((attempt + 1))
      if kubectl exec -n "$NAMESPACE" "$node" -- vault operator unseal "$key" >/tmp/unseal_out_$$ 2>&1; then
        ok=true
      else
        log "unseal attempt $attempt/$max_attempts on $node failed:"
        cat /tmp/unseal_out_$$
        if [ "$attempt" -ge "$max_attempts" ]; then
          log "$node: giving up after $max_attempts failed unseal submissions"
          rm -f /tmp/unseal_out_$$
          exit 1
        fi
        sleep 3
      fi
    done
    rm -f /tmp/unseal_out_$$
  done

  # Confirm it unsealed
  waited=0
  while true; do
    status_json=$(kubectl exec -n "$NAMESPACE" "$node" -- vault status -format=json 2>/dev/null || true)
    sealed=$(echo "$status_json" | jq -r 'if .sealed == null then "true" else (.sealed | tostring) end' 2>/dev/null)
    [ -n "$sealed" ] || sealed="true"
    if [ "$sealed" = "false" ]; then
      break
    fi
    if [ "$waited" -ge 60 ]; then
      log "$node still sealed after unseal attempt. Diagnostics:"
      kubectl exec -n "$NAMESPACE" "$node" -- vault status || true
      exit 1
    fi
    sleep 3
    waited=$((waited + 3))
  done
  log "$node confirmed unsealed"
}

for i in 0 1 2; do
  unseal_node "vault-$i"
done

log "Waiting for Raft cluster to stabilize"
sleep 10

log "Verifying vault-0 is unsealed before proceeding"
waited=0
until [ "$(kubectl exec -n "$NAMESPACE" vault-0 -- vault status -format=json 2>/dev/null | jq -r '.sealed')" = "false" ]; do
  if [ "$waited" -ge 60 ]; then
    log "vault-0 unexpectedly sealed before configuration step."
    kubectl exec -n "$NAMESPACE" vault-0 -- vault status || true
    exit 1
  fi
  sleep 3
  waited=$((waited + 3))
done

log "Verifying Raft peer list"
kubectl exec -n "$NAMESPACE" vault-0 -- sh -c "VAULT_TOKEN=$ROOT_TOKEN vault operator raft list-peers -format=json" || true

run_vault() {
  kubectl exec -n "$NAMESPACE" vault-0 -- sh -c "VAULT_TOKEN=$ROOT_TOKEN vault $*"
}

log "Enabling Kubernetes auth method"
run_vault "auth list -format=json" | grep -q '"kubernetes/"' || run_vault "auth enable kubernetes"

log "Configuring Kubernetes auth trust relationship"
kubectl exec -n "$NAMESPACE" vault-0 -- sh -c \
  "VAULT_TOKEN=$ROOT_TOKEN vault write auth/kubernetes/config kubernetes_host=\"https://\$KUBERNETES_SERVICE_HOST:\$KUBERNETES_SERVICE_PORT\""

log "Copying policy files into vault-0"
kubectl cp "$PROJECT_ROOT/vault-config/policies/kv-read.hcl" "$NAMESPACE/vault-0:/tmp/kv-read.hcl"
kubectl cp "$PROJECT_ROOT/vault-config/policies/db-dynamic.hcl" "$NAMESPACE/vault-0:/tmp/db-dynamic.hcl"

log "Writing Vault policies"
run_vault "policy write app-kv-read /tmp/kv-read.hcl"
run_vault "policy write app-db-read /tmp/db-dynamic.hcl"

log "Creating Kubernetes auth role binding policies to app-sa"
run_vault "write auth/kubernetes/role/app-role bound_service_account_names=app-sa bound_service_account_namespaces=$APP_NAMESPACE policies=app-kv-read,app-db-read ttl=1h"

log "Enabling KV v2 secrets engine"
run_vault "secrets list -format=json" | grep -q '"secret/"' || run_vault "secrets enable -path=secret -version=2 kv"

log "Seeding static application secret"
run_vault "kv put secret/app/config api_key=abc-123-xyz feature_flag=enabled"

log "Enabling Database secrets engine"
run_vault "secrets list -format=json" | grep -q '"database/"' || run_vault "secrets enable database"

log "Copying database connection config into vault-0"
kubectl cp "$PROJECT_ROOT/vault-config/db-connection.json" "$NAMESPACE/vault-0:/tmp/db-connection.json"

log "Configuring Vault connection to PostgreSQL"
run_vault "write database/config/postgresql @/tmp/db-connection.json"

log "Copying database role definition into vault-0"
kubectl cp "$PROJECT_ROOT/vault-config/db-role.json" "$NAMESPACE/vault-0:/tmp/db-role.json"

log "Creating database role with 1h TTL"
run_vault "write database/roles/app-role @/tmp/db-role.json"

log "Enabling file audit device"
run_vault "audit list -format=json" | grep -q '"file/"' || run_vault "audit enable file file_path=/vault/audit/vault-audit.log"

log "Enabling Transit secrets engine"
run_vault "secrets list -format=json" | grep -q '"transit/"' || run_vault "secrets enable transit"

log "Creating Transit encryption key"
run_vault "write -f transit/keys/payment-key"

log "Vault configuration complete"
log "Root token and unseal keys stored at $CLUSTER_KEYS_FILE"

touch "$SETUP_COMPLETE_FILE"
log "Setup complete marker written to $SETUP_COMPLETE_FILE"