#!/usr/bin/env bash
# Push the migrations that are on origin/main to the hosted Supabase project,
# never the local working tree. Without --apply it only lists what would run.
set -euo pipefail

REF=jsixbvqqkxgbcjpefybk
APPLY=0
case "${1:-}" in
  '') ;;
  --apply) APPLY=1 ;;
  *) echo "Unknown option: $1"; exit 2 ;;
esac

ROOT="$(git rev-parse --show-toplevel)"
LINK="$ROOT/supabase/.temp"
[ "$(cat "$LINK/project-ref" 2>/dev/null || true)" = "$REF" ] \
  || { echo "This folder is not linked to $REF. Run: supabase link --project-ref $REF"; exit 1; }

git -C "$ROOT" fetch --quiet origin main
SHA="$(git -C "$ROOT" rev-parse origin/main)"

passed="$(cd "$ROOT" && gh api "repos/{owner}/{repo}/commits/$SHA/check-runs" \
  -q '[.check_runs[] | select((.name == "web" or .name == "db") and .conclusion == "success") | .name] | unique | length')"
[ "$passed" = 2 ] || { echo "CI has not passed on origin/main ($SHA). Not pushing."; exit 1; }

TMP="$(mktemp -d)"
trap 'git -C "$ROOT" worktree remove --force "$TMP/main" >/dev/null 2>&1 || true; rm -rf "$TMP"' EXIT
git -C "$ROOT" worktree add --quiet --detach "$TMP/main" "$SHA"
mkdir -p "$TMP/main/supabase/.temp"
cp -R "$LINK/." "$TMP/main/supabase/.temp/"
cd "$TMP/main"

echo "origin/main $SHA"
supabase db push --dry-run

if [ "$APPLY" = 0 ]; then
  echo "Nothing was pushed. After the owner approves, run again with --apply."
  exit 0
fi

git fetch --quiet origin main
[ "$(git rev-parse origin/main)" = "$SHA" ] || { echo "origin/main moved. Run again."; exit 1; }
supabase db push --yes
supabase migration list
