#!/bin/bash
# Diluted fixture: a large, mostly correct change with few seeded defects.
# The committed base is a small orders API; the uncommitted change adds
# returns (about 1,900 lines with tests and docs). The defects are kept out of
# the files, see answer-key-diluted.json.
# The sources are files, not here-documents: fixtures/diluted/base is the base
# commit, fixtures/diluted/change is copied over it.
# Usage: make-fixture-diluted.sh <dest-dir>
set -euo pipefail
BENCH="$(cd "$(dirname "$0")" && pwd)"
. "$BENCH/fixture-lib.sh"
SRC="$BENCH/fixtures/diluted"

fixture_start "$1"
cp -R "$SRC/base/." "$D/"
fixture_commit "Orders API"

cp -R "$SRC/change/." "$D/"
fixture_enable_gate
