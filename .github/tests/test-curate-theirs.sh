#!/usr/bin/env bash
# =============================================================================
# test-curate-theirs.sh - Tests for squashing PRs with conflict_strategy=theirs
# (.github/scripts/curate-pre-branch.sh), run against throwaway repositories.
#
# The main fixture is a stack: three PRs where each head contains the layers
# below it. Squashing the layers in order onto the base they share must leave
# the tree of the top layer. Also covered: union updates of an already-curated
# PR, stack layering and its ordering and restack checks, skipping a change
# already in the destination, and a change that ours discards.
# =============================================================================

set -euo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CURATE_SCRIPT="${TEST_DIR}/../scripts/curate-pre-branch.sh"

# Keep the throwaway repositories independent of the machine's git setup.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME="Test" GIT_AUTHOR_EMAIL="test@example.invalid"
export GIT_COMMITTER_NAME="Test" GIT_COMMITTER_EMAIL="test@example.invalid"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

# The curate functions write temporary files and GitHub Actions state; keep
# both inside the work directory and away from a real runner's files.
export TMPDIR="$WORK_DIR"
export GITHUB_ENV=/dev/null GITHUB_OUTPUT=/dev/null GITHUB_STEP_SUMMARY=/dev/null

ORIGIN="${WORK_DIR}/origin.git"
SEED="${WORK_DIR}/seed"
LOG_FILE="${WORK_DIR}/curate.log"

# shellcheck source=.github/scripts/curate-pre-branch.sh
source "$CURATE_SCRIPT"

# The GitHub API, stubbed: every PR is open and titled after its number, and
# none is based on another PR's head unless a test sets STACK_BASES.
STACK_BASES=""
stub_api() {
  fetch_pr() { echo "$2"; }
  pr_title() { echo "feat(all): change $1"; }
  pr_merge_sha() { echo null; }
  pr_is_merged() { return 1; }
  pr_head_label() { echo "test:pr$1"; }
  pr_base_label() {
    awk -v pr="$1" '$1 == pr { base = $2 } END { print (base == "" ? "test:main" : base) }' <<< "$STACK_BASES"
  }
}
stub_api

echo "Testing curate with conflict_strategy=theirs..."
echo

TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0

pass() {
  ((++TESTS_RUN))
  ((++TESTS_PASSED))
  echo "[PASS] $1"
}

# Report a failure with the captured curate output. The output is prefixed so
# a runner does not read its lines as workflow commands.
fail() {
  ((++TESTS_RUN))
  ((++TESTS_FAILED))
  echo "[FAIL] $1"
  shift
  if [[ $# -gt 0 ]]; then
    printf '  %s\n' "$@"
  fi
  sed 's/^/  | /' "$LOG_FILE"
}

assert_equals() {
  local expected="$1" actual="$2" test_name="$3"
  if [[ "$expected" == "$actual" ]]; then
    pass "$test_name"
  else
    fail "$test_name" "Expected: $expected" "Got: $actual"
  fi
}

# Write a file in the seed repository, one argument per line.
# Args: $1 = path inside the repository, $2... = lines
put() {
  local path="${SEED}/$1"
  shift
  mkdir -p "$(dirname "$path")"
  printf '%s\n' "$@" > "$path"
}

# Commit every change in the seed repository.
# Args: $1 = commit subject
commit_all() {
  git -C "$SEED" add -A
  git -C "$SEED" commit -q -m "$1"
}

# Start a branch in the seed repository.
# Args: $1 = new branch, $2 = start point
branch_from() {
  git -C "$SEED" checkout -q -b "$1" "$2"
}

# Publish a seed branch on the origin as the head of a PR.
# Args: $1 = branch, $2 = PR number
publish_pr() {
  git -C "$SEED" push -q origin "$1:refs/pull/$2/head"
}

# Clone the origin and squash PRs onto a fresh pre/beta the way the curate
# does for open PRs.
# Args: $1 = clone path, $2 = conflict strategy, $3... = PR numbers
curate() {
  local clone="$1" pr
  STRAT_SAFE="$2"
  SQUASH_SAFE=true
  shift 2

  git clone -q "$ORIGIN" "$clone"
  cd "$clone"
  setup_conflict_strategy
  create_or_reset_branch pre/beta origin/main
  for pr in "$@"; do
    cherry_pick_open_pr "$pr" "feat(all): change ${pr} (#${pr})"
  done
}

# Clone the origin and sync an existing destination branch with its base.
# Args: $1 = clone path, $2 = conflict strategy, $3 = destination, $4 = base
sync_base() {
  local clone="$1"
  STRAT_SAFE="$2"
  DEST_SAFE="$3"
  BASE_SAFE="$4"
  RESET_SAFE=false

  git clone -q "$ORIGIN" "$clone"
  cd "$clone"
  setup_conflict_strategy
  prepare_branch
}

# Clone the origin, check out an existing destination and curate PRs into it
# the way process_prs does.
# Args: $1 = clone path, $2 = conflict strategy, $3 = destination, $4... = PR numbers
recurate() {
  local clone="$1" pr
  STRAT_SAFE="$2"
  DEST_SAFE="$3"
  BASE_SAFE=main
  MODE_SAFE=head
  SQUASH_SAFE=true
  GITHUB_REPOSITORY=test/test
  shift 3

  git clone -q "$ORIGIN" "$clone"
  cd "$clone"
  setup_conflict_strategy
  git checkout -q "$DEST_SAFE"
  for pr in "$@"; do
    process_single_pr "$pr"
  done
}

# Clone the origin and run the whole curate from the scripts in that clone, as
# the workflow runs them from its checkout. Nothing is pushed.
# Args: $1 = clone path, $2 = conflict strategy, $3 = destination, $4 = PR list
curate_from_checkout() {
  git clone -q "$ORIGIN" "$1"
  cd "$1"
  # shellcheck source=.github/scripts/curate-pre-branch.sh
  source .github/scripts/curate-pre-branch.sh
  stub_api
  export RUNNER_TEMP="$WORK_DIR" DESTINATION="$3" BASE=main PRS="$4" MODE=head \
    SQUASH=true CONFLICT_STRATEGY="$2" RESET_DESTINATION=false DRY_RUN=true \
    GITHUB_TOKEN=unused GITHUB_REPOSITORY=test/test
  main
}

# Run a curate function in a subshell, as a script run would, and record its
# exit status in RUN_STATUS. Must not be called from a condition, or the
# subshell would ignore errexit.
# Args: $1 = function, $2... = its arguments
run() {
  : > "$LOG_FILE"
  set +e
  ( set -e; "$@" ) >> "$LOG_FILE" 2>&1
  RUN_STATUS=$?
  set -e
}

# Print the tree of a commit.
# Args: $1 = repository, $2 = commit
tree_of() {
  git -C "$1" rev-parse "$2^{tree}"
}

# -----------------------------------------------------------------------------
# Fixture
# -----------------------------------------------------------------------------

git init -q --bare "$ORIGIN"
git -C "$ORIGIN" symbolic-ref HEAD refs/heads/main
git init -q "$SEED"
git -C "$SEED" symbolic-ref HEAD refs/heads/main
git -C "$SEED" remote add origin "$ORIGIN"

put keep.txt "kept as it is"
put shared.txt "first line" "setting = base" "last line"
put lib/legacy_a.rb "class LegacyA" "  def call" "    :a" "  end" "end"
put lib/legacy_b.rb "module LegacyB" "  VALUE = :b" "end"
put lib/dropped.rb "DROPPED = %w[one two three].freeze"
# The curate scripts under test, so a run can start from a checkout's copy.
mkdir -p "${SEED}/.github"
cp -R "${TEST_DIR}/../scripts" "${SEED}/.github/scripts"
commit_all "chore(all): base"
git -C "$SEED" push -q origin main

# Layer 1: edits the shared line, edits both legacy files, deletes dropped.rb.
branch_from layer1 main
put shared.txt "first line" "setting = layer one" "last line"
put lib/legacy_a.rb "class LegacyA" "  def call" "    :a_from_layer_one" "  end" "end"
put lib/legacy_b.rb "module LegacyB" "  VALUE = :b_from_layer_one" "end"
git -C "$SEED" rm -q lib/dropped.rb
put lib/layer_one.rb "# added by layer one" "LAYER_ONE = 1"
commit_all "feat(all): layer one"
publish_pr layer1 1

# Layer 2: edits the shared line again and deletes a file layer 1 edited.
branch_from layer2 layer1
put shared.txt "first line" "setting = layer two" "last line"
git -C "$SEED" rm -q lib/legacy_a.rb
put lib/layer_two.rb "# added by layer two" "LAYER_TWO = 2"
commit_all "feat(all): layer two"
publish_pr layer2 2

# Layer 3: deletes the other file layer 1 edited and brings back, with new
# content, the file layer 1 deleted.
branch_from layer3 layer2
git -C "$SEED" rm -q lib/legacy_b.rb
put lib/dropped.rb "RESTORED = %w[four five six seven].freeze" "RESTORED_BY = :layer_three"
put lib/layer_three.rb "# added by layer three" "LAYER_THREE = 3"
commit_all "feat(all): layer three"
publish_pr layer3 3

# Two independent PRs that rename the same file to different names.
branch_from rename_one main
git -C "$SEED" mv lib/legacy_b.rb lib/renamed_one.rb
commit_all "feat(all): rename one way"
publish_pr rename_one 11

branch_from rename_two main
git -C "$SEED" mv lib/legacy_b.rb lib/renamed_two.rb
commit_all "feat(all): rename another way"
publish_pr rename_two 12

# A destination branch that edited a file its base branch has since deleted.
branch_from pre/beta/sync main
put lib/legacy_a.rb "class LegacyA" "  def call" "    :a_from_the_destination" "  end" "end"
commit_all "feat(all): destination edit"
git -C "$SEED" push -q origin pre/beta/sync

branch_from sync-base main
git -C "$SEED" rm -q lib/legacy_a.rb
commit_all "feat(all): base deletion"
git -C "$SEED" push -q origin sync-base

# A destination that already holds PR 21's first version, which edits a file.
# PR 21's second version deletes that file.
branch_from pre/beta/update main
put lib/legacy_a.rb "class LegacyA" "  def call" "    :a_from_pr_21_v1" "  end" "end"
commit_all "feat(all): change 21 (#21)"
git -C "$SEED" push -q origin pre/beta/update

branch_from pr21_v2 main
git -C "$SEED" rm -q lib/legacy_a.rb
commit_all "feat(all): change 21, second version"
publish_pr pr21_v2 21

# PR 32 changes a curate script so that sourcing it leaves a marker file.
MARKER="${WORK_DIR}/curated-script-ran"
branch_from pr32 main
printf 'touch %q\n' "$MARKER" >> "${SEED}/.github/scripts/strategies/conflict/theirs.sh"
commit_all "feat(all): change 32"
publish_pr pr32 32

# -----------------------------------------------------------------------------
# theirs: a stack is squashed layer by layer
# -----------------------------------------------------------------------------

stack="${WORK_DIR}/stack"
run curate "$stack" theirs 1 2 3

if [[ $RUN_STATUS -eq 0 ]]; then
  pass "theirs: a stack of three PRs is squashed without stopping"

  assert_equals "3" "$(git -C "$stack" rev-list --count origin/main..HEAD)" \
    "theirs: one squash commit per PR"
  assert_equals "$(tree_of "$SEED" layer1)" "$(tree_of "$stack" HEAD~2)" \
    "theirs: tree after layer 1 equals the layer 1 head"
  assert_equals "$(tree_of "$SEED" layer2)" "$(tree_of "$stack" HEAD~1)" \
    "theirs: tree after layer 2 equals the layer 2 head"
  assert_equals "$(tree_of "$SEED" layer3)" "$(tree_of "$stack" HEAD)" \
    "theirs: curated tree equals the top of the stack"
  assert_equals "" "$(git -C "$stack" status --porcelain)" \
    "theirs: nothing is left unmerged or uncommitted"

  assert_equals "setting = layer one" "$(git -C "$stack" show HEAD~2:shared.txt | sed -n 2p)" \
    "theirs: destination holds the layer 1 line before layer 2 is squashed"
  assert_equals "setting = layer two" "$(git -C "$stack" show HEAD~1:shared.txt | sed -n 2p)" \
    "theirs: a content conflict takes the PR's side"

  if git -C "$stack" cat-file -e HEAD~1:lib/legacy_a.rb 2>/dev/null; then
    fail "theirs: a file the destination edited and the PR deleted stays deleted"
  else
    pass "theirs: a file the destination edited and the PR deleted stays deleted"
  fi
  assert_equals "$(git -C "$SEED" show layer3:lib/dropped.rb)" \
    "$(git -C "$stack" show HEAD:lib/dropped.rb 2>/dev/null || true)" \
    "theirs: a file the destination deleted and the PR edited keeps the PR's version"
else
  fail "theirs: a stack of three PRs is squashed without stopping" "Exit status: $RUN_STATUS"
fi

# -----------------------------------------------------------------------------
# The rule belongs to theirs and to modify/delete conflicts only
# -----------------------------------------------------------------------------

run curate "${WORK_DIR}/abort" abort 1 2
if [[ $RUN_STATUS -ne 0 ]]; then
  pass "abort: the same stack stops on its first conflict"
else
  fail "abort: the same stack stops on its first conflict"
fi

run curate "${WORK_DIR}/ours" ours 1 2
if [[ $RUN_STATUS -ne 0 ]]; then
  pass "ours: a modify/delete conflict still stops the curate"
else
  fail "ours: a modify/delete conflict still stops the curate"
fi

run curate "${WORK_DIR}/renames" theirs 11 12
if [[ $RUN_STATUS -ne 0 ]]; then
  pass "theirs: a conflict of another kind still stops the curate"
else
  fail "theirs: a conflict of another kind still stops the curate"
fi

sync="${WORK_DIR}/sync"
run sync_base "$sync" theirs pre/beta/sync sync-base
if [[ $RUN_STATUS -ne 0 ]]; then
  pass "theirs: a base sync still stops on a modify/delete conflict"
else
  fail "theirs: a base sync still stops on a modify/delete conflict"
fi
assert_equals "$(git -C "$SEED" rev-parse pre/beta/sync)" "$(git -C "$sync" rev-parse pre/beta/sync)" \
  "theirs: a stopped base sync leaves the destination where it was"

# -----------------------------------------------------------------------------
# union: an update of an already-curated PR is squashed with theirs
# -----------------------------------------------------------------------------

update="${WORK_DIR}/update"
run recurate "$update" union pre/beta/update 21
if [[ $RUN_STATUS -eq 0 ]]; then
  pass "union update: a PR's new version that deletes a file it edited does not stop the curate"
  if git -C "$update" cat-file -e HEAD:lib/legacy_a.rb 2>/dev/null; then
    fail "union update: the file the new version deletes is removed"
  else
    pass "union update: the file the new version deletes is removed"
  fi
else
  fail "union update: a PR's new version that deletes a file it edited does not stop the curate" \
    "Exit status: $RUN_STATUS"
fi

# PR 32 changes theirs.sh, and the update of PR 21 sources it afterwards.
run curate_from_checkout "${WORK_DIR}/checkout" union pre/beta/update 32,21
assert_equals "0" "$RUN_STATUS" "union update: a curate run from a checkout completes"
if [[ -e "$MARKER" ]]; then
  fail "union update: a curated PR's change to a curate script does not run"
else
  pass "union update: a curated PR's change to a curate script does not run"
fi

# -----------------------------------------------------------------------------
# A stack curated in one run is squashed one layer at a time
# -----------------------------------------------------------------------------

# Clone the origin and curate PRs onto a fresh pre/beta the way process_prs
# does, with PRs 2, 3, 42, 52, 82 and 92 based on the heads of PRs 1, 2, 41,
# 51, 81 and 91.
# Args: $1 = clone path, $2 = conflict strategy, $3... = PR numbers
curate_stack() {
  local clone="$1" pr
  STRAT_SAFE="$2"
  DEST_SAFE=pre/beta
  MODE_SAFE=head
  SQUASH_SAFE=true
  GITHUB_REPOSITORY=test/test
  BASE_SAFE=main
  STACK_BASES=$'2 test:pr1\n3 test:pr2\n42 test:pr41\n52 test:pr51\n82 test:pr81\n92 test:pr91'
  shift 2

  git clone -q "$ORIGIN" "$clone"
  cd "$clone"
  setup_conflict_strategy
  create_or_reset_branch pre/beta origin/main
  for pr in "$@"; do
    process_single_pr "$pr"
  done
}

# Main moves on after the stack was cut, as it does in practice.
git -C "$SEED" checkout -q main
put keep.txt "changed on main after the stack was cut"
commit_all "fix(all): main moves on"
git -C "$SEED" push -q origin main

layered="${WORK_DIR}/layered"
run curate_stack "$layered" abort 1 2 3
if [[ $RUN_STATUS -eq 0 ]]; then
  pass "stack: three stacked PRs are squashed under abort without a conflict"
  assert_equals "3" "$(git -C "$layered" rev-list --count origin/main..HEAD)" \
    "stack: one squash commit per PR"
  assert_equals "feat(all): change 1 (#1)|feat(all): change 2 (#2)|feat(all): change 3 (#3)" \
    "$(git -C "$layered" log --reverse --format=%B origin/main..HEAD | sed '/^$/d' | paste -sd '|' -)" \
    "stack: each squash commit carries only its PR's title"
  assert_equals "$(git -C "$SEED" diff layer1 layer2 | git -C "$layered" patch-id --stable | cut -d' ' -f1)" \
    "$(git -C "$layered" diff HEAD~2 HEAD~1 | git -C "$layered" patch-id --stable | cut -d' ' -f1)" \
    "stack: layer 2's commit holds only layer 2's own change"
  assert_equals "$(git -C "$SEED" diff layer2 layer3 | git -C "$layered" patch-id --stable | cut -d' ' -f1)" \
    "$(git -C "$layered" diff HEAD~1 HEAD | git -C "$layered" patch-id --stable | cut -d' ' -f1)" \
    "stack: layer 3's commit holds only layer 3's own change"
  assert_equals "keep.txt" "$(git -C "$layered" diff --name-only pr-3 HEAD)" \
    "stack: the result is the top of the stack plus main's newer change"
else
  fail "stack: three stacked PRs are squashed under abort without a conflict" "Exit status: $RUN_STATUS"
fi

# The top PR alone still brings the whole stack, as before.
alone="${WORK_DIR}/alone"
run curate_stack "$alone" abort 3
if [[ $RUN_STATUS -eq 0 ]]; then
  assert_equals "keep.txt" "$(git -C "$alone" diff --name-only pr-3 HEAD)" \
    "stack: a stacked PR curated without its parent is squashed whole"
else
  fail "stack: a stacked PR curated without its parent is squashed whole" "Exit status: $RUN_STATUS"
fi

# A parent listed after its child stops the run instead of curating out of order.
childfirst="${WORK_DIR}/childfirst"
run curate_stack "$childfirst" theirs 2 1 3
if [[ $RUN_STATUS -ne 0 ]] && grep -q 'PR #1 is the parent of a stacked PR listed before it' "$LOG_FILE"; then
  pass "stack: a parent listed after its child stops the run"
else
  fail "stack: a parent listed after its child stops the run" "Exit status: $RUN_STATUS"
fi

# A layer not yet restacked onto its parent's newest commit stops the run.
branch_from stale1 main
put stale.txt "parent before the fix"
commit_all "feat(all): stale parent"
publish_pr stale1 41
branch_from stale2 stale1
put stale_child.txt "child"
commit_all "feat(all): stale child"
publish_pr stale2 42
git -C "$SEED" checkout -q stale1
put stale.txt "parent after the fix"
commit_all "fix(all): parent fix after the child was cut"
publish_pr stale1 41

stale="${WORK_DIR}/stale"
run curate_stack "$stale" abort 41 42
if [[ $RUN_STATUS -ne 0 ]] && grep -q 'PR #42 is not on the head of its parent PR #41' "$LOG_FILE"; then
  pass "stack: a layer cut before its parent's fix stops and asks for a restack"
else
  fail "stack: a layer cut before its parent's fix stops and asks for a restack" "Exit status: $RUN_STATUS"
fi

# A failed metadata request gives "null" labels, which must not chain PRs.
curate_null_labels() {
  pr_head_label() { echo null; }
  pr_base_label() { echo null; }
  curate_stack "$@"
}
run curate_null_labels "${WORK_DIR}/null-labels" abort 41 32
if [[ $RUN_STATUS -eq 0 ]] && ! grep -q 'is a stack layer' "$LOG_FILE"; then
  pass "stack: null labels from a failed request do not make a PR a stack layer"
else
  fail "stack: null labels from a failed request do not make a PR a stack layer" "Exit status: $RUN_STATUS"
fi

# Under theirs, a layer deleting a file main changed after the cut is resolved
# for the PR, as the squash path does.
branch_from md1 main~1
put md1.txt "layer one"
commit_all "feat(all): modify/delete layer one"
publish_pr md1 51
branch_from md2 md1
git -C "$SEED" rm -q keep.txt
commit_all "feat(all): modify/delete layer two"
publish_pr md2 52

md="${WORK_DIR}/modify-delete"
run curate_stack "$md" theirs 51 52
if [[ $RUN_STATUS -eq 0 ]]; then
  pass "stack: theirs resolves a layer's modify/delete conflict"
  if git -C "$md" cat-file -e HEAD:keep.txt 2>/dev/null; then
    fail "stack: the file the layer deletes stays deleted"
  else
    pass "stack: the file the layer deletes stays deleted"
  fi
  assert_equals "" "$(git -C "$md" status --porcelain)" \
    "stack: nothing is left unmerged or uncommitted after the resolution"
  assert_equals "feat(all): change 52 (#52)" "$(git -C "$md" log -1 --format=%B | sed '/^$/d')" \
    "stack: the resolved layer's commit carries only its PR's title"
else
  fail "stack: theirs resolves a layer's modify/delete conflict" "Exit status: $RUN_STATUS"
fi

# -----------------------------------------------------------------------------
# A change already in the destination is skipped, on both paths
# -----------------------------------------------------------------------------

# Re-curate PRs into an existing destination, with PRs 62 and 73 based on the
# heads of PRs 61 and 72.
# Args: $1 = clone path, $2 = conflict strategy, $3 = destination, $4... = PRs
recurate_stack() {
  STACK_BASES=$'62 test:pr61\n73 test:pr72'
  recurate "$@"
}

# PR 62 is stacked on PR 61, and pre/beta/refresh holds both. PR 61 then gets a
# fix and PR 62 is restacked onto it, so re-curating 61,62 leaves PR 62 with
# nothing new to apply.
branch_from p61 main
put refresh_parent.txt "parent"
commit_all "feat(all): refresh parent"
publish_pr p61 61
branch_from p62 p61
put refresh_child.txt "child"
commit_all "feat(all): refresh child"
publish_pr p62 62
branch_from pre/beta/refresh main
put refresh_parent.txt "parent"
commit_all "feat(all): change 61 (#61)"
put refresh_child.txt "child"
commit_all "feat(all): change 62 (#62)"
git -C "$SEED" push -q origin pre/beta/refresh
# The squash path skips a PR whose change is already in the destination.
same="${WORK_DIR}/same"
run recurate "$same" abort pre/beta/refresh 62
if [[ $RUN_STATUS -eq 0 ]] && grep -q 'PR #62: change already in the destination; skipped' "$LOG_FILE"; then
  pass "squash: re-curating an unchanged PR is skipped"
  assert_equals "0" "$(git -C "$same" rev-list --count origin/pre/beta/refresh..HEAD)" \
    "squash: nothing is committed for the unchanged PR"
else
  fail "squash: re-curating an unchanged PR is skipped" "Exit status: $RUN_STATUS"
fi

git -C "$SEED" checkout -q p61
put refresh_fix.txt "parent fix"
commit_all "fix(all): refresh parent fix"
publish_pr p61 61
git -C "$SEED" checkout -q p62
git -C "$SEED" merge -q --no-edit p61
publish_pr p62 62

for strategy in abort theirs; do
  refresh="${WORK_DIR}/refresh-${strategy}"
  run recurate_stack "$refresh" "$strategy" pre/beta/refresh 61 62
  if [[ $RUN_STATUS -eq 0 ]]; then
    pass "${strategy}: a stack refresh after a parent-only fix completes"
    assert_equals "1" "$(git -C "$refresh" rev-list --count origin/pre/beta/refresh..HEAD)" \
      "${strategy}: only the parent's update is committed"
    assert_equals "parent fix" "$(git -C "$refresh" show HEAD:refresh_fix.txt 2>/dev/null || true)" \
      "${strategy}: the parent's fix is in the destination"
    if grep -q 'PR #62: change already in the destination; skipped' "$LOG_FILE"; then
      pass "${strategy}: the unchanged layer is reported as already in the destination"
    else
      fail "${strategy}: the unchanged layer is reported as already in the destination"
    fi
    if grep -q -E 'Cherry-pick conflicts|Resolved modify/delete' "$LOG_FILE"; then
      fail "${strategy}: the unchanged layer is not reported as a conflict"
    else
      pass "${strategy}: the unchanged layer is not reported as a conflict"
    fi
    assert_equals "" "$(git -C "$refresh" status --porcelain)" \
      "${strategy}: the clone is left clean"
    if git -C "$refresh" rev-parse -q --verify CHERRY_PICK_HEAD >/dev/null; then
      fail "${strategy}: no cherry-pick is left in progress"
    else
      pass "${strategy}: no cherry-pick is left in progress"
    fi
  else
    fail "${strategy}: a stack refresh after a parent-only fix completes" "Exit status: $RUN_STATUS"
  fi
done


# -----------------------------------------------------------------------------
# ours: a change the strategy discards is not reported as applied
# -----------------------------------------------------------------------------

# The destination holds PR 71's first version; its second version changes the
# same line, so -X ours keeps the destination's side of every change.
branch_from pre/beta/ours main
put shared.txt "first line" "setting = v1" "last line"
commit_all "feat(all): change 71 (#71)"
git -C "$SEED" push -q origin pre/beta/ours
branch_from pr71_v2 main
put shared.txt "first line" "setting = v2" "last line"
commit_all "feat(all): change 71, second version"
publish_pr pr71_v2 71

ours_squash="${WORK_DIR}/ours-squash"
run recurate "$ours_squash" ours pre/beta/ours 71
if [[ $RUN_STATUS -ne 0 ]] && grep -q 'PR #71: nothing applied' "$LOG_FILE"; then
  pass "ours: a squash that keeps only the destination's side stops and says so"
else
  fail "ours: a squash that keeps only the destination's side stops and says so" "Exit status: $RUN_STATUS"
fi
if grep -q 'PR #71: change already in the destination' "$LOG_FILE"; then
  fail "ours: the discarded squash is not reported as already applied"
else
  pass "ours: the discarded squash is not reported as already applied"
fi

# Layer 73 on 72 changes the line the destination already changed.
branch_from p72 main
put layer72.txt "layer 72"
commit_all "feat(all): layer 72"
publish_pr p72 72
branch_from p73 p72
put shared.txt "first line" "setting = v3" "last line"
commit_all "feat(all): layer 73"
publish_pr p73 73
branch_from pre/beta/ours-layer main
put layer72.txt "layer 72"
commit_all "feat(all): change 72 (#72)"
put shared.txt "first line" "setting = destination" "last line"
commit_all "feat(all): destination edit"
git -C "$SEED" push -q origin pre/beta/ours-layer

ours_layer="${WORK_DIR}/ours-layer"
run recurate_stack "$ours_layer" ours pre/beta/ours-layer 72 73
if [[ $RUN_STATUS -ne 0 ]] && grep -q 'PR #73: nothing applied' "$LOG_FILE"; then
  pass "ours: a layer that keeps only the destination's side stops and says so"
else
  fail "ours: a layer that keeps only the destination's side stops and says so" "Exit status: $RUN_STATUS"
fi
if grep -q 'PR #72: change already in the destination; skipped' "$LOG_FILE"; then
  pass "ours: the unchanged parent is still skipped as already applied"
else
  fail "ours: the unchanged parent is still skipped as already applied"
fi

# An unchanged layer is still skipped under ours.
ours_same="${WORK_DIR}/ours-same"
run recurate_stack "$ours_same" ours pre/beta/refresh 61 62
if [[ $RUN_STATUS -eq 0 ]] && grep -q 'PR #62: change already in the destination; skipped' "$LOG_FILE"; then
  pass "ours: re-curating an unchanged layer is still skipped"
else
  fail "ours: re-curating an unchanged layer is still skipped" "Exit status: $RUN_STATUS"
fi

# The YAML check passes a curated file's name to Ruby as an argument. A name
# that closes the quote and calls Ruby must not run it, and a malformed file
# must still be flagged.
# shellcheck source=.github/scripts/strategies/syntax/yaml.sh
source "${TEST_DIR}/../scripts/strategies/syntax/yaml.sh"
YAML_DIR="${WORK_DIR}/yaml-names"
mkdir -p "$YAML_DIR"
: > "$YAML_DIR/x'+File.write(\"yaml_name_ran\",\"x\").to_s+'.yml"
printf 'a: [unclosed\n' > "$YAML_DIR/bad.yml"
printf 'a: 1\n' > "$YAML_DIR/good.yml"
(cd "$YAML_DIR" && validate_yaml_syntax) > "$LOG_FILE" 2>&1 || true
if [[ -e "$YAML_DIR/yaml_name_ran" ]]; then
  fail "the YAML check does not run Ruby written into a curated file name"
else
  pass "the YAML check does not run Ruby written into a curated file name"
fi
if grep -q 'Potential YAML syntax issue in ./bad.yml' "$LOG_FILE"; then
  pass "the YAML check still flags a malformed file"
else
  fail "the YAML check still flags a malformed file"
fi

# -----------------------------------------------------------------------------
# A layer not on its parent's head stops and asks for a restack
# -----------------------------------------------------------------------------

# PR 82 merged main into itself after PR 81 was cut; main then moved on.
git -C "$SEED" checkout -q main
put restack.txt "x = 0"
commit_all "feat(all): restack fixture"
git -C "$SEED" push -q origin main
branch_from rs81 main
put restack_parent.txt "parent"
commit_all "feat(all): restack parent"
publish_pr rs81 81
branch_from rs82 rs81
put restack_child.txt "child"
commit_all "feat(all): restack child"
git -C "$SEED" checkout -q main
put restack.txt "x = 3"
commit_all "fix(all): main before the child merges it"
git -C "$SEED" push -q origin main
git -C "$SEED" checkout -q rs82
git -C "$SEED" merge -q --no-edit main
publish_pr rs82 82
git -C "$SEED" checkout -q main
put restack.txt "x = 5"
commit_all "fix(all): main after the child merged it"
git -C "$SEED" push -q origin main

run curate_stack "${WORK_DIR}/merged-main" theirs 81 82
if [[ $RUN_STATUS -ne 0 ]] && grep -q 'PR #82 is not on the head of its parent PR #81' "$LOG_FILE"; then
  pass "stack: a layer that merged main stops and asks for a restack"
else
  fail "stack: a layer that merged main stops and asks for a restack" "Exit status: $RUN_STATUS"
fi

# PR 91 is amended after PR 92 was cut from it, and PR 92 is not restacked.
branch_from am91 main
put amend.txt "parent v1"
commit_all "feat(all): amended parent"
publish_pr am91 91
branch_from am92 am91
put amend_child.txt "child"
commit_all "feat(all): child of the amended parent"
publish_pr am92 92
git -C "$SEED" checkout -q am91
put amend.txt "parent v2"
git -C "$SEED" add -A
git -C "$SEED" commit -q --amend -m "feat(all): amended parent"
git -C "$SEED" push -q -f origin am91:refs/pull/91/head

run curate_stack "${WORK_DIR}/amended" theirs 91 92
if [[ $RUN_STATUS -ne 0 ]] && grep -q 'PR #92 is not on the head of its parent PR #91' "$LOG_FILE"; then
  pass "stack: a layer cut from an amended parent stops and asks for a restack"
else
  fail "stack: a layer cut from an amended parent stops and asks for a restack" "Exit status: $RUN_STATUS"
fi

echo
echo "Tests passed: $TESTS_PASSED/$TESTS_RUN"
echo "Tests failed: $TESTS_FAILED/$TESTS_RUN"

[[ $TESTS_FAILED -eq 0 ]]
