#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/test_helpers.sh"

STATUS=$(kubectl exec -n "$NAMESPACE" vault-0 -- vault status -format=json 2>/dev/null)

INITIALIZED=$(echo "$STATUS" | jq -r '.initialized')
SEALED=$(echo "$STATUS" | jq -r '.sealed')

if [ "$INITIALIZED" = "true" ]; then
  pass "Vault reports initialized: true"
else
  fail "Vault reports initialized: $INITIALIZED"
fi

if [ "$SEALED" = "false" ]; then
  pass "Vault reports sealed: false"
else
  fail "Vault reports sealed: $SEALED"
fi

HTTP_CODE=$(kubectl exec -n "$NAMESPACE" vault-0 -- sh -c \
  "wget -qS -O /dev/null 'http://127.0.0.1:8200/v1/sys/health?standbyok=true' 2>&1 | awk '/HTTP\//{print \$2}' | tail -1")

if [ "$HTTP_CODE" = "200" ]; then
  pass "/v1/sys/health returned 200 OK"
else
  fail "/v1/sys/health returned $HTTP_CODE"
fi

report