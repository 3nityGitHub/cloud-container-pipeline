#!/usr/bin/env bash
# Bump the PATCH of version = 'x.y.z' in a Gradle file; print the new version.
set -euo pipefail
f="$1"
cur=$(sed -nE "s/^version *= *'([0-9]+\.[0-9]+\.[0-9]+)'.*/\1/p" "$f")
[ -n "$cur" ] || { echo "No x.y.z version found in $f" >&2; exit 1; }
IFS=. read -r major minor patch <<< "$cur"
new="$major.$minor.$((patch + 1))"
sed -i -E "s/^version *= *'[0-9]+\.[0-9]+\.[0-9]+'/version = '$new'/" "$f"
echo "$new"
