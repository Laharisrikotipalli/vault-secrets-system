#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/test_helpers.sh"

AUDIT_LIST=$(vault_exec "audit list -format=json")
FILE_AUDIT_ENABLED=$(echo "$AUDIT_LIST" | jq -r 'has("file/")')

if [ "$FILE_AUDIT_ENABLED" = "true" ]; then
  pass "file/ audit device is enabled"
else
  fail "file/ audit device not found in audit list"
fi

RAFT_PEERS=$(vault_exec "operator raft list-peers -format=json")
LEADER_NODE=$(echo "$RAFT_PEERS" | jq -r '.data.config.servers[] | select(.leader==true) | .node_id' 2>/dev/null)

if [ -z "$LEADER_NODE" ]; then
  fail "Could not determine current Raft leader from raft list-peers output"
  LEADER_NODE="vault-0"  # fall back so the rest of the script can still run
else
  pass "Detected current Raft leader: $LEADER_NODE"
fi
# ----------------------------------------------------------------------------

LOG_SIZE_BEFORE=$(kubectl exec -n "$NAMESPACE" "$LEADER_NODE" -- sh -c "wc -l < /vault/audit/vault-audit.log 2>/dev/null || echo 0")

vault_exec "kv get secret/app/config" >/dev/null

sleep 2

LOG_SIZE_AFTER=$(kubectl exec -n "$NAMESPACE" "$LEADER_NODE" -- sh -c "wc -l < /vault/audit/vault-audit.log 2>/dev/null || echo 0")

if [ "$LOG_SIZE_AFTER" -gt "$LOG_SIZE_BEFORE" ]; then
  pass "New audit log entry written after Vault API action"
else
  fail "No new audit log entry detected (before=$LOG_SIZE_BEFORE after=$LOG_SIZE_AFTER)"
fi

LAST_LINE=$(kubectl exec -n "$NAMESPACE" "$LEADER_NODE" -- sh -c "tail -n 1 /vault/audit/vault-audit.log")

if echo "$LAST_LINE" | jq -e . >/dev/null 2>&1; then
  pass "Audit log entry is valid JSON"
else
  fail "Audit log entry is not valid JSON: $LAST_LINE"
fi

report