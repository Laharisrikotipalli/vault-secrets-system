#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/test_helpers.sh"

KV_POLICY=$(vault_exec "policy read app-kv-read")
DB_POLICY=$(vault_exec "policy read app-db-read")

if echo "$KV_POLICY" | grep -q 'path "secret/data/app'; then
  pass "app-kv-read policy restricts to secret/data/app/* path"
else
  fail "app-kv-read policy does not restrict to expected KV path"
fi

if echo "$KV_POLICY" | grep -qE 'capabilities\s*=\s*\["(read|list)"(,\s*"(read|list)")*\]'; then
  pass "app-kv-read policy capabilities limited to read/list"
else
  fail "app-kv-read policy capabilities not limited to read/list"
fi

if echo "$KV_POLICY" | grep -qE 'capabilities\s*=\s*\[.*"\*".*\]' || echo "$KV_POLICY" | grep -qE 'path\s*"\*"'; then
  fail "app-kv-read policy contains wildcard capability or root path grant"
else
  pass "app-kv-read policy contains no wildcard capabilities or root path grants"
fi

if echo "$DB_POLICY" | grep -q 'path "database/creds/app-role"'; then
  pass "app-db-read policy restricts to database/creds/app-role path"
else
  fail "app-db-read policy does not restrict to expected database path"
fi

if echo "$DB_POLICY" | grep -qE 'capabilities\s*=\s*\["read"\]'; then
  pass "app-db-read policy capabilities limited to read"
else
  fail "app-db-read policy capabilities not limited to read"
fi

if echo "$DB_POLICY" | grep -qE 'capabilities\s*=\s*\[.*"\*".*\]' || echo "$DB_POLICY" | grep -qE 'path\s*"\*"'; then
  fail "app-db-read policy contains wildcard capability or root path grant"
else
  pass "app-db-read policy contains no wildcard capabilities or root path grants"
fi

report
