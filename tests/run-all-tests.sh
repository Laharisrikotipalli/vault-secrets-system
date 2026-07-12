#!/usr/bin/env bash
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

FAILED_SUITES=()
PASSED_SUITES=()

for test_script in "$SCRIPT_DIR"/test_*.sh; do
  echo ""
  echo "============================================"
  echo "Running $(basename "$test_script")"
  echo "============================================"
  bash "$test_script"
  RESULT=$?
  if [ "$RESULT" -ne 0 ]; then
    FAILED_SUITES+=("$(basename "$test_script")")
  else
    PASSED_SUITES+=("$(basename "$test_script")")
  fi
done

echo ""
echo "============================================"
echo "FINAL SUMMARY"
echo "============================================"
echo "Passed: ${#PASSED_SUITES[@]}"
echo "Failed: ${#FAILED_SUITES[@]}"

if [ "${#FAILED_SUITES[@]}" -eq 0 ]; then
  echo "All test suites passed."
  exit 0
else
  echo ""
  echo "Failed suites:"
  for suite in "${FAILED_SUITES[@]}"; do
    echo "  - $suite"
  done
  exit 1
fi
