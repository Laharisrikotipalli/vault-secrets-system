#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/test_helpers.sh"

ROLE_RESPONSE=$(vault_curl GET "/v1/auth/kubernetes/role/app-role")

BOUND_SA=$(echo "$ROLE_RESPONSE" | jq -r '.data.bound_service_account_names[0]')
POLICIES=$(echo "$ROLE_RESPONSE" | jq -r '.data.policies | sort | join(",")')

if [ "$BOUND_SA" = "app-sa" ]; then
  pass "app-role bound_service_account_names maps to app-sa"
else
  fail "app-role bound_service_account_names is '$BOUND_SA', expected app-sa"
fi

if echo "$POLICIES" | grep -q "app-db-read" && echo "$POLICIES" | grep -q "app-kv-read"; then
  pass "app-role policies array includes app-kv-read and app-db-read"
else
  fail "app-role policies array is '$POLICIES', expected app-kv-read and app-db-read"
fi

report
