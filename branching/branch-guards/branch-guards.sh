#!/usr/bin/env bash
# Enforce Nova head/base branch naming rules.
# Requires: HEAD_REF, BASE_REF.
# For fix/* also requires: HEAD_SHA, GH_TOKEN, GITHUB_REPOSITORY.
# Optional: PR_URL
set -euo pipefail

: "${HEAD_REF:?HEAD_REF is required}"
: "${BASE_REF:?BASE_REF is required}"

fail() { echo "::error::$1"; exit 1; }

echo "PR ${PR_URL:-unknown}"
echo "head=${HEAD_REF}  base=${BASE_REF}"

case "$HEAD_REF" in
  main) ;;
  development) ;;
  feature/*|fix/*|release/*|hotfix/*|chore/*) ;;
  *)
    fail "Head branch '${HEAD_REF}' is not allowed. Use feature/<ticket>-<desc>, fix/<ticket>-<desc>, release/vX.Y.Z, hotfix/<ticket>-<desc>, or chore/* (automation)."
    ;;
esac

if [ "$BASE_REF" = "main" ]; then
  case "$HEAD_REF" in
    release/*|hotfix/*) ;;
    *)
      fail "PRs into main are only allowed from release/** or hotfix/** (got head '${HEAD_REF}'). Merge the STG-approved release or hotfix — do not open feature/fix PRs into main."
      ;;
  esac
fi

# A fix branch merges back into the branch it was cut from.
# development is the source when no release/* branch forked later than that
# point and this fix contains that later point. The same merge-base as
# development means the fix was cut from development, so it cannot target a release.
if [[ "$HEAD_REF" == fix/* ]]; then
  : "${HEAD_SHA:?HEAD_SHA is required}"
  : "${GH_TOKEN:?GH_TOKEN is required}"
  : "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is required}"

  dev_line=$(gh api --jq '[.merge_base_commit.sha, .ahead_by] | @tsv' \
    "repos/${GITHUB_REPOSITORY}/compare/development...${HEAD_SHA}")
  IFS=$'\t' read -r dev_mb source_ahead <<<"$dev_line"
  source_ref="development"

  rel_err=$(mktemp)
  set +e
  rel_refs=$(gh api --paginate --jq '.[].ref | sub("refs/heads/"; "")' \
    "repos/${GITHUB_REPOSITORY}/git/matching-refs/heads/release/" 2>"$rel_err")
  rel_rc=$?
  set -e
  if [ "$rel_rc" -ne 0 ]; then
    if grep -q "HTTP 404" "$rel_err"; then
      rel_refs=""
    else
      cat "$rel_err"
      rm -f "$rel_err"
      fail "Could not list release branches"
    fi
  fi
  rm -f "$rel_err"

  while read -r rel_ref; do
    [ -n "$rel_ref" ] || continue
    rel_sha=$(gh api --jq .object.sha \
      "repos/${GITHUB_REPOSITORY}/git/ref/heads/${rel_ref}")
    rel_line=$(gh api --jq '[.merge_base_commit.sha, .ahead_by] | @tsv' \
      "repos/${GITHUB_REPOSITORY}/compare/${rel_sha}...${HEAD_SHA}")
    IFS=$'\t' read -r rel_mb rel_ahead <<<"$rel_line"
    [ "$rel_mb" = "$dev_mb" ] && continue
    anc=$(gh api --jq .behind_by \
      "repos/${GITHUB_REPOSITORY}/compare/${dev_mb}...${rel_mb}")
    [ "$anc" = "0" ] || continue
    if [ "$source_ref" = "development" ] || [ "$rel_ahead" -lt "$source_ahead" ]; then
      source_ref="$rel_ref"
      source_ahead="$rel_ahead"
    elif [ "$rel_ahead" -eq "$source_ahead" ]; then
      fail "Fix branch '${HEAD_REF}' matches both '${source_ref}' and '${rel_ref}'. Merge the intended release branch into the fix branch so its source is unambiguous."
    fi
  done <<<"$rel_refs"

  echo "fix source=${source_ref}"
  if [ "$BASE_REF" != "$source_ref" ]; then
    fail "Fix branch '${HEAD_REF}' was created from '${source_ref}'. Open the PR into '${source_ref}' only."
  fi
fi

case "$HEAD_REF" in
  feature/*|fix/*|hotfix/*)
    if ! echo "$HEAD_REF" | grep -Eq '^(feature|fix|hotfix)/(ADO-[0-9]+|[0-9]+)-[a-z0-9-]+$'; then
      echo "::warning::Preferred pattern is feature|fix|hotfix/ADO-<id>-<short-desc> (lowercase, hyphens). Head '${HEAD_REF}' still allowed."
    fi
    ;;
  release/*)
    if ! echo "$HEAD_REF" | grep -Eq '^release/v[0-9]+\.[0-9]+\.[0-9]+([._-].+)?$'; then
      echo "::warning::Preferred release pattern is release/vX.Y.Z (got '${HEAD_REF}')."
    fi
    ;;
esac

echo "Branch guards passed"
