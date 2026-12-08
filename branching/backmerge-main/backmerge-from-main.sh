#!/usr/bin/env bash
# Open / refresh back-merge PRs: main → development, and main → each release
# cut from development on or after START_DATE. Older releases are skipped.
# Never auto-merges. Requires a full checkout. Requires: GH_TOKEN, REPO, SHA
set -euo pipefail

: "${GH_TOKEN:?GH_TOKEN is required}"
: "${REPO:?REPO is required}"
: "${SHA:?SHA is required}"

# A release is current when the development commit it was cut from is on or after this day.
START_DATE="${START_DATE:-2026-12-02}"

# Newest commit on development's first-parent line that this release contains.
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

SHORT_SHA="${SHA:0:7}"
LABEL="${BACKMERGE_LABEL:-backmerge}"

gh label create "$LABEL" --repo "$REPO" --color BFD4F2 \
  --description "Automated back-merge from main" 2>/dev/null || true

BODY_FILE=$(mktemp)
trap 'rm -f "$BODY_FILE"' EXIT

cat > "$BODY_FILE" <<EOF
## Automated back-merge

\`main\` moved (\`${SHORT_SHA}\`). This PR brings those commits into the target branch.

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
  AHEAD=$(gh api "repos/${REPO}/compare/${BASE}...main" --jq '.ahead_by')
  if [ "${AHEAD}" = "0" ]; then
    echo "Skip: '${BASE}' already contains main"
    local EXISTING
    EXISTING=$(gh pr list --repo "$REPO" --base "$BASE" --head main --state open --json number --jq '.[0].number // empty')
    if [ -n "$EXISTING" ]; then
      gh pr close "$EXISTING" --repo "$REPO" --comment "Closing: \`${BASE}\` already contains \`main\`."
    fi
    return 0
  fi

  local EXISTING
  EXISTING=$(gh pr list --repo "$REPO" --base "$BASE" --head main --state open --json number --jq '.[0].number // empty')
  if [ -n "$EXISTING" ]; then
    echo "Updating existing PR #${EXISTING} → ${BASE} (${AHEAD} commit(s) ahead)"
    gh pr edit "$EXISTING" --repo "$REPO" --title "$TITLE" --body-file "$BODY_FILE"
    gh pr edit "$EXISTING" --repo "$REPO" --add-label "$LABEL" 2>/dev/null || true
    gh pr comment "$EXISTING" --repo "$REPO" --body "Refreshed after \`main\` @ \`${SHORT_SHA}\` (\`${AHEAD}\` commit(s) still ahead)."
  else
    echo "Creating PR main → ${BASE} (${AHEAD} commit(s) ahead)"
    gh pr create --repo "$REPO" --base "$BASE" --head main \
      --title "$TITLE" \
      --body-file "$BODY_FILE" \
      --label "$LABEL"
  fi
}

ensure_pr "development" "chore: back-merge main into development"

echo "start date=${START_DATE}"

while IFS= read -r REL; do
  [ -n "$REL" ] || continue
  if ! REL_DAY=$(cut_day "origin/${REL}"); then
    echo "Skip ${REL}: could not find where it was cut from development"
    continue
  fi
  if [[ "$REL_DAY" < "$START_DATE" ]]; then
    echo "Skip ${REL}: cut on ${REL_DAY}, before ${START_DATE}"
    continue
  fi
  ensure_pr "$REL" "chore: back-merge main into ${REL} (hotfix sync)"
done < <(git for-each-ref --format='%(refname:short)' 'refs/remotes/origin/release/*' | sed 's|^origin/||')

echo "Back-merge pass complete"
