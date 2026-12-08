#!/usr/bin/env bash
# Open / refresh forward PRs from one release into newer releases and into development.
# Never auto-merges. Never opens a PR into an older release.
# Requires a full checkout (origin/development and every origin/release/*).
# Requires: GH_TOKEN, REPO, SHA, RELEASE_REF
set -euo pipefail

: "${GH_TOKEN:?GH_TOKEN is required}"
: "${REPO:?REPO is required}"
: "${SHA:?SHA is required}"
: "${RELEASE_REF:?RELEASE_REF is required}"

case "$RELEASE_REF" in
  release/*) ;;
  *)
    echo "Skip: '${RELEASE_REF}' is not a release branch"
    exit 0
    ;;
esac

# Newest commit on development's first-parent line that this release contains.
# A later merge of the release back into development is not on that first-parent
# line, so this stays the development commit the release was branched from.
cut_on_development() {
  local rel_ref="$1"
  local commit
  while read -r commit; do
    [ -n "$commit" ] || continue
    if git merge-base --is-ancestor "$commit" "$rel_ref" 2>/dev/null; then
      printf '%s\n' "$commit"
      return 0
    fi
  done < <(git rev-list --first-parent origin/development)
  return 1
}

# Committer date (YYYY-MM-DD) of that development commit.
cut_day() {
  local rel_ref="$1"
  local cut
  cut=$(cut_on_development "$rel_ref") || return 1
  git show -s --format=%cs "$cut"
}

# A release is current when the development commit it was cut from is on or after this day.
START_DATE="${START_DATE:-2026-12-02}"

git rev-parse --verify origin/development >/dev/null 2>&1 \
  || { echo "Could not find origin/development"; exit 1; }
git rev-parse --verify "origin/${RELEASE_REF}" >/dev/null 2>&1 \
  || { echo "Could not find origin/${RELEASE_REF}"; exit 1; }

if ! SOURCE_CUT=$(cut_on_development "origin/${RELEASE_REF}"); then
  echo "Could not find the development commit ${RELEASE_REF} was cut from"
  exit 1
fi
echo "source=${RELEASE_REF} cut=${SOURCE_CUT}"

if ! SOURCE_DAY=$(cut_day "origin/${RELEASE_REF}"); then
  echo "Skip: could not find the cut date for ${RELEASE_REF}. Not opening release back-merge PRs."
  exit 0
fi
echo "source cut date=${SOURCE_DAY} start date=${START_DATE}"
if [[ "$SOURCE_DAY" < "$START_DATE" ]]; then
  echo "Skip: ${RELEASE_REF} was cut on ${SOURCE_DAY}, before ${START_DATE}. Not opening back-merge PRs."
  exit 0
fi

SHORT_SHA="${SHA:0:7}"
LABEL="${BACKMERGE_LABEL:-backmerge}"

gh label create "$LABEL" --repo "$REPO" --color BFD4F2 \
  --description "Automated back-merge" 2>/dev/null || true

BODY_FILE=$(mktemp)
trap 'rm -f "$BODY_FILE"' EXIT

cat > "$BODY_FILE" <<EOF
## Automated forward back-merge

\`${RELEASE_REF}\` moved (\`${SHORT_SHA}\`). This PR brings those commits into the target branch.

Fixes move forward only: from an older release into a newer release, and into \`development\`.

**Do not squash-merge.** Prefer a merge commit so history stays clear.

### Checklist
- [ ] Conflicts resolved (if any)
- [ ] Checks green
- [ ] Merge when ready — bot will not auto-merge

---
_Opened/updated by shared branching action. Label: \`${LABEL}\`._
EOF

ensure_pr() {
  local BASE="$1"
  local TITLE="$2"

  if ! gh api "repos/${REPO}/branches/${BASE}" --jq '.name' >/dev/null 2>&1; then
    echo "Skip: base branch '${BASE}' does not exist"
    return 0
  fi

  local AHEAD
  AHEAD=$(gh api "repos/${REPO}/compare/${BASE}...${RELEASE_REF}" --jq '.ahead_by')
  if [ "${AHEAD}" = "0" ]; then
    echo "Skip: '${BASE}' already contains ${RELEASE_REF}"
    local EXISTING
    EXISTING=$(gh pr list --repo "$REPO" --base "$BASE" --head "$RELEASE_REF" --state open --json number --jq '.[0].number // empty')
    if [ -n "$EXISTING" ]; then
      gh pr close "$EXISTING" --repo "$REPO" --comment "Closing: \`${BASE}\` already contains \`${RELEASE_REF}\`."
    fi
    return 0
  fi

  local EXISTING
  EXISTING=$(gh pr list --repo "$REPO" --base "$BASE" --head "$RELEASE_REF" --state open --json number --jq '.[0].number // empty')
  if [ -n "$EXISTING" ]; then
    echo "Updating existing PR #${EXISTING} → ${BASE} (${AHEAD} commit(s) ahead)"
    gh pr edit "$EXISTING" --repo "$REPO" --title "$TITLE" --body-file "$BODY_FILE"
    gh pr edit "$EXISTING" --repo "$REPO" --add-label "$LABEL" 2>/dev/null || true
    gh pr comment "$EXISTING" --repo "$REPO" --body "Refreshed after \`${RELEASE_REF}\` @ \`${SHORT_SHA}\` (\`${AHEAD}\` commit(s) still ahead)."
  else
    echo "Creating PR ${RELEASE_REF} → ${BASE} (${AHEAD} commit(s) ahead)"
    gh pr create --repo "$REPO" --base "$BASE" --head "$RELEASE_REF" \
      --title "$TITLE" \
      --body-file "$BODY_FILE" \
      --label "$LABEL"
  fi
}

ensure_pr "development" "chore: back-merge ${RELEASE_REF} into development"

while IFS= read -r OTHER; do
  [ -n "$OTHER" ] || continue
  [ "$OTHER" = "$RELEASE_REF" ] && continue
  if ! OTHER_CUT=$(cut_on_development "origin/${OTHER}"); then
    echo "Skip ${OTHER}: could not find where it was cut from development"
    continue
  fi
  if ! OTHER_DAY=$(cut_day "origin/${OTHER}"); then
    echo "Skip ${OTHER}: could not find where it was cut from development"
    continue
  fi
  if [[ "$OTHER_DAY" < "$START_DATE" ]]; then
    echo "Skip ${OTHER}: cut on ${OTHER_DAY}, before ${START_DATE}"
    continue
  fi
  if [ "$SOURCE_CUT" = "$OTHER_CUT" ]; then
    echo "Skip ${OTHER}: cut from the same development commit"
    continue
  fi
  if git merge-base --is-ancestor "$SOURCE_CUT" "$OTHER_CUT"; then
    ensure_pr "$OTHER" "chore: back-merge ${RELEASE_REF} into ${OTHER}"
  else
    echo "Skip ${OTHER}: older release, fixes do not move backward"
  fi
done < <(git for-each-ref --format='%(refname:short)' 'refs/remotes/origin/release/*' | sed 's|^origin/||')

echo "Forward back-merge pass complete"
