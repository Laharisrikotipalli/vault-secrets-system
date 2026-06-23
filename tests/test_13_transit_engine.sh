#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/test_helpers.sh"

PLAINTEXT="hello-vault-transit-test"
B64_PLAINTEXT=$(echo -n "$PLAINTEXT" | base64)

ENCRYPT_RESPONSE=$(vault_curl POST "/v1/transit/encrypt/payment-key" "{\"plaintext\": \"$B64_PLAINTEXT\"}")
CIPHERTEXT=$(echo "$ENCRYPT_RESPONSE" | jq -r '.data.ciphertext // empty')

if echo "$CIPHERTEXT" | grep -q "^vault:v1:"; then
  pass "Transit encrypt returned ciphertext in vault:v1: format"
else
  fail "Transit encrypt did not return expected ciphertext format: $ENCRYPT_RESPONSE"
fi

DECRYPT_RESPONSE=$(vault_curl POST "/v1/transit/decrypt/payment-key" "{\"ciphertext\": \"$CIPHERTEXT\"}")
B64_DECRYPTED=$(echo "$DECRYPT_RESPONSE" | jq -r '.data.plaintext // empty')
DECRYPTED=$(echo "$B64_DECRYPTED" | base64 -d)

if [ "$DECRYPTED" = "$PLAINTEXT" ]; then
  pass "Transit decrypt returned original plaintext exactly"
else
  fail "Decrypted value '$DECRYPTED' does not match original plaintext '$PLAINTEXT'"
fi

report
