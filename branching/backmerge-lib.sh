#!/usr/bin/env bash
# Shared helpers for Nova back-merge scripts.
# A pull request is useful only when merging the source would change files on
# the target. Merge commits with the same tree are history, not missing code.

# Returns 0 when merging head_ref into base_ref would leave base_ref files unchanged.
# Returns 1 when files would change, the merge conflicts, or a ref is missing.
merge_is_noop() {
  local base_ref="$1"
  local head_ref="$2"
  local base_tree merged_out merged_tree

  git rev-parse --verify "${base_ref}^{commit}" >/dev/null 2>&1 || return 1
  git rev-parse --verify "${head_ref}^{commit}" >/dev/null 2>&1 || return 1

  base_tree=$(git rev-parse "${base_ref}^{tree}") || return 1
  if ! merged_out=$(git merge-tree --write-tree "$base_ref" "$head_ref" 2>/dev/null); then
    return 1
  fi
  merged_tree=${merged_out%%$'\n'*}
  [ -n "$merged_tree" ] && [ "$merged_tree" = "$base_tree" ]
}

# Returns 0 when main already has the release file content.
# A clean merge of main into the release leaves the same tree, so forward
# PRs are unnecessary. Conflict resolution that changes files is not a no-op.
release_content_already_on_main() {
  merge_is_noop origin/main "$1"
}

# Print the release branch last merged into origin/main.
# Walks main's first-parent merge commits and matches the second parent to a
# release branch that still contains that commit. Hotfix merges are ignored.
latest_main_merged_release() {
  local merge p2 ref rel dist
  local best best_dist

  git rev-parse --verify origin/main >/dev/null 2>&1 || return 1

  while read -r merge; do
    [ -n "$merge" ] || continue
    p2=$(git rev-parse -q --verify "${merge}^2") || continue
    best=""
    best_dist=""
    while read -r ref; do
      [ -n "$ref" ] || continue
      rel=${ref#origin/}
      case "$rel" in
        release/*) ;;
        *) continue ;;
      esac
      git merge-base --is-ancestor "$p2" "origin/${rel}" 2>/dev/null || continue
      dist=$(git rev-list --count "${p2}..origin/${rel}")
      if [ -z "$best" ] || [ "$dist" -lt "$best_dist" ]; then
        best=$rel
        best_dist=$dist
      fi
    done < <(git for-each-ref --format='%(refname:short)' 'refs/remotes/origin/release/*')
    if [ -n "$best" ]; then
      printf '%s\n' "$best"
      return 0
    fi
  done < <(git rev-list --first-parent --merges origin/main)

  return 1
}

# Make sure a remote-tracking branch exists for local content checks.
ensure_origin_ref() {
  local branch="$1"
  if git rev-parse --verify "origin/${branch}" >/dev/null 2>&1; then
    return 0
  fi
  git fetch --no-tags origin "${branch}:refs/remotes/origin/${branch}"
}
