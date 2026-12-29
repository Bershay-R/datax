#!/usr/bin/env bash
set -eu
cd "$(dirname "$0")/.."
DATAX_TEST_DIR="$(mktemp -d)"
export DATAX_TEST_DIR
trap 'rm -rf -- "$DATAX_TEST_DIR"' EXIT
for phase in seed read; do
  DATAX_PHASE="$phase" flutter test --no-pub -r expanded tool/restart_test.dart
done
