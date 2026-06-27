#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/test_helpers.sh"

MOUNTS=$(vault_curl GET "/v1/sys/mounts")
KV_VERSION=$(echo "$MOUNTS" | jq -r '."secret/".options.version // empty')

if [ "$KV_VERSION" = "2" ]; then
  pass "secret/ KV engine is enabled with version 2"
else
  fail "secret/ KV engine version is '$KV_VERSION', expected 2"
fi

SECRET_DATA=$(vault_curl GET "/v1/secret/data/app/config")
API_KEY=$(echo "$SECRET_DATA" | jq -r '.data.data.api_key // empty')

if [ -n "$API_KEY" ]; then
  pass "Static secret retrieved successfully from secret/app/config"
else
  fail "Could not retrieve static secret from secret/app/config"
fi

report
