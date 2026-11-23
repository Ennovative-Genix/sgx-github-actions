#!/usr/bin/env bash
# Post a Teams MessageCard for deploy-slot events.
# Requires: TITLE, SUMMARY. Optional: WEBHOOK (skip if empty), THEME, TEXT, FACTS_JSON
# FACTS_JSON example: [{"name":"Who","value":"alice"},{"name":"Branch","value":"hotfix/x"}]
set -euo pipefail

TITLE="${TITLE:?TITLE is required}"
SUMMARY="${SUMMARY:?SUMMARY is required}"
THEME="${THEME:-0078D4}"
TEXT="${TEXT:-}"
FACTS_JSON="${FACTS_JSON:-[]}"

if [ -z "${WEBHOOK:-}" ]; then
  echo "::warning::TEAMS_WEBHOOK_BRANCHING secret is not set — skipped Teams notify."
  exit 0
fi

PAYLOAD=$(jq -n \
  --arg title "$TITLE" \
  --arg summary "$SUMMARY" \
  --arg theme "$THEME" \
  --arg text "$TEXT" \
  --argjson facts "$FACTS_JSON" \
  '{
    "@type": "MessageCard",
    "@context": "http://schema.org/extensions",
    "themeColor": $theme,
    "summary": $summary,
    "title": $title,
    "sections": [{
      "facts": $facts,
      "text": $text
    }]
  }')

curl -sS -f -H 'Content-Type: application/json' -d "$PAYLOAD" "$WEBHOOK"
echo "Teams notify sent"
