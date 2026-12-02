#!/usr/bin/env bash
# Fail unless ACTOR is listed in .github/stg-approvers.txt in the caller repo.
# The caller must check out its own repo before using this action.
set -euo pipefail

FILE=".github/stg-approvers.txt"
ACTOR="${ACTOR:-}"

[ -n "$ACTOR" ] || { echo "::error::This run has no user to check."; exit 1; }
[ -f "$FILE" ] || { echo "::error::Missing $FILE. Add the GitHub usernames allowed to run staging or a special deploy."; exit 1; }

if grep -vE '^[[:space:]]*(#|$)' "$FILE" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | grep -Fxq "$ACTOR"; then
  echo "$ACTOR is allowed to run this deploy."
  exit 0
fi

echo "::error::$ACTOR is not in $FILE. Only a listed user can run staging or a special deploy."
exit 1
