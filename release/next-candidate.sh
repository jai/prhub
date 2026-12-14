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
config="$(cd "$(dirname "$0")/.." && pwd)/cliff.toml"

include=()
for path in "${paths[@]}"; do
  if [ -d "$path" ]; then include+=(--include-path "$path/**"); else include+=(--include-path "$path"); fi
done
pattern="^${prefix}[0-9]+\.[0-9]+\.[0-9]+$"
last=$(git tag --list "${prefix}*" --sort=-v:refname | awk -v p="$pattern" '$0 ~ p { print; exit }')
# Content, not commits: a change and its revert leave the component as it was released, but git-cliff still counts
# the change (the revert is not a conventional commit) and would bump to a release identical to the last one (#174).
if [ -n "$last" ] && git diff --quiet "$last" HEAD -- "${paths[@]}"; then
  echo "nothing cut: $component is unchanged since $last" >&2
  exit 0
fi
# --unreleased: bump from the newest release tag. Without it, git-cliff drops a release whose commits are all
# skipped types (test:, ci:, ...) and, with nothing to bump, prints the release before it: worker-v0.30.0
# after worker-v0.30.1, so an RC with a version that was released already.
next=$("${cliff[@]}" --config "$config" --unreleased --bumped-version --tag-pattern "$pattern" "${include[@]}")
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
