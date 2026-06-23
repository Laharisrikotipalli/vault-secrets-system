#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/test_helpers.sh"

DB_CONFIG=$(vault_curl GET "/v1/database/config/postgresql")
CONN_URL=$(echo "$DB_CONFIG" | jq -r '.data.connection_details.connection_url // empty')

if echo "$CONN_URL" | grep -q "postgres.default.svc.cluster.local"; then
  pass "Database connection URL points to internal Kubernetes service"
else
  fail "Database connection URL is '$CONN_URL', does not point to internal service"
fi

ROTATE_CHECK=$(kubectl exec -n "$NAMESPACE" vault-0 -- sh -c \
  "VAULT_TOKEN=$(get_root_token) vault read database/config/postgresql 2>&1" || true)

if echo "$ROTATE_CHECK" | grep -qi "error"; then
  fail "Vault could not read PostgreSQL connection config: $ROTATE_CHECK"
else
  pass "Vault successfully reads PostgreSQL connection configuration"
fi

report
