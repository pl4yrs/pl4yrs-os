#!/bin/bash
# pl4yrs-os version computation — git-derived semver, shared by build.sh and CI.
#
# Output (stdout): the version string for the current tree.
#   exactly on a tag  -> 0.0.1
#   dev build         -> 0.0.2-dev.<utc-yyyymmddhhmm>+g<sha7>[.dirty]
#
# Ordering follows semver rules: numeric prerelease timestamps compare
# numerically (dev builds order by time), prerelease sorts before the release,
# and +metadata is ignored for precedence but keeps commit traceability.
#
# With --tag, print the git tag name for this version instead:
#   dev build -> v0.0.2-dev.202611291045
set -euo pipefail

tag_mode=0
[ "${1:-}" = "--tag" ] && tag_mode=1

strip_v() { printf '%s' "${1#v}"; }

if exact=$(git describe --tags --exact-match 2>/dev/null) \
    && [ -z "$(git status --porcelain 2>/dev/null)" ]; then
    version=$(strip_v "$exact")
    if [ "$tag_mode" -eq 1 ]; then
        printf '%s\n' "$exact"
    else
        printf '%s\n' "$version"
    fi
    exit 0
fi

base=$(git describe --tags --abbrev=0 2>/dev/null || echo "v0.0.0")
base=$(strip_v "$base")

# Dev builds lead toward the next patch release of the base version.
if printf '%s' "$base" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+-'; then
    base="${base%%-*}"
elif printf '%s' "$base" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$'; then
    major="${base%%.*}"
    minor_patch="${base#*.}"
    minor="${minor_patch%%.*}"
    patch="${minor_patch#*.}"
    base="$major.$minor.$((patch + 1))"
fi

ts=$(date -u +%Y%m%d%H%M)
sha=$(git rev-parse --short=7 HEAD 2>/dev/null || echo "nogit")

dirty=
if [ -n "$(git status --porcelain 2>/dev/null)" ]; then
    dirty=.dirty
fi

if [ "$tag_mode" -eq 1 ]; then
    printf 'v%s-dev.%s\n' "$base" "$ts"
else
    printf '%s-dev.%s+g%s%s\n' "$base" "$ts" "$sha" "$dirty"
fi
