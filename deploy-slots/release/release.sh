#!/usr/bin/env bash
# Release a deploy-slot lease (BUSY → FREE).
# Requires: DEPLOY_SLOT_TABLE, DEPLOY_SLOT_REGION, ENV_NAME
# Optional: HOLDER (required unless FORCE=true), FORCE=true|false
set -euo pipefail

: "${DEPLOY_SLOT_TABLE:?DEPLOY_SLOT_TABLE is required}"
: "${DEPLOY_SLOT_REGION:?DEPLOY_SLOT_REGION is required}"
: "${ENV_NAME:?ENV_NAME is required}"

PK="env#${ENV_NAME}"
HOLDER="${HOLDER:-}"
FORCE="${FORCE:-false}"
RELEASED_BY="${RELEASED_BY:-unknown}"
REPO="${REPO:-}"
RUN_URL="${RUN_URL:-}"
NOW_ISO=$(date -u +%Y-%m-%dT%H:%M:%SZ)

NOTIFY_SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/notify-teams.sh"
notify_slot() {
  local title="$1" summary="$2" theme="$3" text="$4" facts="$5"
  if [ ! -f "$NOTIFY_SCRIPT" ]; then
    echo "::warning::notify-teams.sh not found at ${NOTIFY_SCRIPT}"
    return 0
  fi
  TITLE="$title" SUMMARY="$summary" THEME="$theme" TEXT="$text" FACTS_JSON="$facts" \
    WEBHOOK="${TEAMS_WEBHOOK:-}" \
    bash "$NOTIFY_SCRIPT" || echo "::warning::Teams notify failed (non-fatal)"
}

echo "Releasing deploy slot pk=${PK} force=${FORCE} holder=${HOLDER:-none}"

if [ "$FORCE" = "true" ]; then
  aws dynamodb update-item \
    --region "$DEPLOY_SLOT_REGION" \
    --table-name "$DEPLOY_SLOT_TABLE" \
    --key "{\"pk\":{\"S\":\"${PK}\"}}" \
    --update-expression "SET #s=:free REMOVE holder, holder_sha, claimed_by, claimed_at, expires_at, run_url, #r, note" \
    --expression-attribute-names '{"#s":"status","#r":"repo"}' \
    --expression-attribute-values '{":free":{"S":"FREE"}}'
else
  : "${HOLDER:?HOLDER is required unless FORCE=true}"
  set +e
  ERR_FILE=$(mktemp)
  aws dynamodb update-item \
    --region "$DEPLOY_SLOT_REGION" \
    --table-name "$DEPLOY_SLOT_TABLE" \
    --key "{\"pk\":{\"S\":\"${PK}\"}}" \
    --update-expression "SET #s=:free REMOVE holder, holder_sha, claimed_by, claimed_at, expires_at, run_url, #r, note" \
    --condition-expression "attribute_not_exists(pk) OR #s=:free OR holder=:holder" \
    --expression-attribute-names '{"#s":"status","#r":"repo"}' \
    --expression-attribute-values "{
      \":free\":{\"S\":\"FREE\"},
      \":holder\":{\"S\":\"${HOLDER}\"}
    }" \
    2>"$ERR_FILE"
  RC=$?
  set -e
  if [ "$RC" -ne 0 ]; then
    echo "::error::Could not release slot (not holder, or item missing). Use force=true to break the lease."
    cat "$ERR_FILE" >&2 || true
    CURRENT=$(aws dynamodb get-item \
      --region "$DEPLOY_SLOT_REGION" \
      --table-name "$DEPLOY_SLOT_TABLE" \
      --key "{\"pk\":{\"S\":\"${PK}\"}}" \
      --output json 2>/dev/null || true)
    if [ -n "$CURRENT" ]; then
      echo "$CURRENT" | jq -r '"Current: status=" + (.Item.status.S // "?") + " holder=" + (.Item.holder.S // "-")' 2>/dev/null || true
    fi
    rm -f "$ERR_FILE"
    exit 1
  fi
  rm -f "$ERR_FILE"
fi

echo "Released deploy slot ${PK}"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "## Deploy slot released"
    echo
    echo "| Field | Value |"
    echo "|---|---|"
    echo "| Environment | \`${ENV_NAME}\` |"
    echo "| Force | ${FORCE} |"
    echo "| Requested holder | \`${HOLDER:-n/a}\` |"
    echo "| Released by | ${RELEASED_BY} |"
    echo "| Released at (UTC) | ${NOW_ISO} |"
  } >> "$GITHUB_STEP_SUMMARY"
fi

FACTS=$(jq -n \
  --arg who "$RELEASED_BY" \
  --arg env "$ENV_NAME" \
  --arg holder "${HOLDER:-n/a}" \
  --arg force "$FORCE" \
  --arg when "$NOW_ISO" \
  --arg repo "$REPO" \
  --arg url "$RUN_URL" \
  '[
    {"name":"Released by","value":$who},
    {"name":"Environment","value":$env},
    {"name":"Previous holder","value":$holder},
    {"name":"Force","value":$force},
    {"name":"Released at (UTC)","value":$when},
    {"name":"Repo","value":$repo},
    {"name":"Run","value":$url}
  ]')
notify_slot \
  "QA slot FREE — ${ENV_NAME}" \
  "${RELEASED_BY} released ${ENV_NAME}" \
  "107C10" \
  "**${ENV_NAME} is FREE.** Next fix/hotfix deploy to QA can run now (claim the slot on deploy). Normal release/* auto pipelines do not need this lease." \
  "$FACTS"
