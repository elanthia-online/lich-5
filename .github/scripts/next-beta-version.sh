#!/usr/bin/env bash
# =============================================================================
# next-beta-version.sh - Compute the prerelease version to pin (Release-As)
# =============================================================================
# Prints the next beta version, e.g. "v5.26.0-beta.1".
#
# Base version: the higher of two candidates.
# - From the latest stable tag (vX.Y.Z) reachable from the stable ref: the next
#   minor (vX.Y+1.0) when a feat commit exists between that tag and the head
#   ref, otherwise the next patch (vX.Y.Z+1).
# - The base of the highest existing beta tag, so a beta that is already out
#   (including one pinned ahead with --pin) is continued.
#
# Beta number: one more than the highest existing v<base>-beta.N tag, or 0 when
# the base has no beta tag yet. Every tag in the repository is considered, not
# only tags reachable from the head ref, because a prerelease branch that is
# rebuilt from the stable branch does not contain the tags of earlier betas.
#
# Prints nothing and exits 0 when no stable tag is found.
#
# With --pin, prints the given version instead of computing one (for a stable
# release that is decided but not yet tagged). It must have the form
# vX.Y.Z-beta.N with no leading zeros, its base must be above the latest stable
# tag, and its tag must not exist yet. A pin that fails a check is reported on
# stderr and the script exits 1.
#
# Usage: next-beta-version.sh [stable-ref] [head-ref]
#        next-beta-version.sh --pin VERSION [stable-ref]
#   stable-ref  Ref whose history holds the stable tags (default: origin/main)
#   head-ref    Tip of the prerelease branch (default: HEAD)
#   VERSION     Version to pin, with or without the leading v
#
# Shell compatibility: runs under macOS's default Bash 3.2 and newer.
# =============================================================================

set -euo pipefail

# A version number part: 0, or digits without a leading zero.
NUM='(0|[1-9][0-9]*)'

fail() {
  echo "next-beta-version: $*" >&2
  exit 1
}

# Succeed when base a is above base b. Each is "X Y Z".
base_above() {
  local a=($1) b=($2) i
  for i in 0 1 2; do
    if (( ${a[i]} != ${b[i]} )); then
      (( ${a[i]} > ${b[i]} ))
      return
    fi
  done
  return 1
}

# Print the latest stable tag (vX.Y.Z, no prerelease suffix) reachable from a ref.
latest_stable_tag() {
  local ref="$1"
  # awk reads every line so git never writes to a closed pipe.
  git tag -l 'v[0-9]*.[0-9]*.[0-9]*' --merged "$ref" --sort=-version:refname |
    awk '/^v[0-9]+\.[0-9]+\.[0-9]+$/ && !found { print; found = 1 }'
}

# Print the highest base ("X Y Z") of an existing beta tag, or nothing when
# there is none. A base at or below the stable tag never wins over the computed
# base, which is always above it, so old betas need no filtering.
highest_beta_base() {
  local tag parts best=""
  while IFS= read -r tag; do
    [[ "$tag" =~ ^v${NUM}\.${NUM}\.${NUM}-beta\.${NUM}$ ]] || continue
    parts="${BASH_REMATCH[1]} ${BASH_REMATCH[2]} ${BASH_REMATCH[3]}"
    if [[ -z "$best" ]] || base_above "$parts" "$best"; then
      best="$parts"
    fi
  done < <(git tag -l 'v*-beta.*')
  echo "$best"
}

# Print the next beta number for a base version (X.Y.Z).
next_beta_number() {
  local base="$1"
  local prefix="v${base}-beta."
  local tag n highest=-1

  while IFS= read -r tag; do
    n="${tag#"$prefix"}"
    [[ "$n" =~ ^[0-9]+$ ]] || continue
    n=$((10#$n))
    if (( n > highest )); then
      highest="$n"
    fi
  done < <(git tag -l "${prefix}*")

  echo $((highest + 1))
}

# Validate and print a pinned version.
pin() {
  local version="v${1#v}" stable_ref="${2:-origin/main}" base stable

  [[ "$version" =~ ^v${NUM}\.${NUM}\.${NUM}-beta\.${NUM}$ ]] ||
    fail "pin must look like v5.28.0-beta.0, with no leading zeros (got '$1')"
  base="${BASH_REMATCH[1]} ${BASH_REMATCH[2]} ${BASH_REMATCH[3]}"

  # The beta channel offers a prerelease only when its base is above the latest
  # stable tag.
  stable="$(latest_stable_tag "$stable_ref")"
  if [[ "$stable" =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] &&
     ! base_above "$base" "${BASH_REMATCH[1]} ${BASH_REMATCH[2]} ${BASH_REMATCH[3]}"; then
    fail "pin base ${version%%-*} is not above the latest stable tag $stable"
  fi

  if git rev-parse -q --verify "refs/tags/${version}" >/dev/null; then
    fail "tag $version already exists"
  fi

  echo "$version"
}

main() {
  if [[ "${1:-}" == --pin ]]; then
    [[ -n "${2:-}" ]] || fail "--pin needs a version"
    pin "$2" "${3:-origin/main}"
    return
  fi

  local stable_ref="${1:-origin/main}" head_ref="${2:-HEAD}"
  local stable subjects base beta_base

  stable="$(latest_stable_tag "$stable_ref")"
  if [[ ! "$stable" =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
    return 0
  fi
  local major="${BASH_REMATCH[1]}" minor="${BASH_REMATCH[2]}" patch="${BASH_REMATCH[3]}"

  # A feat commit (feat:, feat(scope): or feat!:) since the stable tag starts
  # the next minor; fixes and chores alone start the next patch.
  subjects="$(git log --format=%s "${stable}..${head_ref}")"
  if grep -Eq '^feat[(:!]' <<< "$subjects"; then
    base="${major} $((minor + 1)) 0"
  else
    base="${major} ${minor} $((patch + 1))"
  fi

  # Continue a beta that is already out when its base is higher.
  beta_base="$(highest_beta_base)"
  if [[ -n "$beta_base" ]] && base_above "$beta_base" "$base"; then
    base="$beta_base"
  fi

  base="${base// /.}"
  echo "v${base}-beta.$(next_beta_number "$base")"
}

main "$@"
