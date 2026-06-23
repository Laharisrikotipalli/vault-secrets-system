#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/test_helpers.sh"

AUTH_LIST=$(vault_exec "auth list -format=json")
KUBE_ENABLED=$(echo "$AUTH_LIST" | jq -r 'has("kubernetes/")')

if [ "$KUBE_ENABLED" = "true" ]; then
  pass "kubernetes/ auth method is enabled"
else
  fail "kubernetes/ auth method not found in auth list"
fi

JWT=$(kubectl create token app-sa -n "$APP_NAMESPACE" --duration=10m)

LOGIN_RESPONSE=$(kubectl exec -n "$NAMESPACE" vault-0 -- sh -c \
  "wget -qO- --post-data='{\"jwt\":\"$JWT\",\"role\":\"app-role\"}' \
   --header='Content-Type: application/json' \
   'http://127.0.0.1:8200/v1/auth/kubernetes/login'")

CLIENT_TOKEN=$(echo "$LOGIN_RESPONSE" | jq -r '.auth.client_token // empty')

if [ -n "$CLIENT_TOKEN" ]; then
  pass "Kubernetes auth login succeeded and returned a client token"
else
  fail "Kubernetes auth login did not return a client token: $LOGIN_RESPONSE"
fi

report