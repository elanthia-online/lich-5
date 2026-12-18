#!/usr/bin/env bash
# =============================================================================
# test-next-beta-version.sh - Tests for the prerelease version pin
# (.github/scripts/next-beta-version.sh), run against throwaway repositories.
# =============================================================================

set -euo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PIN_SCRIPT="${TEST_DIR}/../scripts/next-beta-version.sh"

# Keep the throwaway repositories independent of the machine's git setup.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME="Test" GIT_AUTHOR_EMAIL="test@example.invalid"
export GIT_COMMITTER_NAME="Test" GIT_COMMITTER_EMAIL="test@example.invalid"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

echo "Testing prerelease version pin..."
echo

TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0

assert_equals() {
  local expected="$1" actual="$2" test_name="$3"
  ((++TESTS_RUN))

  if [[ "$expected" == "$actual" ]]; then
    echo "[PASS] $test_name"
    ((++TESTS_PASSED))
  else
    echo "[FAIL] $test_name"
    echo "  Expected: $expected"
    echo "  Got: $actual"
    ((++TESTS_FAILED))
  fi
}

# Create a repository whose main branch has one commit.
# Args: $1 = repository path
new_repo() {
  local repo="$1"
  git init -q "$repo"
  git -C "$repo" symbolic-ref HEAD refs/heads/main
  git -C "$repo" commit -q --allow-empty -m "chore: initial commit"
}

# Add an empty commit to the checked-out branch.
# Args: $1 = repository path, $2 = commit subject
add_commit() {
  git -C "$1" commit -q --allow-empty -m "$2"
}

# Tag a commit that is not reachable from main or from the prerelease head,
# the way the tag of an earlier beta is left behind when its branch is rebuilt.
# Args: $1 = repository path, $2 = tag name
tag_off_branch() {
  local repo="$1" tag="$2" commit
  commit="$(git -C "$repo" commit-tree -m "chore: release ${tag}" "main^{tree}")"
  git -C "$repo" tag "$tag" "$commit"
}

# Print the pinned version for a repository (stable ref main, head ref HEAD).
pin_for() {
  (cd "$1" && bash "$PIN_SCRIPT" main HEAD)
}

# Print "ok <output>" for a successful run of the script in a repository,
# "rejected" for a deliberate refusal (exit 1 with the script's own message),
# or "error <status>" for anything else, such as a crash.
# Args: $1 = repository path, remaining args = script arguments
run_status() {
  local repo="$1" out err rc=0
  shift
  err="$(mktemp)"
  out="$(cd "$repo" && bash "$PIN_SCRIPT" "$@" 2>"$err")" || rc=$?
  if (( rc == 0 )); then
    echo "ok ${out}"
  elif (( rc == 1 )) && grep -q '^next-beta-version: ' "$err"; then
    echo "rejected"
  else
    echo "error ${rc}"
  fi
  rm -f "$err"
}

# --- Minor base: a feat commit exists since the latest stable tag -------------
feat_repo="${WORK_DIR}/feat"
new_repo "$feat_repo"
git -C "$feat_repo" tag v5.24.0
add_commit "$feat_repo" "fix(all): something released"
git -C "$feat_repo" tag v5.25.0
git -C "$feat_repo" checkout -q -b pre/beta
add_commit "$feat_repo" "fix(all): a fix on the beta"
add_commit "$feat_repo" "feat(all): a feature on the beta"

assert_equals "v5.26.0-beta.0" "$(pin_for "$feat_repo")" \
  "no beta tags: pins beta.0"

for other_base in v5.25.1-beta.5 v5.2.0-beta.7 v5.25.0-beta.12; do
  tag_off_branch "$feat_repo" "$other_base"
done
assert_equals "v5.26.0-beta.0" "$(pin_for "$feat_repo")" \
  "beta tags of lower versions do not change the number"

tag_off_branch "$feat_repo" v5.26.0-beta.0
assert_equals "v5.26.0-beta.1" "$(pin_for "$feat_repo")" \
  "existing beta.0 not reachable from the head: pins beta.1"

tag_off_branch "$feat_repo" v5.26.0-beta.3
assert_equals "v5.26.0-beta.4" "$(pin_for "$feat_repo")" \
  "existing beta.0 and beta.3: pins beta.4"

tag_off_branch "$feat_repo" v5.26.0-beta.10
assert_equals "v5.26.0-beta.11" "$(pin_for "$feat_repo")" \
  "beta numbers compare numerically (beta.10 above beta.3)"

tag_off_branch "$feat_repo" v5.26.0-beta.12-rc
assert_equals "v5.26.0-beta.11" "$(pin_for "$feat_repo")" \
  "a tag with a non-numeric beta suffix is ignored"

# --- Patch base: no feat commit since the latest stable tag -------------------
fix_repo="${WORK_DIR}/fix"
new_repo "$fix_repo"
git -C "$fix_repo" tag v5.25.0
git -C "$fix_repo" checkout -q -b pre/beta
add_commit "$fix_repo" "fix(all): a fix on the beta"
add_commit "$fix_repo" "chore(all): features are mentioned, feat: not at the start"
tag_off_branch "$fix_repo" v5.25.0-beta.2

assert_equals "v5.25.1-beta.0" "$(pin_for "$fix_repo")" \
  "fixes only, no beta tags: pins the next patch at beta.0"

tag_off_branch "$fix_repo" v5.25.1-beta.0
assert_equals "v5.25.1-beta.1" "$(pin_for "$fix_repo")" \
  "fixes only, existing beta.0: pins the next patch at beta.1"

# --- Stable tag selection -----------------------------------------------------
# A feat commit released in the latest stable tag does not count again, and a
# stable tag that main does not contain is not used as the base.
released_repo="${WORK_DIR}/released"
new_repo "$released_repo"
git -C "$released_repo" tag v5.24.0
add_commit "$released_repo" "feat(all): a feature already released"
git -C "$released_repo" tag v5.25.0
git -C "$released_repo" checkout -q -b pre/beta
add_commit "$released_repo" "fix(all): a fix on the beta"
tag_off_branch "$released_repo" v6.0.0

assert_equals "v5.25.1-beta.0" "$(pin_for "$released_repo")" \
  "base comes from the latest stable tag main contains"

# --- No stable tag ------------------------------------------------------------
untagged_repo="${WORK_DIR}/untagged"
new_repo "$untagged_repo"
add_commit "$untagged_repo" "feat(all): a feature"
tag_off_branch "$untagged_repo" v5.26.0-beta.0

assert_equals "" "$(pin_for "$untagged_repo")" \
  "no stable tag: prints nothing"

# --- Computed version below an existing beta ----------------------------------
# A beta pinned above the computed base (for example while a stable release is
# decided but untagged) must stop the next computed run: the updater installs
# only the highest prerelease, so a lower beta would never be offered.
for higher in v5.27.0-beta.0 v5.26.1-beta.0 v15.26.0-beta.0; do
  above_repo="${WORK_DIR}/above-${higher}"
  new_repo "$above_repo"
  git -C "$above_repo" tag v5.25.0
  git -C "$above_repo" checkout -q -b pre/beta
  add_commit "$above_repo" "feat(all): a feature on the beta"
  tag_off_branch "$above_repo" "$higher"
  assert_equals "rejected" "$(run_status "$above_repo" main HEAD)" \
    "computed v5.26.0-beta.0 below existing ${higher}: rejected"
done

# Print the script's error message for a run in a repository.
# Args: $1 = repository path, remaining args = script arguments
run_message() {
  local repo="$1"
  shift
  (cd "$repo" && bash "$PIN_SCRIPT" "$@" 2>&1 >/dev/null) || true
}

# Succeed when a message names the release_as value to re-run with.
# Args: $1 = message, $2 = expected version, $3 = test name
assert_suggests() {
  local message="$1" version="$2" test_name="$3"
  local found="no"
  [[ "$message" == *"re-run with release_as=${version}"* ]] && found="yes"
  assert_equals "yes" "$found" "$test_name"
}

suggest_repo="${WORK_DIR}/suggest"
new_repo "$suggest_repo"
git -C "$suggest_repo" tag v5.27.0
git -C "$suggest_repo" checkout -q -b pre/beta
add_commit "$suggest_repo" "feat(all): a feature on the beta"
tag_off_branch "$suggest_repo" v5.29.0-beta.3
assert_suggests "$(run_message "$suggest_repo" main HEAD)" v5.29.0-beta.4 \
  "below the highest beta: error names the next number to pin"
assert_suggests "$(run_message "$suggest_repo" --pin v5.28.0-beta.0 main)" v5.29.0-beta.4 \
  "pin below the highest beta: error names the next number to pin"

# --- Computed version below a pin that is not tagged yet ----------------------
# A pin exists only as a Release-As footer until its release PR merges; a later
# computed run must not replace it with a lower version.
pending_repo="${WORK_DIR}/pending"
new_repo "$pending_repo"
git -C "$pending_repo" tag v5.27.0
git -C "$pending_repo" checkout -q -b pre/beta
add_commit "$pending_repo" "feat(all): a feature on the beta"
git -C "$pending_repo" commit -q --allow-empty -m "chore: pin prerelease v5.29.0-beta.0" \
  -m "Release-As: v5.29.0-beta.0"
add_commit "$pending_repo" "fix(all): curated after the pin"

assert_equals "rejected" "$(run_status "$pending_repo" main HEAD)" \
  "computed v5.28.0-beta.0 below untagged pin v5.29.0-beta.0: rejected"
assert_suggests "$(run_message "$pending_repo" main HEAD)" v5.29.0-beta.0 \
  "below an untagged pin: error names that pin"

same_repo="${WORK_DIR}/pending-same"
new_repo "$same_repo"
git -C "$same_repo" tag v5.27.0
git -C "$same_repo" checkout -q -b pre/beta
add_commit "$same_repo" "feat(all): a feature on the beta"
git -C "$same_repo" commit -q --allow-empty -m "chore: pin prerelease v5.28.0-beta.0" \
  -m "Release-As: v5.28.0-beta.0"

assert_equals "ok v5.28.0-beta.0" "$(run_status "$same_repo" main HEAD)" \
  "computed version equal to the untagged pin: printed again"

old_repo="${WORK_DIR}/pending-old"
new_repo "$old_repo"
git -C "$old_repo" commit -q --allow-empty -m "chore: pin prerelease v5.27.0-beta.0" \
  -m "Release-As: v5.27.0-beta.0"
git -C "$old_repo" tag v5.27.0
git -C "$old_repo" checkout -q -b pre/beta
add_commit "$old_repo" "feat(all): a feature on the beta"

assert_equals "ok v5.28.0-beta.0" "$(run_status "$old_repo" main HEAD)" \
  "a pin from before the stable tag is ignored"

# --- Pinned version (--pin) ---------------------------------------------------
pin_repo="${WORK_DIR}/pin"
new_repo "$pin_repo"
git -C "$pin_repo" tag v5.26.0
git -C "$pin_repo" checkout -q -b pre/beta
add_commit "$pin_repo" "feat(all): a feature on the beta"

assert_equals "ok v5.28.0-beta.0" "$(run_status "$pin_repo" --pin v5.28.0-beta.0 main)" \
  "pin above the latest stable tag: printed"
assert_equals "ok v5.28.0-beta.0" "$(run_status "$pin_repo" --pin 5.28.0-beta.0 main)" \
  "pin without the leading v: printed with it"
assert_equals "ok v5.27.0-beta.0" "$(run_status "$pin_repo" --pin v5.27.0-beta.0 main)" \
  "pin at the next minor: printed"

for bad in v5.28.0 v5.28-beta.0 v5.28.0-rc.0 v5.28.0-beta. "v5.28.0-beta.0 x" \
           v5.28.0-beta.01 v5.028.0-beta.0 v05.28.0-beta.0 v5.28.00-beta.0; do
  assert_equals "rejected" "$(run_status "$pin_repo" --pin "$bad" main)" \
    "malformed pin '${bad}': rejected"
done

assert_equals "rejected" "$(run_status "$pin_repo" --pin v5.26.0-beta.0 main)" \
  "pin base equal to the latest stable tag: rejected"
assert_equals "rejected" "$(run_status "$pin_repo" --pin v5.25.9-beta.0 main)" \
  "pin base below the latest stable tag: rejected"

tag_off_branch "$pin_repo" v5.28.0-beta.0
assert_equals "rejected" "$(run_status "$pin_repo" --pin v5.28.0-beta.0 main)" \
  "pin of an existing tag: rejected"

tag_off_branch "$pin_repo" v5.29.0-beta.0
assert_equals "rejected" "$(run_status "$pin_repo" --pin v5.28.1-beta.0 main)" \
  "pin v5.28.1-beta.0 below existing v5.29.0-beta.0: rejected"
assert_equals "ok v5.29.0-beta.1" "$(run_status "$pin_repo" --pin v5.29.0-beta.1 main)" \
  "pin above the highest existing beta: printed"

tag_off_branch "$pin_repo" v5.29.0-beta.10
assert_equals "rejected" "$(run_status "$pin_repo" --pin v5.29.0-beta.9 main)" \
  "pin beta.9 below existing beta.10: rejected"
assert_equals "ok v5.29.0-beta.11" "$(run_status "$pin_repo" --pin v5.29.0-beta.11 main)" \
  "pin beta.11 above existing beta.10: printed"

stable_order_repo="${WORK_DIR}/stable-order"
new_repo "$stable_order_repo"
git -C "$stable_order_repo" tag v5.27.3
add_commit "$stable_order_repo" "fix(all): released"
git -C "$stable_order_repo" tag v5.27.10
assert_equals "rejected" "$(run_status "$stable_order_repo" --pin v5.27.4-beta.0 main)" \
  "latest stable is v5.27.10, not v5.27.3: pin v5.27.4 rejected"
assert_equals "ok v5.27.11-beta.0" "$(run_status "$stable_order_repo" --pin v5.27.11-beta.0 main)" \
  "pin above v5.27.10: printed"

assert_equals "rejected" "$(run_status "$pin_repo" --pin)" \
  "--pin with no version: rejected"

echo
echo "Tests passed: $TESTS_PASSED/$TESTS_RUN"
echo "Tests failed: $TESTS_FAILED/$TESTS_RUN"

[[ $TESTS_FAILED -eq 0 ]]
