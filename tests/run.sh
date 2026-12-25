#!/usr/bin/env bash
#
# Copyright (c) 2026 Christopher Robert Laprade (Rootiest)
# Licensed under the MIT License.
#
# Runs every tests/test-*.sh and fails if one of them does.

set -u
unset CDPATH
cd "$(dirname "$0")" || exit 2

failed=0
for t in test-*.sh; do
  echo "== $t"
  bash "$t" || failed=1
done
exit $failed
