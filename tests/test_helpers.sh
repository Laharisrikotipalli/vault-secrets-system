#!/usr/bin/env bash

export KUBECONFIG="${KUBECONFIG:-/shared/kubeconfig}"
NAMESPACE="vault"
APP_NAMESPACE="default"
CLUSTER_KEYS_FILE="${CLUSTER_KEYS_FILE:-/shared/cluster-keys.json}"

PASS_COUNT=0
FAIL_COUNT=0

pass() { echo "PASS: $1"; PASS_COUNT=$((PASS_COUNT + 1)); }
fail() { echo "FAIL: $1"; FAIL_COUNT=$((FAIL_COUNT + 1)); }

get_root_token() { jq -r '.root_token' "$CLUSTER_KEYS_FILE"; }

vault_exec() {
  local token; token=$(get_root_token)
  kubectl exec -n "$NAMESPACE" vault-0 -- sh -c "VAULT_TOKEN=$token vault $*"
}

vault_curl() {
  local method="$1"
  local path="$2"
  local data="${3:-}"
  local token; token=$(get_root_token)
  if [ "$method" = "POST" ] && [ -n "$data" ]; then
    kubectl exec -n "$NAMESPACE" vault-0 -- sh -c \
      "wget -qO- --post-data='$data' --header='X-Vault-Token: $token' --header='Content-Type: application/json' 'http://127.0.0.1:8200$path'"
  else
    kubectl exec -n "$NAMESPACE" vault-0 -- sh -c \
      "wget -qO- --header='X-Vault-Token: $token' 'http://127.0.0.1:8200$path'"
  fi
}

report() {
  echo ""
  echo "============================================"
  echo "Results: $PASS_COUNT passed, $FAIL_COUNT failed"
  echo "============================================"
  [ "$FAIL_COUNT" -gt 0 ] && exit 1; exit 0
}