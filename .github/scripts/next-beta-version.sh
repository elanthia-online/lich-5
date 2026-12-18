#!/usr/bin/env bash
# =============================================================================
# next-beta-version.sh - Compute the prerelease version to pin (Release-As)
# =============================================================================
# Prints the next beta version, e.g. "v5.26.0-beta.1".
#
# Base version: taken from the latest stable tag (vX.Y.Z) reachable from the
# stable ref. It is the next minor (vX.Y+1.0) when a feat commit exists between
# that tag and the head ref, otherwise the next patch (vX.Y.Z+1).
#
# Beta number: one more than the highest existing v<base>-beta.N tag, or 0 when
# the base has no beta tag yet. Every tag in the repository is considered, not
# only tags reachable from the head ref, because a prerelease branch that is
# rebuilt from the stable branch does not contain the tags of earlier betas.
#
# Prints nothing and exits 0 when no stable tag is found.
#
# With --pin, prints the given version instead of computing one (for a stable
# release that is decided but not yet tagged). The version must have the form
# vX.Y.Z-beta.N with no leading zeros, and its base must be above the latest
# stable tag.
#
# Either way the version must be above every existing beta tag, which also
# rules out one already tagged: the updater's beta channel installs only the
# highest prerelease, so a lower one would be published and never offered. A
# computed version must also not be below a beta already pinned on the head ref
# (a Release-As footer since the stable tag) whose release is not tagged yet,
# or the new pin would replace it. A version that fails a check is reported on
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

# Succeed when version a is above version b. Each is "X Y Z B": B is the beta
# number, or STABLE_B for a stable version, which sorts above its own betas.
STABLE_B=999999999
version_above() {
  local a=($1) b=($2) i
  for i in 0 1 2 3; do
    if (( 10#${a[i]} != 10#${b[i]} )); then
      (( 10#${a[i]} > 10#${b[i]} ))
      return
    fi
  done
  return 1
}

# Print the highest existing beta tag as "X Y Z B", or nothing when none exists.
highest_beta() {
  local tag best="" parts
  while IFS= read -r tag; do
    [[ "$tag" =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+)-beta\.([0-9]+)$ ]] || continue
    parts="${BASH_REMATCH[1]} ${BASH_REMATCH[2]} ${BASH_REMATCH[3]} ${BASH_REMATCH[4]}"
    if [[ -z "$best" ]] || version_above "$parts" "$best"; then
      best="$parts"
    fi
  done < <(git tag -l 'v*-beta.*')
  echo "$best"
}

# Fail unless a beta version (vX.Y.Z-beta.N) is above every existing beta tag.
check_above_betas() {
  local version="$1" parts highest
  [[ "$version" =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+)-beta\.([0-9]+)$ ]] ||
    fail "not a beta version: $version"
  parts="${BASH_REMATCH[1]} ${BASH_REMATCH[2]} ${BASH_REMATCH[3]} ${BASH_REMATCH[4]}"
  highest="$(highest_beta)"
  if [[ -n "$highest" ]] && ! version_above "$parts" "$highest"; then
    set -- $highest
    fail "$version is not above the highest existing beta v$1.$2.$3-beta.$4, so the updater would never offer it; re-run with release_as=v$1.$2.$3-beta.$(($4 + 1))"
  fi
}

# Print the latest stable tag (vX.Y.Z, no prerelease suffix) reachable from a ref.
latest_stable_tag() {
  local ref="$1"
  # awk reads every line so git never writes to a closed pipe.
  git tag -l 'v[0-9]*.[0-9]*.[0-9]*' --merged "$ref" --sort=-version:refname |
    awk '/^v[0-9]+\.[0-9]+\.[0-9]+$/ && !found { print; found = 1 }'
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

# Fail when the head ref already pins a beta above the computed version: a
# Release-As footer since the stable tag that is not tagged yet (its release PR
# is still open). Pinning again with release_as is the way to keep that version.
check_pending_pin() {
  local version="$1" stable="$2" head_ref="$3" pin parts best="" best_tag=""
  [[ "$version" =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+)-beta\.([0-9]+)$ ]] ||
    fail "not a beta version: $version"
  local mine="${BASH_REMATCH[1]} ${BASH_REMATCH[2]} ${BASH_REMATCH[3]} ${BASH_REMATCH[4]}"
  while IFS= read -r pin; do
    pin="v${pin#v}"
    [[ "$pin" =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+)-beta\.([0-9]+)$ ]] || continue
    parts="${BASH_REMATCH[1]} ${BASH_REMATCH[2]} ${BASH_REMATCH[3]} ${BASH_REMATCH[4]}"
    if [[ -z "$best" ]] || version_above "$parts" "$best"; then
      best="$parts"
      best_tag="$pin"
    fi
  done < <(git log --format='%(trailers:key=Release-As,valueonly)' "${stable}..${head_ref}")
  if [[ -n "$best" ]] && version_above "$best" "$mine"; then
    fail "$head_ref already pins $best_tag, above the computed $version; re-run with release_as=$best_tag to keep it"
  fi
}

# Validate and print a pinned version.
pin() {
  local version="v${1#v}" stable_ref="${2:-origin/main}" base stable

  [[ "$version" =~ ^v${NUM}\.${NUM}\.${NUM}-beta\.${NUM}$ ]] ||
    fail "pin must look like v5.28.0-beta.0, with no leading zeros (got '$1')"
  base="${BASH_REMATCH[1]} ${BASH_REMATCH[2]} ${BASH_REMATCH[3]}"

  # The beta channel offers a prerelease only when its base is above the latest
  # stable tag. Comparing the base as a stable version rejects a base equal to
  # the stable tag as well as one below it.
  stable="$(latest_stable_tag "$stable_ref")"
  if [[ "$stable" =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] &&
     ! version_above "$base $STABLE_B" \
       "${BASH_REMATCH[1]} ${BASH_REMATCH[2]} ${BASH_REMATCH[3]} $STABLE_B"; then
    fail "pin base ${version%%-*} is not above the latest stable tag $stable"
  fi

  check_above_betas "$version"
  echo "$version"
}

main() {
  if [[ "${1:-}" == --pin ]]; then
    [[ -n "${2:-}" ]] || fail "--pin needs a version"
    pin "$2" "${3:-origin/main}"
    return
  fi

  local stable_ref="${1:-origin/main}" head_ref="${2:-HEAD}"
  local stable subjects base

  stable="$(latest_stable_tag "$stable_ref")"
  if [[ ! "$stable" =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
    return 0
  fi
  local major="${BASH_REMATCH[1]}" minor="${BASH_REMATCH[2]}" patch="${BASH_REMATCH[3]}"

  # A feat commit (feat:, feat(scope): or feat!:) since the stable tag starts
  # the next minor; fixes and chores alone start the next patch.
  subjects="$(git log --format=%s "${stable}..${head_ref}")"
  if grep -Eq '^feat[(:!]' <<< "$subjects"; then
    base="${major}.$((minor + 1)).0"
  else
    base="${major}.${minor}.$((patch + 1))"
  fi

  local version
  version="v${base}-beta.$(next_beta_number "$base")"
  check_above_betas "$version"
  check_pending_pin "$version" "$stable" "$head_ref"
  echo "$version"
}

main "$@"
