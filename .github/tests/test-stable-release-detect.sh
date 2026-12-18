#!/usr/bin/env bash
# Run the stable release detection step against disposable Git histories.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# An alternate workflow path lets the same cases exercise a baseline or mutation.
workflow="${1:-$script_dir/../workflows/prepare-stable-release.yaml}"
work_dir="$(mktemp -d)"
trap 'rm -rf -- "$work_dir"' EXIT
guard_script="$work_dir/guard.sh"
ruby -ryaml -e '
  workflow = YAML.safe_load_file(ARGV.fetch(0))
  step = workflow.fetch("jobs").fetch("stable").fetch("steps").find do |candidate|
    candidate["name"] == "Guard: detect releasable units since last stable tag"
  end
  abort "Stable release detection step not found" unless step
  STDOUT.binmode
  STDOUT.write(step.fetch("run"))
' "$workflow" > "$guard_script"

commit_subject() {
  git -C "$1" -c user.name='Fixture' -c user.email='fixture@example.invalid' \
    commit --quiet --allow-empty --no-gpg-sign -m "$2"
}

passed=0
failed=0
run_case() {
  local name="$1" tags="$2"
  shift 2
  local case_dir="$work_dir/$name"
  local repo="$case_dir/repo" output="$case_dir/output"
  local subject sha expected_shas='' expected actual
  mkdir -p "$case_dir"
  git init --quiet --template= "$repo"
  if [[ "$tags" != none ]]; then
    commit_subject "$repo" 'feat(all): before the stable tag'
    git -C "$repo" -c tag.gpgSign=false tag v1.2.3
  fi

  # Fixture subjects prefixed with + contribute a SHA, newest first.
  for subject in "$@"; do
    commit_subject "$repo" "${subject#+}"
    if [[ "$subject" == +* ]]; then
      sha="$(git -C "$repo" rev-parse HEAD)"
      expected_shas="$sha${expected_shas:+,$expected_shas}"
    fi
  done
  if [[ "$tags" == beta ]]; then
    git -C "$repo" -c tag.gpgSign=false tag v1.3.0-beta.1
  fi

  git clone --quiet --bare "$repo" "$case_dir/origin.git"
  git -C "$repo" remote add origin ../origin.git
  if [[ -n "$expected_shas" ]]; then
    expected=$'has_releasables=true\n'"releaseable_shas=$expected_shas"
  else
    expected='has_releasables=false'
  fi

  : > "$output"
  if (cd "$repo" && GITHUB_OUTPUT="$output" bash "$guard_script") > "$case_dir/guard.log" 2>&1; then
    actual="$(cat "$output")"
    if [[ "$actual" == "$expected" ]]; then
      printf 'PASS: %s\n' "$name"
      ((passed += 1))
      return
    fi
    printf 'FAIL: %s\nExpected:\n%s\nActual:\n%s\n' "$name" "$expected" "$actual" >&2
  else
    printf 'FAIL: %s (workflow step exited unsuccessfully)\n' "$name" >&2
    cat "$case_dir/guard.log" >&2
  fi
  ((failed += 1))
}

breaking=( '+feat(all)!: change the interface' '+fix(gs)!: change an API' )
ordinary=( '+feat(all): add API' '+fix(dr): fix parser' )
unrelated=( 'chore(all): x' 'docs(all): x' 'feat(other): x' 'feat: x'
  'feat(all) !: x' 'feat!(all): x' 'refactor(gs)!: x' )
mixed=( "${breaking[0]}" "${ordinary[0]}" "${unrelated[@]}" "${breaking[1]}" "${ordinary[1]}" )

run_case breaking-no-tag none "${breaking[@]}"
run_case breaking-after-stable stable "${breaking[@]}"
run_case mixed-no-tag none "${mixed[@]}"
run_case mixed-after-stable stable "${mixed[@]}"
run_case unrelated-only none "${unrelated[@]}"
run_case newer-beta-tag beta "${mixed[@]}"
run_case ordinary-only none "${ordinary[@]}"

printf 'Stable release detection: %d passed, %d failed\n' "$passed" "$failed"
[[ "$failed" -eq 0 ]]
