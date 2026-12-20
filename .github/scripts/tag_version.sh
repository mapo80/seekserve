#!/usr/bin/env bash
# Tags the version of this repository, v<version>, and publishes the tag: on
# the commit that brought that version to the branch, a merge included, not on
# the last one pushed. A version already tagged is left as it is, so it can
# run at every push.
#
#   .github/scripts/tag_version.sh <file> <regex>
#
# <regex> is the whole line of <file> that holds the version, which is its
# first group.
set -euo pipefail

file=$1
regex=$2

# The version <file> holds at commit $1; empty when there is none.
version_at() {
  { git show "$1:$file" 2> /dev/null || true; } | sed -nE "s#^$regex\$#\1#p" | sed -n 1p
}

# Without the whole history the commit of the version cannot be told.
if [ "$(git rev-parse --is-shallow-repository)" != false ]; then
  echo "error: the whole history is needed (fetch-depth: 0)" >&2
  exit 1
fi

version=$(version_at HEAD)
if ! [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "error: no version of three numbers in $file: '$version'" >&2
  exit 1
fi
tag="v$version"

# Before anything is made: an origin that does not answer stops here. On its
# own line, since a failure inside the test of an `if` would pass unseen.
published=$(git ls-remote --tags origin "refs/tags/$tag")
if [ -n "$published" ]; then
  echo "$tag is already there"
  exit 0
fi

# Back along the changes of <file> while they still hold this version. The
# list is read first: an error inside the loop's input would pass unseen.
changes=$(git rev-list --first-parent HEAD -- "$file")
commit=$(git rev-parse HEAD)
while read -r candidate; do
  [ "$(version_at "$candidate")" = "$version" ] || break
  commit=$candidate
done <<< "$changes"

git tag -a "$tag" "$commit" -m "$tag"
git push --quiet origin "refs/tags/$tag"
echo "$tag on $(git log -1 --format='%h %s' "$commit")"
