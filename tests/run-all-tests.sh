#!/usr/bin/env bash
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

export KUBECONFIG="${KUBECONFIG:-/shared/kubeconfig}"
CLUSTER_KEYS_FILE="${CLUSTER_KEYS_FILE:-/shared/cluster-keys.json}"
NAMESPACE="vault"

# --- Pre-flight: re-unseal any node that resealed since bootstrap -------
# Shamir unseal state is in-memory only. If a vault-N pod restarts for any
# reason (OOM, eviction, node hiccup) any time between bootstrap.sh
# finishing and this script actually being run -- which can be an
# arbitrary gap if tests are invoked manually via `docker compose exec`
# -- that pod comes back up sealed and every API-touching test fails with
# a 503. Re-check and re-unseal every node here, every time, so the tests
# never depend on how long the containers have been sitting idle.
echo "[preflight] Verifying kubectl can reach the API server"
if ! kubectl get nodes >/tmp/preflight-nodes.log 2>&1; then
  echo "[preflight] FATAL: kubectl cannot reach the API server. Raw error:"
  cat /tmp/preflight-nodes.log
  exit 1
fi

if [ ! -f "$CLUSTER_KEYS_FILE" ]; then
  echo "[preflight] FATAL: cluster keys file not found at $CLUSTER_KEYS_FILE"
  exit 1
fi
UNSEAL_KEY_1=$(jq -r '.unseal_keys_b64[0]' "$CLUSTER_KEYS_FILE")
UNSEAL_KEY_2=$(jq -r '.unseal_keys_b64[1]' "$CLUSTER_KEYS_FILE")

echo "[preflight] Checking seal status of vault-0, vault-1, vault-2"
for node in vault-0 vault-1 vault-2; do
  waited=0
  while true; do
    status_json=$(kubectl exec -n "$NAMESPACE" "$node" -- vault status -format=json 2>/tmp/preflight-"$node".log)
    exec_rc=$?
    if [ "$exec_rc" -ne 0 ]; then
      echo "[preflight] $node: kubectl exec failed (exit $exec_rc). Raw error:"
      cat /tmp/preflight-"$node".log
      sealed="unknown"
    else
      # FIXED: the previous `.sealed // "true"` jq expression treats BOTH
      # null and false as falsy, so a genuinely healthy "sealed": false
      # response was being silently rewritten to the string "true" --
      # making the script believe an already-unsealed node was sealed,
      # forever, no matter how many times the real status came back
      # healthy. This is an explicit null-check instead of the `//`
      # shorthand, so a real `false` is preserved as `false`.
      sealed=$(echo "$status_json" | jq -r 'if .sealed == null then "true" else (.sealed|tostring) end' 2>/dev/null || echo "unknown")
    fi

    if [ "$sealed" = "false" ]; then
      echo "[preflight] $node is unsealed"
      break
    fi

    echo "[preflight] $node is $sealed, attempting unseal..."
    kubectl exec -n "$NAMESPACE" "$node" -- vault operator unseal "$UNSEAL_KEY_1" || true
    kubectl exec -n "$NAMESPACE" "$node" -- vault operator unseal "$UNSEAL_KEY_2" || true
    waited=$((waited + 3))
    if [ "$waited" -ge 90 ]; then
      echo "[preflight] $node still not confirmed unsealed after 90s, continuing anyway"
      break
    fi
    sleep 3
  done
done
echo "[preflight] Done"
# --------------------------------------------------------------------------

FAILED_SUITES=()
PASSED_SUITES=()

for test_script in "$SCRIPT_DIR"/test_*.sh; do
  echo ""
  echo "============================================"
  echo "Running $(basename "$test_script")"
  echo "============================================"
  bash "$test_script"
  RESULT=$?
  if [ "$RESULT" -ne 0 ]; then
    FAILED_SUITES+=("$(basename "$test_script")")
  else
    PASSED_SUITES+=("$(basename "$test_script")")
  fi
done

echo ""
echo "============================================"
echo "FINAL SUMMARY"
echo "============================================"
echo "Passed: ${#PASSED_SUITES[@]}"
echo "Failed: ${#FAILED_SUITES[@]}"

if [ "${#FAILED_SUITES[@]}" -eq 0 ]; then
  echo "All test suites passed."
  exit 0
else
  echo ""
  echo "Failed suites:"
  for suite in "${FAILED_SUITES[@]}"; do
    echo "  - $suite"
  done
  exit 1
fi