#!/usr/bin/env bash
# Unit tests for back-merge content and history helpers.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=backmerge-lib.sh
source "${ROOT}/backmerge-lib.sh"

fail() { echo "FAIL: $1"; exit 1; }
pass() { echo "PASS: $1"; }

WORKDIR=$(mktemp -d)
trap 'rm -rf "$WORKDIR"' EXIT

git_init() {
  git -C "$WORKDIR" init -q -b development
  git -C "$WORKDIR" config user.email "backmerge-test@example.com"
  git -C "$WORKDIR" config user.name "Backmerge Test"
}

commit_file() {
  local name="$1"
  local content="$2"
  printf '%s\n' "$content" > "${WORKDIR}/${name}"
  git -C "$WORKDIR" add "$name"
  git -C "$WORKDIR" commit -q -m "$content"
}

# Build the Nova history used by the skip checks.
# development: A -- B
# release:     A -- B -- C
# main:        A -- M
# M merges C, so main and the release share a tree after the release lands.
setup_release_merged_to_main() {
  rm -rf "$WORKDIR"
  mkdir -p "$WORKDIR"
  git_init
  commit_file app.txt "A"
  git -C "$WORKDIR" branch main
  commit_file app.txt "B"
  git -C "$WORKDIR" checkout -q -b release/v1.0.3
  commit_file app.txt "C"
  git -C "$WORKDIR" checkout -q main
  git -C "$WORKDIR" merge -q --no-ff release/v1.0.3 -m "Merge release/v1.0.3"
  git -C "$WORKDIR" update-ref refs/remotes/origin/main HEAD
  git -C "$WORKDIR" update-ref refs/remotes/origin/development refs/heads/development
  git -C "$WORKDIR" update-ref refs/remotes/origin/release/v1.0.3 refs/heads/release/v1.0.3
}

setup_release_merged_to_main
cd "$WORKDIR"

if merge_is_noop release/v1.0.3 main; then
  pass "release already has main file content after the release merge"
else
  fail "expected no-op merge of main into the just-merged release"
fi

if merge_is_noop development main; then
  fail "development is missing the released file content"
else
  pass "development still needs the released file content"
fi

git checkout -q main
commit_file hotfix.txt "hotfix"
git update-ref refs/remotes/origin/main HEAD

if merge_is_noop release/v1.0.3 main; then
  fail "release should lack the hotfix that landed on main"
else
  pass "hotfix on main still needs a back-merge into the live release"
fi

if merge_is_noop development main; then
  fail "development should lack the hotfix that landed on main"
else
  pass "hotfix on main still needs a back-merge into development"
fi

git checkout -q release/v1.0.3
git merge -q --no-ff main -m "Merge main into release/v1.0.3"
git update-ref refs/remotes/origin/release/v1.0.3 HEAD

if release_content_already_on_main origin/release/v1.0.3; then
  pass "merging main into the release adds no unique release file content"
else
  fail "expected the synced release to have the same file content as main"
fi

if merge_is_noop development release/v1.0.3; then
  fail "development should still lack the hotfix after the release sync"
else
  pass "release sync does not replace the main to development back-merge"
fi

git checkout -q release/v1.0.3
commit_file fix.txt "release-fix"
git update-ref refs/remotes/origin/release/v1.0.3 HEAD

if release_content_already_on_main origin/release/v1.0.3; then
  fail "a fix on the release must count as unique release file content"
else
  pass "a fix landed on the release is unique beyond main"
fi

if merge_is_noop development release/v1.0.3; then
  fail "development should lack the fix that landed on the release"
else
  pass "a release fix still needs a forward merge into development"
fi

# Conflict resolution lives on the merge commit. That file content is still unique.
setup_release_merged_to_main
cd "$WORKDIR"
git checkout -q main
commit_file app.txt "main-side"
git update-ref refs/remotes/origin/main HEAD
git checkout -q release/v1.0.3
commit_file app.txt "release-side"
if git merge -q --no-ff main -m "Merge main into release/v1.0.3 with conflict"; then
  fail "expected a conflict when main and the release edit the same file"
fi
printf '%s\n' "merge-only-fix" > app.txt
git add app.txt
git commit -q -m "Resolve main merge on release"
git update-ref refs/remotes/origin/release/v1.0.3 HEAD

if release_content_already_on_main origin/release/v1.0.3; then
  fail "conflict resolution on the release must still count as unique file content"
else
  pass "conflict resolution on the release is unique beyond main"
fi

# Older release merged first, then the newer production release. A later hotfix
# merge on main must not change which release was last merged.
rm -rf "$WORKDIR"
mkdir -p "$WORKDIR"
git_init
commit_file app.txt "A"
git -C "$WORKDIR" branch main
commit_file app.txt "B"
git -C "$WORKDIR" branch release/v1.0.2
commit_file app.txt "C"
git -C "$WORKDIR" checkout -q -b release/v1.0.3
commit_file app.txt "D"
git -C "$WORKDIR" checkout -q development
commit_file app.txt "E"
git -C "$WORKDIR" checkout -q -b release/v1.0.4
commit_file app.txt "F"
git -C "$WORKDIR" checkout -q main
git -C "$WORKDIR" merge -q --no-ff release/v1.0.2 -m "Merge pull request #1 from release/v1.0.2"
git -C "$WORKDIR" merge -q --no-ff release/v1.0.3 -m "Merge pull request #2 from release/v1.0.3"
git -C "$WORKDIR" checkout -q -b hotfix/prod-fix main
commit_file hotfix.txt "hotfix"
git -C "$WORKDIR" checkout -q main
git -C "$WORKDIR" merge -q --no-ff hotfix/prod-fix -m "Merge pull request #3 from hotfix/prod-fix"
git -C "$WORKDIR" update-ref refs/remotes/origin/main refs/heads/main
git -C "$WORKDIR" update-ref refs/remotes/origin/development refs/heads/development
git -C "$WORKDIR" update-ref refs/remotes/origin/release/v1.0.2 refs/heads/release/v1.0.2
git -C "$WORKDIR" update-ref refs/remotes/origin/release/v1.0.3 refs/heads/release/v1.0.3
git -C "$WORKDIR" update-ref refs/remotes/origin/release/v1.0.4 refs/heads/release/v1.0.4
cd "$WORKDIR"

LAST=$(latest_main_merged_release)
if [ "$LAST" = "release/v1.0.3" ]; then
  pass "latest release merged to main ignores the later hotfix merge"
else
  fail "expected latest merged release release/v1.0.3, got '${LAST}'"
fi

LAST_CUT=$(
  while read -r commit; do
    [ -n "$commit" ] || continue
    if git merge-base --is-ancestor "$commit" origin/release/v1.0.3; then
      printf '%s\n' "$commit"
      break
    fi
  done < <(git rev-list --first-parent origin/development)
)
OLD_CUT=$(
  while read -r commit; do
    [ -n "$commit" ] || continue
    if git merge-base --is-ancestor "$commit" origin/release/v1.0.2; then
      printf '%s\n' "$commit"
      break
    fi
  done < <(git rev-list --first-parent origin/development)
)
NEW_CUT=$(
  while read -r commit; do
    [ -n "$commit" ] || continue
    if git merge-base --is-ancestor "$commit" origin/release/v1.0.4; then
      printf '%s\n' "$commit"
      break
    fi
  done < <(git rev-list --first-parent origin/development)
)

if git merge-base --is-ancestor "$LAST_CUT" "$NEW_CUT" && [ "$LAST_CUT" != "$NEW_CUT" ]; then
  pass "newer release is cut after the latest release merged to main"
else
  fail "expected release/v1.0.4 to be newer than release/v1.0.3"
fi

if git merge-base --is-ancestor "$LAST_CUT" "$OLD_CUT"; then
  fail "older release must not look newer than the latest release merged to main"
else
  pass "older release stays behind the latest release merged to main"
fi

echo "All back-merge helper tests passed"
