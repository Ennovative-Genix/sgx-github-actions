#!/usr/bin/env bash
# Runs when someone comments on the staging approval issue.
# An allowed user commenting "approve" starts the deploy workflow.
# Anyone else is ignored and the issue stays open.
set -euo pipefail

: "${COMMENT:?COMMENT is required}"
: "${LOGIN:?LOGIN is required}"
: "${ISSUE:?ISSUE is required}"
: "${BODY:?BODY is required}"

trimmed=$(printf '%s' "$COMMENT" | tr -d '\r' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
[ "$trimmed" = "approve" ] || exit 0
printf '%s\n' "$BODY" | grep -q '<!-- stg-approval -->' || exit 0

if [ ! -f .github/stg-approvers.txt ]; then
  echo "::error::Missing .github/stg-approvers.txt"
  exit 1
fi

if ! grep -E -v '^[[:space:]]*(#|$)' .github/stg-approvers.txt | grep -E -q "^${LOGIN}$"; then
  gh issue comment "$ISSUE" --body "Ignored. @${LOGIN} is not allowed to resume this staging deploy. Still waiting for a username in .github/stg-approvers.txt."
  exit 0
fi

workflow=$(printf '%s\n' "$BODY" | sed -n 's/^workflow: //p' | head -n 1)
ref=$(printf '%s\n' "$BODY" | sed -n 's/^ref: //p' | head -n 1)
env_name=$(printf '%s\n' "$BODY" | sed -n 's/^environment: //p' | head -n 1)
special=$(printf '%s\n' "$BODY" | sed -n 's/^special: //p' | head -n 1)
reason=$(printf '%s\n' "$BODY" | sed -n 's/^special-reason: //p' | head -n 1)
if [ -z "$workflow" ] || [ -z "$ref" ] || [ -z "$env_name" ]; then
  echo "::error::Approval issue #${ISSUE} is missing workflow, ref, or environment."
  exit 1
fi
[ "$env_name" = "prod" ] && { echo "::error::Prod cannot be approved from this issue."; exit 1; }
special="${special:-false}"

gh workflow run "$workflow" --ref "$ref" \
  -f "environment=${env_name}" \
  -f "approval_issue=${ISSUE}" \
  -f "special=${special}" \
  -f "special_reason=${reason}"
gh issue comment "$ISSUE" --body "Resumed by @${LOGIN}. Starting ${workflow} on \`${ref}\` for ${env_name}."
