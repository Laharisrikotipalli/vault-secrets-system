#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/test_helpers.sh"

PEERS=$(vault_exec "operator raft list-peers -format=json")
NODE_COUNT=$(echo "$PEERS" | jq -r '.data.config.servers | length')

if [ "$NODE_COUNT" = "3" ]; then
  pass "Raft cluster has exactly 3 nodes"
else
  fail "Raft cluster has $NODE_COUNT nodes, expected 3"
fi

LEADER_COUNT=$(echo "$PEERS" | jq -r '[.data.config.servers[] | select(.leader == true)] | length')
FOLLOWER_COUNT=$(echo "$PEERS" | jq -r '[.data.config.servers[] | select(.leader == false)] | length')

if [ "$LEADER_COUNT" = "1" ]; then
  pass "Exactly one Raft leader elected"
else
  fail "Found $LEADER_COUNT leaders, expected 1"
fi

if [ "$FOLLOWER_COUNT" = "2" ]; then
  pass "Exactly two Raft followers present"
else
  fail "Found $FOLLOWER_COUNT followers, expected 2"
fi

report
