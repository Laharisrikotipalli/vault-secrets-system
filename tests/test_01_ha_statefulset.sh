#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/test_helpers.sh"

REPLICAS=$(kubectl get statefulset vault -n "$NAMESPACE" -o jsonpath='{.spec.replicas}' 2>/dev/null || echo "0")
if [ "$REPLICAS" = "3" ]; then
  pass "StatefulSet vault has replicas: 3"
else
  fail "StatefulSet vault replicas is '$REPLICAS', expected 3"
fi

VALUES_FILE="/workspace/vault-config/values.yaml"

HA_ENABLED=$(grep -A1 "ha:" "$VALUES_FILE" | grep "enabled:" | head -1 | awk '{print $2}')
RAFT_ENABLED=$(grep -A1 "raft:" "$VALUES_FILE" | grep "enabled:" | head -1 | awk '{print $2}')
DATASTORAGE_ENABLED=$(grep -A1 "dataStorage:" "$VALUES_FILE" | grep "enabled:" | head -1 | awk '{print $2}')

if [ "$HA_ENABLED" = "true" ]; then
  pass "server.ha.enabled=true present in values.yaml"
else
  fail "server.ha.enabled=true not found in values.yaml"
fi

if [ "$RAFT_ENABLED" = "true" ]; then
  pass "server.ha.raft.enabled=true present in values.yaml"
else
  fail "server.ha.raft.enabled=true not found in values.yaml"
fi

if [ "$DATASTORAGE_ENABLED" = "true" ]; then
  pass "server.dataStorage.enabled=true present in values.yaml"
else
  fail "server.dataStorage.enabled=true not found in values.yaml"
fi

report
