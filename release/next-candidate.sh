#!/usr/bin/env bash
# The release candidate tag generate-release-candidate.yml cuts for one component on the checked-out head of main.
#
#   bash release/next-candidate.sh <component> <release tag prefix> <path>...
#
# Prints rc-<component>-v<version>-<short hash> when a candidate is due; otherwise prints nothing and says why on
# stderr. git-cliff gets the next version from the conventional commits that change the component's paths since its
# newest release tag (cliff.toml: feat: minor, fix or perf: patch, a breaking change: major; nothing else releases).
# GIT_CLIFF overrides the git-cliff command (default: npx --yes git-cliff@2.14.2).
set -euo pipefail

component=$1
prefix=$2
shift 2
paths=("$@")
read -ra cliff <<< "${GIT_CLIFF:-npx --yes git-cliff@2.14.2}"
config="$(dirname "$0")/../cliff.toml"

include=()
for path in "${paths[@]}"; do
  if [ -d "$path" ]; then include+=(--include-path "$path/**"); else include+=(--include-path "$path"); fi
done
pattern="^${prefix}[0-9]+\.[0-9]+\.[0-9]+$"
last=$(git tag --list "${prefix}*" --sort=-v:refname | awk -v p="$pattern" '$0 ~ p && !found { print; found = 1 }')
# Content, not commits: a change and its revert leave the component as it was released, but git-cliff still counts
# the change (the revert is not a conventional commit) and would bump to a release identical to the last one (#174).
if [ -n "$last" ] && git diff --quiet "$last" HEAD -- "${paths[@]}"; then
  echo "nothing cut: $component is unchanged since $last" >&2
  exit 0
fi

# Each revert since the last release cancels the commit it reverts, so that a ci: commit on a shared path (Makefile,
# .github/workflows) after a change and its revert does not bring the change's bump back. A revert is a commit whose
# subject starts with "revert" or "Reapply" (git's subject for a revert of a revert); the commits it reverts are the
# commits since the last release that its message names as git revert does ("This reverts commit <hash>."), as this
# repo's revert messages do ("Revert <hash> ..."), or in parentheses in its subject. Newest first, a revert counts
# only while nothing newer reverts it: reverting a revert brings the change back.
range=HEAD
if [ -n "$last" ]; then range="$last..HEAD"; fi
since=$(git rev-list "$range")
edges=$(
  git log --format='%H %s' "$range" | while read -r sha subject; do
    case $subject in
      [Rr]evert* | Reapply*)
        tokens=$({
          git log -1 --format=%B "$sha" | grep -oE '[Rr]everts? (commit )?[0-9a-f]{7,40}\b'
          grep -oE '\([0-9a-f]{7,40}\)' <<< "$subject"
        } | grep -oE '[0-9a-f]{7,40}' || true)
        for token in $tokens; do
          reverted=$(git rev-parse -q --verify "$token^{commit}" 2> /dev/null) || continue
          if grep -qx "$reverted" <<< "$since"; then echo "$sha $reverted"; fi
        done
        ;;
    esac
  done
)
skip=()
while read -r sha; do
  skip+=(--skip-commit "$sha")
done < <(awk 'NF == 2 && !($1 in cancelled) { cancelled[$2] = 1; skip[$1] = 1; skip[$2] = 1 }
  END { for (s in skip) print s }' <<< "$edges")

# --unreleased: bump from the newest release tag. Without it, git-cliff drops a release whose commits are all
# skipped types (test:, ci:, ...) and, with nothing to bump, prints the release before it: worker-v0.30.0
# after worker-v0.30.1, so an RC with a version that was released already.
next=$("${cliff[@]}" --config "$config" --unreleased --bumped-version --tag-pattern "$pattern" "${include[@]}" \
  ${skip[@]+"${skip[@]}"})
if [ "$next" = "$last" ]; then
  echo "nothing cut: no feat, fix, perf or breaking change in $component since $last" >&2
  exit 0
fi
rc="rc-$component-v${next#"$prefix"}-$(git rev-parse --short HEAD)"
if git rev-parse -q --verify "refs/tags/$rc" > /dev/null; then
  echo "nothing cut: $rc was tested before; a fix on main makes the next one" >&2
  exit 0
fi
echo "$rc"
