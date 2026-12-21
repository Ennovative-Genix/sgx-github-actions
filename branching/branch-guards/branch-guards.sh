#!/usr/bin/env bash
# Enforce Nova head/base branch naming rules.
# Requires: HEAD_REF, BASE_REF.
# For feature/*, fix/*, and release/* also requires: HEAD_SHA, GH_TOKEN, GITHUB_REPOSITORY.
# release/* ancestry checks also require a full checkout (origin/main, origin/development, all heads).
# Optional: PR_URL
#
# feature/* and fix/* must merge back into the branch they were cut from
# (development, or the same release/*).
# release/* may merge only into main, development, or a newer release/*,
# and must have been cut from main or development.
# An older release may merge into a newer one. A newer release does not merge
# into an older one, unless the pull request has the production label.
# Optional: PR_LABELS, PR_NUMBER
set -euo pipefail

fail() { echo "::error::$1"; exit 1; }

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

# Trim and case-fold a label so only the whole name production matches.
normalize_label() {
  local value="$1"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  printf '%s' "$value" | tr '[:upper:]' '[:lower:]'
}

label_is_production() {
  [ "$(normalize_label "$1")" = "production" ]
}

# True when this pull request is labeled production.
# Prefer live labels from the API so a re-run sees a label added after the
# original event. Fall back to PR_LABELS from the workflow event.
# Match the whole label name. Do not split a label on spaces.
has_production_label() {
  local labels=""
  local pr_number="${PR_NUMBER:-}"
  local label
  local -a event_labels=()

  if [ -z "$pr_number" ] && [[ "${PR_URL:-}" =~ /pull/([0-9]+) ]]; then
    pr_number="${BASH_REMATCH[1]}"
  fi
  if [ -n "$pr_number" ] && [ -n "${GH_TOKEN:-}" ] && [ -n "${GITHUB_REPOSITORY:-}" ]; then
    if labels=$(gh api --paginate --jq '.[].name' \
      "repos/${GITHUB_REPOSITORY}/issues/${pr_number}/labels"); then
      while read -r label; do
        [ -n "$label" ] || continue
        if label_is_production "$label"; then
          return 0
        fi
      done <<<"$labels"
      return 1
    fi
    return 1
  fi

  if [ -n "${PR_LABELS:-}" ]; then
    IFS=',' read -r -a event_labels <<<"${PR_LABELS}"
    for label in "${event_labels[@]}"; do
      if label_is_production "$label"; then
        return 0
      fi
    done
  fi
  return 1
}

# Tests source this file to exercise the helpers only.
if [ "${BRANCH_GUARDS_LIB:-}" = "1" ]; then
  return 0 2>/dev/null || exit 0
fi

: "${HEAD_REF:?HEAD_REF is required}"
: "${BASE_REF:?BASE_REF is required}"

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

# A feature or fix merges back into the branch it was cut from.
# development is the source when no release/* branch forked later than that
# point and this branch contains that later point.
# When the pull request base is a release/* that has no commit of its own,
# that release is the source when the branch contains the release tip and
# does not contain development commits made after the release was cut,
# unless the branch also merges another fix or feature that is not on the release.
if [[ "$HEAD_REF" == fix/* || "$HEAD_REF" == feature/* ]]; then
  : "${HEAD_SHA:?HEAD_SHA is required}"
  : "${GH_TOKEN:?GH_TOKEN is required}"
  : "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is required}"

  dev_line=$(gh api --jq '[.merge_base_commit.sha, .ahead_by] | @tsv' \
    "repos/${GITHUB_REPOSITORY}/compare/development...${HEAD_SHA}")
  IFS=$'\t' read -r dev_mb source_ahead <<<"$dev_line"
  source_ref="development"
  dev_tip=$(gh api --jq .object.sha \
    "repos/${GITHUB_REPOSITORY}/git/ref/heads/development")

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
    if [ "$rel_mb" = "$dev_mb" ]; then
      # This release has no commit of its own. A direct push is not allowed,
      # so its first change arrives as a pull request. Trust that pull request
      # when its base is this release, the branch contains this release tip,
      # and it does not contain development commits made after the release
      # was cut or another fix or feature that the release does not contain.
      if [ "$rel_ref" = "$BASE_REF" ]; then
        rel_behind=$(gh api --jq .behind_by \
          "repos/${GITHUB_REPOSITORY}/compare/${rel_sha}...${HEAD_SHA}")
        contains_dev=0
        if [ "$rel_sha" != "$dev_tip" ]; then
          dev_behind=$(gh api --jq .behind_by \
            "repos/${GITHUB_REPOSITORY}/compare/${dev_tip}...${HEAD_SHA}")
          # behind_by 0 means the development tip is inside this branch.
          if [ "$dev_behind" = "0" ]; then
            contains_dev=1
          fi
        fi
        if [ "$rel_behind" = "0" ] && [ "$contains_dev" -eq 0 ]; then
          foreign=0
          extra_parents=$(gh api --jq '.commits[].parents[1:][].sha' \
            "repos/${GITHUB_REPOSITORY}/compare/${rel_sha}...${HEAD_SHA}")
          while read -r parent_sha; do
            [ -n "$parent_sha" ] || continue
            parent_behind=$(gh api --jq .behind_by \
              "repos/${GITHUB_REPOSITORY}/compare/${parent_sha}...${rel_sha}")
            if [ "$parent_behind" != "0" ]; then
              foreign=1
              break
            fi
          done <<<"$extra_parents"
          if [ "$foreign" -eq 0 ]; then
            if [ "$source_ref" = "development" ] || [ "$rel_ahead" -lt "$source_ahead" ]; then
              source_ref="$rel_ref"
              source_ahead="$rel_ahead"
            fi
          fi
        fi
      fi
      continue
    fi
    anc=$(gh api --jq .behind_by \
      "repos/${GITHUB_REPOSITORY}/compare/${dev_mb}...${rel_mb}")
    [ "$anc" = "0" ] || continue
    if [ "$source_ref" = "development" ] || [ "$rel_ahead" -lt "$source_ahead" ]; then
      source_ref="$rel_ref"
      source_ahead="$rel_ahead"
    elif [ "$rel_ahead" -eq "$source_ahead" ]; then
      fail "Branch '${HEAD_REF}' matches both '${source_ref}' and '${rel_ref}'. Merge the intended release branch into this branch so its source is unambiguous."
    fi
  done <<<"$rel_refs"

  echo "source=${source_ref}"
  if [ "$BASE_REF" != "$source_ref" ]; then
    fail "Branch '${HEAD_REF}' was created from '${source_ref}'. Open the PR into '${source_ref}' only."
  fi
fi

# A release merges into main, development, or a newer release.
# A pull request labeled production may also merge a newer release into an
# older release, so a sprint release can land on the production release branch.
# Its first unique commit must sit on main or development, and it must not
# contain a feature or hotfix that never landed on those branches.
if [[ "$HEAD_REF" == release/* ]]; then
  case "$BASE_REF" in
    main|development|release/*) ;;
    *)
      fail "Release branch '${HEAD_REF}' can only merge into main, development, or another release/* branch (got '${BASE_REF}')."
      ;;
  esac

  if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    fail "Release branch checks need a full checkout of the pull request."
  fi
  git rev-parse --verify origin/main >/dev/null 2>&1 || fail "Could not find origin/main."
  git rev-parse --verify origin/development >/dev/null 2>&1 || fail "Could not find origin/development."

  if [[ "$BASE_REF" == release/* ]]; then
    git rev-parse --verify "origin/${BASE_REF}" >/dev/null 2>&1 \
      || fail "Could not find origin/${BASE_REF}."
    head_cut=$(cut_on_development HEAD) || head_cut=""
    base_cut=$(cut_on_development "origin/${BASE_REF}") || base_cut=""
    if [ -z "$head_cut" ] || [ -z "$base_cut" ]; then
      fail "Could not tell which of '${HEAD_REF}' and '${BASE_REF}' was cut first. Both releases must be cut from development."
    fi
    echo "release cut ${HEAD_REF}=${head_cut} ${BASE_REF}=${base_cut}"
    if has_production_label; then
      echo "production label present: allowing ${HEAD_REF} into ${BASE_REF}"
    else
      if [ "$head_cut" = "$base_cut" ]; then
        fail "Release '${HEAD_REF}' and '${BASE_REF}' were cut from the same development commit. Merge a fix forward only from an older release into a newer one."
      fi
      if ! git merge-base --is-ancestor "$head_cut" "$base_cut"; then
        fail "Release '${HEAD_REF}' was cut after '${BASE_REF}'. Merge fixes forward, from the older release into the newer one. Add the production label to allow this release into the production release branch."
      fi
    fi
  fi

  list=$(mktemp)
  git rev-list --first-parent --reverse HEAD --not origin/main origin/development >"$list"
  first=$(head -n 1 "$list" || true)
  rm -f "$list"

  if [ -n "${first}" ]; then
    if ! parent=$(git rev-parse "${first}^" 2>/dev/null); then
      fail "Release branch '${HEAD_REF}' must be cut from main or development."
    fi
    on_root=0
    if git merge-base --is-ancestor "$parent" origin/main; then
      on_root=1
    fi
    if git merge-base --is-ancestor "$parent" origin/development; then
      on_root=1
    fi
    if [ "$on_root" -eq 0 ]; then
      fail "Release branch '${HEAD_REF}' must be cut from main or development."
    fi

    # Commits on this release's first-parent line, outside main and development.
    # Another feature, hotfix, or release whose tip sits on that line is the
    # branch we cut from. A merge commit keeps the other release on the
    # second parent, so release -> release stays allowed.
    fp=$(mktemp)
    git rev-list --first-parent HEAD >"$fp"
    holders=$(mktemp)
    git branch -r | sed 's/^[* ]*//' >"$holders"
    while read -r ref; do
      [ -n "$ref" ] || continue
      case "$ref" in
        "origin/HEAD"*|origin/HEAD) continue ;;
      esac
      short=${ref#origin/}
      [ "$short" = "$HEAD_REF" ] && continue
      case "$short" in
        feature/*|hotfix/*|release/*) ;;
        *) continue ;;
      esac
      tip=$(git rev-parse "$ref")
      if git merge-base --is-ancestor "$tip" origin/main \
        || git merge-base --is-ancestor "$tip" origin/development; then
        continue
      fi
      if grep -qx "$tip" "$fp"; then
        rm -f "$fp" "$holders"
        fail "Release branch '${HEAD_REF}' was cut from '${short}'. Cut it from main or development. Merging another release is done with a pull request, not by branching off it."
      fi
    done <"$holders"
    rm -f "$fp" "$holders"
  fi
  echo "release cut ok"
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
