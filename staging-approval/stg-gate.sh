#!/usr/bin/env bash
# No approval issue: open one and stop. The deploy jobs stay skipped.
# With an approval issue: continue only when the latest "approve" comment
# is from .github/stg-approvers.txt and the issue matches this ref and sha.
# Any other latest approve fails the job, so the deploy does not start.
set -euo pipefail

: "${REF:?REF is required}"
: "${SHA:?SHA is required}"
: "${WORKFLOW:?WORKFLOW is required}"
: "${APP_NAME:?APP_NAME is required}"
: "${ACTOR:?ACTOR is required}"
: "${ENV:?ENV is required}"
: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"
SPECIAL="${SPECIAL:-false}"
SPECIAL_REASON="${SPECIAL_REASON:-}"

fail() { echo "::error::$1"; exit 1; }

approver_ok() {
  local login="$1"
  grep -E -v '^[[:space:]]*(#|$)' .github/stg-approvers.txt \
    | grep -E -q "^${login}$"
}

if [ ! -f .github/stg-approvers.txt ]; then
  fail "Missing .github/stg-approvers.txt"
fi

if [ "$SPECIAL" = "true" ]; then
  title="Approve special deploy: ${WORKFLOW} ${REF} -> ${ENV}"
  waiting="Special deploy of **${APP_NAME}** to **${ENV}** is waiting."
else
  title="Approve staging deploy: ${WORKFLOW} ${REF}"
  waiting="Staging deploy of **${APP_NAME}** is waiting."
fi

if [ -z "${ISSUE:-}" ]; then
  body=$(cat <<EOF
<!-- stg-approval -->
workflow: ${WORKFLOW}
ref: ${REF}
sha: ${SHA}
environment: ${ENV}
special: ${SPECIAL}
special-reason: ${SPECIAL_REASON}
requested-by: ${ACTOR}

${waiting}

Branch \`${REF}\`, commit \`${SHA}\`.

An allowed user must comment:

\`\`\`
approve
\`\`\`

Usernames are listed in \`.github/stg-approvers.txt\`. A comment from anyone else is ignored and this request stays open.
EOF
)
  url=$(gh issue create --title "$title" --body "$body")
  echo "Opened ${url}"
  echo "approved=false" >> "$GITHUB_OUTPUT"
  {
    echo "## Deploy is waiting for approval"
    echo
    echo "Comment \`approve\` on ${url}."
    echo "Only the usernames in \`.github/stg-approvers.txt\` can resume it."
  } >> "$GITHUB_STEP_SUMMARY"
  exit 0
fi

json=$(gh issue view "$ISSUE" --json state,body,comments)
state=$(printf '%s' "$json" | jq -r '.state')
body=$(printf '%s' "$json" | jq -r '.body')
[ "$state" = "OPEN" ] || fail "Staging approval issue #${ISSUE} is ${state}. Start a new staging deploy."

printf '%s\n' "$body" | grep -q '<!-- stg-approval -->' \
  || fail "Issue #${ISSUE} is not a staging approval request."
printf '%s\n' "$body" | grep -q "^workflow: ${WORKFLOW}$" \
  || fail "Issue #${ISSUE} is for a different workflow."
printf '%s\n' "$body" | grep -q "^ref: ${REF}$" \
  || fail "Issue #${ISSUE} is for a different branch."
printf '%s\n' "$body" | grep -q "^sha: ${SHA}$" \
  || fail "Issue #${ISSUE} is for a different commit. Start a new deploy."
printf '%s\n' "$body" | grep -q "^environment: ${ENV}$" \
  || fail "Issue #${ISSUE} is for a different environment."
printf '%s\n' "$body" | grep -q "^special: ${SPECIAL}$" \
  || fail "Issue #${ISSUE} does not match the special tick on this run."
got_reason=$(printf '%s\n' "$body" | sed -n 's/^special-reason: //p' | head -n 1)
[ "$got_reason" = "$SPECIAL_REASON" ] \
  || fail "Issue #${ISSUE} does not match the special reason on this run."

login=$(printf '%s' "$json" | jq -r '
  [.comments[]
    | select((.body | gsub("^[\\n\\r ]+|[\\n\\r ]+$"; "")) == "approve")]
  | last
  | .author.login // empty')

[ -n "$login" ] || fail "Issue #${ISSUE} has no approve comment yet."

if ! approver_ok "$login"; then
  echo "Latest approve is from ${login}, who is not allowed. Deploy stays stopped."
  gh issue comment "$ISSUE" --body "Ignored. @${login} is not allowed to resume this staging deploy. Still waiting for a username in .github/stg-approvers.txt."
  fail "Latest approve comment is from ${login}, who is not in .github/stg-approvers.txt."
fi

echo "approved=true" >> "$GITHUB_OUTPUT"
gh issue comment "$ISSUE" --body "Approved by @${login}. Deploy of ${APP_NAME} to ${ENV} (\`${REF}\` @ \`${SHA:0:7}\`) is starting."
{
  echo "## Deploy approved"
  echo
  echo "Approved by \`${login}\` on issue #${ISSUE}."
} >> "$GITHUB_STEP_SUMMARY"
