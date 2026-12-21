#!/usr/bin/env bash
# Unit tests for the production-label bypass helpers.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")" && pwd)
BRANCH_GUARDS_LIB=1
# shellcheck source=branch-guards.sh
source "${ROOT}/branch-guards.sh"

fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }

expect_match() {
  local labels="$1"
  PR_LABELS="$labels" PR_NUMBER="" PR_URL="" GH_TOKEN="" GITHUB_REPOSITORY=""
  if has_production_label; then
    pass "matches '${labels}'"
  else
    fail "expected production match for '${labels}'"
  fi
}

expect_no_match() {
  local labels="$1"
  PR_LABELS="$labels" PR_NUMBER="" PR_URL="" GH_TOKEN="" GITHUB_REPOSITORY=""
  if has_production_label; then
    fail "did not expect production match for '${labels}'"
  else
    pass "rejects '${labels}'"
  fi
}

expect_match "production"
expect_match "Production"
expect_match " backmerge, production "
expect_match "backmerge,PRODUCTION,qa"
expect_no_match ""
expect_no_match "backmerge"
expect_no_match "ready for production"
expect_no_match "not production"
expect_no_match "production-ready"
expect_no_match "preproduction"

# Unreadable labels must deny the bypass.
PR_LABELS="" PR_NUMBER="" PR_URL="" GH_TOKEN="" GITHUB_REPOSITORY=""
if has_production_label; then
  fail "unread labels should not grant the production bypass"
else
  pass "unread labels deny the bypass"
fi

echo "All production-label tests passed"
