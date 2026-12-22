#!/usr/bin/env bash
# Open / refresh back-merge PRs: main → development, and main → the release
# last merged into main plus releases cut after that release.
# Older releases are skipped. Releases cut before START_DATE are skipped.
# A PR is opened only when the target is missing file content from main.
# Never auto-merges. Requires a full checkout. Requires: GH_TOKEN, REPO, SHA
set -euo pipefail

: "${GH_TOKEN:?GH_TOKEN is required}"
: "${REPO:?REPO is required}"
: "${SHA:?SHA is required}"

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=../backmerge-lib.sh
source "${SCRIPT_DIR}/../backmerge-lib.sh"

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

ensure_origin_ref "main"
ensure_origin_ref "development"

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

close_existing_pr() {
  local BASE="$1"
  local REASON="$2"
  local EXISTING
  EXISTING=$(gh pr list --repo "$REPO" --base "$BASE" --head main --state open --json number --jq '.[0].number // empty')
  if [ -n "$EXISTING" ]; then
    gh pr close "$EXISTING" --repo "$REPO" --comment "$REASON"
  fi
}

ensure_pr() {
  local BASE="$1"
  local TITLE="$2"

  if ! gh api "repos/${REPO}/branches/${BASE}" --jq '.name' >/dev/null 2>&1; then
    echo "Skip: base branch '${BASE}' does not exist"
    return 0
  fi

  if ! ensure_origin_ref "$BASE"; then
    echo "Could not fetch origin/${BASE} for the content check"
    exit 1
  fi

  if merge_is_noop "origin/${BASE}" "origin/main"; then
    echo "Skip: '${BASE}' already has main file content"
    close_existing_pr "$BASE" "Closing: \`${BASE}\` already contains the file content from \`main\`."
    return 0
  fi

  local AHEAD
  AHEAD=$(git rev-list --count "origin/${BASE}..origin/main")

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

LAST_MERGED_REL=""
LAST_MERGED_CUT=""
if LAST_MERGED_REL=$(latest_main_merged_release); then
  echo "last release merged to main=${LAST_MERGED_REL}"
  if LAST_MERGED_CUT=$(cut_on_development "origin/${LAST_MERGED_REL}"); then
    echo "last merged release cut=${LAST_MERGED_CUT}"
  else
    echo "Skip release back-merges: could not find where ${LAST_MERGED_REL} was cut from development"
    LAST_MERGED_REL=""
  fi
else
  echo "Skip release back-merges: could not find the latest release merged to main"
fi

if [ -n "$LAST_MERGED_REL" ] && [ -n "$LAST_MERGED_CUT" ]; then
  while IFS= read -r REL; do
    [ -n "$REL" ] || continue
    if ! REL_CUT=$(cut_on_development "origin/${REL}"); then
      echo "Skip ${REL}: could not find where it was cut from development"
      continue
    fi
    if ! REL_DAY=$(cut_day "origin/${REL}"); then
      echo "Skip ${REL}: could not find where it was cut from development"
      continue
    fi
    if [[ "$REL_DAY" < "$START_DATE" ]]; then
      echo "Skip ${REL}: cut on ${REL_DAY}, before ${START_DATE}"
      continue
    fi
    if [ "$REL" = "$LAST_MERGED_REL" ]; then
      ensure_pr "$REL" "chore: back-merge main into ${REL} (hotfix sync)"
      continue
    fi
    if [ "$REL_CUT" = "$LAST_MERGED_CUT" ]; then
      echo "Skip ${REL}: cut from the same development commit as ${LAST_MERGED_REL}"
      continue
    fi
    if git merge-base --is-ancestor "$LAST_MERGED_CUT" "$REL_CUT"; then
      ensure_pr "$REL" "chore: back-merge main into ${REL} (hotfix sync)"
    else
      echo "Skip ${REL}: older than the latest release merged to main"
      close_existing_pr "$REL" "Closing: \`${REL}\` is older than the latest release merged to \`main\`."
    fi
  done < <(git for-each-ref --format='%(refname:short)' 'refs/remotes/origin/release/*' | sed 's|^origin/||')
fi

echo "Back-merge pass complete"
