#!/usr/bin/env bash
# The cases of tag_version.sh, on throwaway repositories: no network.
set -euo pipefail

script=$(cd "$(dirname "$0")" && pwd)/tag_version.sh
# Left to the system, which empties its temporary folder by itself.
work=$(mktemp -d)
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
failed=0

# A repository with its origin, as the workflow finds them.
new_repository() {
  git init -q --bare "$work/$1.git"
  git init -q -b dev "$work/$1"
  cd "$work/$1"
  git remote add origin "$work/$1.git"
}

commit_version() { # <version> <message>
  printf 'name: x\nversion: %s\n' "$1" > version.txt
  git add version.txt
  git commit -qm "$2"
}

tag_version() { "$script" version.txt 'version: (.*)' > "$work/out" 2>&1; }

expect() { # <what> <expected> <got>
  if [ "$2" = "$3" ]; then echo "ok: $1"; else
    echo "FAILED: $1: expected '$2', got '$3'"
    failed=1
  fi
}

tagged() { git ls-remote --tags origin "refs/tags/$1^{}" | cut -f1; }

new_repository writer
commit_version 1.0.0 old
commit_version 1.1.0 new
wrote=$(git rev-parse HEAD)
echo more > other.txt && git add other.txt && git commit -qm "after the version"
tag_version
expect "the tag goes on the commit that wrote the version" "$wrote" "$(tagged v1.1.0)"
expect "an older version is not tagged" "" "$(tagged v1.0.0)"

echo again >> other.txt && git commit -qam "the same version, later"
tag_version
expect "a version already tagged stays where it is" "$wrote" "$(tagged v1.1.0)"

printf 'name: y\nversion: 1.1.0\n' > version.txt && git commit -qam "same version, other line"
git push -q origin :refs/tags/v1.1.0 && git tag -d v1.1.0 > /dev/null
tag_version
expect "another change of the file does not move the tag" "$wrote" "$(tagged v1.1.0)"

new_repository back
commit_version 1.1.0 first
commit_version 1.2.0 tried
commit_version 1.1.0 "back to it"
tag_version
expect "a version taken back up is tagged where it came back" "$(git rev-parse HEAD)" "$(tagged v1.1.0)"

new_repository merged
commit_version 1.0.0 old
git checkout -q -b work && commit_version 1.1.0 "on a branch"
git checkout -q dev && echo x > other.txt && git add other.txt && git commit -qm "meanwhile"
git merge -q --no-ff -m "merge" work
tag_version
expect "a version that came with a merge is tagged on the merge" "$(git rev-parse HEAD)" "$(tagged v1.1.0)"

new_repository lines
printf 'min-version: 9.9.9\nversion: 1.1.0\n' > version.txt
git add version.txt && git commit -qm "two lines"
tag_version
expect "a line that only ends as the version's is not read" "$(git rev-parse HEAD)" "$(tagged v1.1.0)"

cd "$work/writer" && git push -q origin dev :refs/tags/v1.1.0
git clone -q --depth 1 -b dev "file://$work/writer.git" "$work/shallow" 2> /dev/null && cd "$work/shallow"
if tag_version; then code=0; else code=$?; fi
expect "a clone without its history fails" 1 "$code"
expect "and tags nothing" "" "$(tagged v1.1.0)"

cd "$work/writer"
commit_version 1.2.0-beta "not a release"
if tag_version; then code=0; else code=$?; fi
expect "a version that is not three numbers fails" 1 "$code"

commit_version 1.3.0 "origin gone"
git remote set-url origin "$work/nowhere.git"
if tag_version; then code=0; else code=$?; fi
expect "an origin that does not answer fails" 1 "$([ "$code" != 0 ] && echo 1)"
expect "and leaves no tag behind" "" "$(git tag -l v1.3.0)"

exit "$failed"
