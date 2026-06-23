#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/test_helpers.sh"

POD_NAME=$(kubectl get pods -n "$APP_NAMESPACE" -l app=target-app -o jsonpath='{.items[0].metadata.name}')

KV_OUTPUT=$(kubectl exec "$POD_NAME" -n "$APP_NAMESPACE" -c app-container -- cat /vault/secrets/config.txt 2>&1)
DB_OUTPUT=$(kubectl exec "$POD_NAME" -n "$APP_NAMESPACE" -c app-container -- cat /vault/secrets/database-config.txt 2>&1)

if echo "$KV_OUTPUT" | grep -q "API_KEY=" && ! echo "$KV_OUTPUT" | grep -q "API_KEY=$"; then
  pass "Static KV secret successfully injected and non-empty in app container"
else
  fail "Static KV secret missing or empty: $KV_OUTPUT"
fi

if echo "$DB_OUTPUT" | grep -q "POSTGRES_USER=" && ! echo "$DB_OUTPUT" | grep -q "POSTGRES_USER=$"; then
  pass "Dynamic database credentials successfully injected and non-empty in app container"
else
  fail "Dynamic database credentials missing or empty: $DB_OUTPUT"
fi

report
