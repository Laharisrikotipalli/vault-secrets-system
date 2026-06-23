#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/test_helpers.sh"

ANNOTATIONS=$(kubectl get deployment target-app -n "$APP_NAMESPACE" -o jsonpath='{.spec.template.metadata.annotations}')

if echo "$ANNOTATIONS" | grep -q '"vault.hashicorp.com/agent-inject":"true"'; then
  pass "Deployment has vault.hashicorp.com/agent-inject: true annotation"
else
  fail "Deployment missing vault.hashicorp.com/agent-inject annotation"
fi

if echo "$ANNOTATIONS" | grep -q '"vault.hashicorp.com/role":"app-role"'; then
  pass "Deployment specifies a valid Vault role (app-role)"
else
  fail "Deployment missing or incorrect vault.hashicorp.com/role annotation"
fi

if echo "$ANNOTATIONS" | grep -q "agent-inject-template-config.txt"; then
  pass "Deployment includes KV secret template annotation"
else
  fail "Deployment missing KV secret template annotation"
fi

if echo "$ANNOTATIONS" | grep -q "agent-inject-template-database-config.txt"; then
  pass "Deployment includes Database secret template annotation"
else
  fail "Deployment missing Database secret template annotation"
fi

report
