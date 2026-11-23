#!/usr/bin/env bash
# Claim a deploy-slot lease (FREE → BUSY, or refresh same holder).
# Requires: DEPLOY_SLOT_TABLE, DEPLOY_SLOT_REGION, ENV_NAME, HOLDER, HOLDER_SHA, CLAIMED_BY
# Optional: RUN_URL, REPO, TTL_HOURS (default 8), NOTE
set -euo pipefail

: "${DEPLOY_SLOT_TABLE:?DEPLOY_SLOT_TABLE is required}"
: "${DEPLOY_SLOT_REGION:?DEPLOY_SLOT_REGION is required}"
: "${ENV_NAME:?ENV_NAME is required}"
: "${HOLDER:?HOLDER is required}"
: "${HOLDER_SHA:?HOLDER_SHA is required}"
: "${CLAIMED_BY:?CLAIMED_BY is required}"

PK="env#${ENV_NAME}"
TTL_HOURS="${TTL_HOURS:-8}"
RUN_URL="${RUN_URL:-}"
REPO="${REPO:-}"
NOTE="${NOTE:-}"
SHORT_SHA="${HOLDER_SHA:0:7}"

NOW_EPOCH=$(date +%s)
EXP_EPOCH=$(( NOW_EPOCH + TTL_HOURS * 3600 ))
NOW_ISO=$(date -u +%Y-%m-%dT%H:%M:%SZ)
EXP_ISO=$(date -u -d "@${EXP_EPOCH}" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "${EXP_EPOCH}" +%Y-%m-%dT%H:%M:%SZ)

echo "Claiming deploy slot pk=${PK} holder=${HOLDER} sha=${SHORT_SHA} ttl_hours=${TTL_HOURS}"

set +e
ERR_FILE=$(mktemp)
aws dynamodb update-item \
  --region "$DEPLOY_SLOT_REGION" \
  --table-name "$DEPLOY_SLOT_TABLE" \
  --key "{\"pk\":{\"S\":\"${PK}\"}}" \
  --update-expression "SET #s=:busy, holder=:holder, holder_sha=:sha, claimed_by=:actor, claimed_at=:now, expires_at=:exp, run_url=:url, #r=:repo, note=:note" \
  --condition-expression "attribute_not_exists(pk) OR #s=:free OR attribute_not_exists(expires_at) OR expires_at<:now_n OR holder=:holder" \
  --expression-attribute-names '{"#s":"status","#r":"repo"}' \
  --expression-attribute-values "{
    \":busy\":{\"S\":\"BUSY\"},
    \":free\":{\"S\":\"FREE\"},
    \":holder\":{\"S\":\"${HOLDER}\"},
    \":sha\":{\"S\":\"${HOLDER_SHA}\"},
    \":actor\":{\"S\":\"${CLAIMED_BY}\"},
    \":now\":{\"S\":\"${NOW_ISO}\"},
    \":exp\":{\"N\":\"${EXP_EPOCH}\"},
    \":now_n\":{\"N\":\"${NOW_EPOCH}\"},
    \":url\":{\"S\":\"${RUN_URL}\"},
    \":repo\":{\"S\":\"${REPO}\"},
    \":note\":{\"S\":\"${NOTE}\"}
  }" \
  --return-values ALL_NEW \
  > /tmp/slot-claim-out.json 2>"$ERR_FILE"
RC=$?
set -e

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

if [ "$RC" -eq 0 ]; then
  echo "Claimed slot (lease until ${EXP_ISO})"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
      echo "## Deploy slot claimed"
      echo
      echo "| Field | Value |"
      echo "|---|---|"
      echo "| Environment | \`${ENV_NAME}\` |"
      echo "| Holder | \`${HOLDER}\` |"
      echo "| SHA | \`${SHORT_SHA}\` |"
      echo "| Claimed by | ${CLAIMED_BY} |"
      echo "| Lease until | ${EXP_ISO} (TTL ${TTL_HOURS}h) |"
      echo "| Table | \`${DEPLOY_SLOT_TABLE}\` |"
    } >> "$GITHUB_STEP_SUMMARY"
  fi
  FACTS=$(jq -n \
    --arg who "$CLAIMED_BY" \
    --arg env "$ENV_NAME" \
    --arg holder "$HOLDER" \
    --arg sha "$SHORT_SHA" \
    --arg when "$NOW_ISO" \
    --arg until "$EXP_ISO" \
    --arg url "$RUN_URL" \
    --arg repo "$REPO" \
    '[
      {"name":"Triggered by","value":$who},
      {"name":"Environment","value":$env},
      {"name":"Holder (branch)","value":$holder},
      {"name":"SHA","value":$sha},
      {"name":"Claimed at (UTC)","value":$when},
      {"name":"Lease until (UTC)","value":$until},
      {"name":"Repo","value":$repo},
      {"name":"Run","value":$url}
    ]')
  notify_slot \
    "QA slot BUSY — ${ENV_NAME}" \
    "${CLAIMED_BY} claimed ${ENV_NAME} (${HOLDER})" \
    "D83B01" \
    "${CLAIMED_BY} is using the **${ENV_NAME}** slot with \`${HOLDER}\`. Other fix/hotfix deploys to QA will wait until this lease is released or TTL expires. Normal release/* auto deploys are not blocked by this lease." \
    "$FACTS"
  rm -f "$ERR_FILE"
  exit 0
fi

echo "::error::Failed to claim deploy slot for '${ENV_NAME}'"
cat "$ERR_FILE" >&2 || true

CURRENT=$(aws dynamodb get-item \
  --region "$DEPLOY_SLOT_REGION" \
  --table-name "$DEPLOY_SLOT_TABLE" \
  --key "{\"pk\":{\"S\":\"${PK}\"}}" \
  --output json 2>/dev/null || true)

if [ -n "$CURRENT" ] && echo "$CURRENT" | jq -e '.Item' >/dev/null 2>&1; then
  CUR_STATUS=$(echo "$CURRENT" | jq -r '.Item.status.S // "unknown"')
  CUR_HOLDER=$(echo "$CURRENT" | jq -r '.Item.holder.S // "-"')
  CUR_SHA=$(echo "$CURRENT" | jq -r '.Item.holder_sha.S // "-"')
  CUR_BY=$(echo "$CURRENT" | jq -r '.Item.claimed_by.S // "-"')
  CUR_EXP=$(echo "$CURRENT" | jq -r '.Item.expires_at.N // "0"')
  CUR_URL=$(echo "$CURRENT" | jq -r '.Item.run_url.S // "-"')
  CUR_EXP_ISO="-"
  if [ "$CUR_EXP" != "0" ] && [ -n "$CUR_EXP" ]; then
    CUR_EXP_ISO=$(date -u -d "@${CUR_EXP}" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "${CUR_EXP}" +%Y-%m-%dT%H:%M:%SZ)
  fi
  echo "::error::${ENV_NAME} slot is ${CUR_STATUS}: held by '${CUR_HOLDER}' (sha ${CUR_SHA:0:7}) claimed_by=${CUR_BY} until ${CUR_EXP_ISO}. Run URL: ${CUR_URL}"
  echo "::error::Wait for QA to finish, run 'Release QA slot', or wait for TTL. Same holder ('${HOLDER}') may refresh the lease."
  FACTS=$(jq -n \
    --arg who "$CLAIMED_BY" \
    --arg holder "$HOLDER" \
    --arg cur_holder "$CUR_HOLDER" \
    --arg cur_by "$CUR_BY" \
    --arg until "$CUR_EXP_ISO" \
    --arg url "$CUR_URL" \
    '[
      {"name":"Blocked actor","value":$who},
      {"name":"Wanted holder","value":$holder},
      {"name":"Current holder","value":$cur_holder},
      {"name":"Held by","value":$cur_by},
      {"name":"Lease until (UTC)","value":$until},
      {"name":"Holder run","value":$url}
    ]')
  notify_slot \
    "QA slot claim blocked — ${ENV_NAME}" \
    "${CLAIMED_BY} could not claim ${ENV_NAME} (held by ${CUR_HOLDER})" \
    "C50F1F" \
    "QA is busy. Release the slot or wait for TTL, then retry the deploy." \
    "$FACTS"
fi

rm -f "$ERR_FILE"
exit 1
