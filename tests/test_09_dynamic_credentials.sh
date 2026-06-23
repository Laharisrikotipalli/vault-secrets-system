#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/test_helpers.sh"

CREDS_RESPONSE=$(vault_curl GET "/v1/database/creds/app-role")

DB_USERNAME=$(echo "$CREDS_RESPONSE" | jq -r '.data.username // empty')
DB_PASSWORD=$(echo "$CREDS_RESPONSE" | jq -r '.data.password // empty')
LEASE_DURATION=$(echo "$CREDS_RESPONSE" | jq -r '.lease_duration // empty')

if [ -n "$DB_USERNAME" ] && [ -n "$DB_PASSWORD" ]; then
  pass "Dynamic database credentials generated successfully"
else
  fail "Failed to generate dynamic database credentials: $CREDS_RESPONSE"
fi

if [ "$LEASE_DURATION" = "3600" ]; then
  pass "lease_duration equals 3600 seconds (1 hour)"
else
  fail "lease_duration is '$LEASE_DURATION', expected 3600"
fi

kubectl delete pod vault-db-conn-test -n "$APP_NAMESPACE" --ignore-not-found=true 2>/dev/null

CONNECT_TEST=$(kubectl run vault-db-conn-test --rm -i --restart=Never \
  --image=postgres:16-alpine -n "$APP_NAMESPACE" -- \
  sh -c "PGPASSWORD='$DB_PASSWORD' psql -h postgres.default.svc.cluster.local -U '$DB_USERNAME' -d appdb -c 'SELECT 1;'" 2>&1 || true)

if echo "$CONNECT_TEST" | grep -q "1 row"; then
  pass "Dynamic credentials successfully authenticate against PostgreSQL"
else
  fail "Dynamic credentials failed to connect to PostgreSQL: $CONNECT_TEST"
fi

report