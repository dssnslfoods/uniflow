#!/usr/bin/env bash
# Fail if a branch edits an existing migration, or adds one that is not newer than
# every migration on the base branch (`supabase db push` would reject or skip it).
set -euo pipefail

BASE="${1:-origin/main}"
DIR=supabase/migrations
cd "$(git rev-parse --show-toplevel)"

changed="$(git diff --name-only --no-renames --diff-filter=MD "$BASE...HEAD" -- "$DIR")"
if [ -n "$changed" ]; then
  echo "Existing migrations must not be edited, renamed or deleted. Add a new file instead:"
  echo "$changed"
  exit 1
fi

version() { basename "$1" | cut -d_ -f1; }
latest="$(git ls-tree --name-only "$BASE" "$DIR/" | sed 's|.*/||' | cut -d_ -f1 | sort | tail -1)"
failed=0
while IFS= read -r f; do
  [ -n "$f" ] || continue
  if [[ ! "$(version "$f")" > "$latest" ]]; then
    echo "$f must be newer than $latest (latest on $BASE). Rename it with a current timestamp."
    failed=1
  fi
done <<< "$(git diff --name-only --no-renames --diff-filter=A "$BASE...HEAD" -- "$DIR")"

dup="$(ls "$DIR" | cut -d_ -f1 | sort | uniq -d)"
if [ -n "$dup" ]; then echo "Duplicate migration versions: $dup"; failed=1; fi
exit $failed
