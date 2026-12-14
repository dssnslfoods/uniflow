#!/usr/bin/env bash
# Build and deploy exactly what is on origin/main, never the local working tree.
# Usage: deploy-hosting.sh [--dry-run]
# FIREBASE_ACCOUNT=<email> selects the Firebase login to deploy with.
set -euo pipefail

DRY_RUN=0
case "${1:-}" in
  '') ;;
  --dry-run) DRY_RUN=1 ;;
  *) echo "Unknown option: $1"; exit 2 ;;
esac

ROOT="$(git rev-parse --show-toplevel)"
ENV_FILE="$ROOT/apps/web/.env.local"
[ -f "$ENV_FILE" ] || { echo "Missing $ENV_FILE"; exit 1; }

git -C "$ROOT" fetch --quiet origin main
SHA="$(git -C "$ROOT" rev-parse origin/main)"

passed="$(cd "$ROOT" && gh api "repos/{owner}/{repo}/commits/$SHA/check-runs" \
  -q '[.check_runs[] | select((.name == "web" or .name == "db") and .conclusion == "success") | .name] | unique | length')"
[ "$passed" = 2 ] || { echo "CI has not passed on origin/main ($SHA). Not deploying."; exit 1; }

TMP="$(mktemp -d)"
trap 'git -C "$ROOT" worktree remove --force "$TMP/main" >/dev/null 2>&1 || true; rm -rf "$TMP"' EXIT
git -C "$ROOT" worktree add --quiet --detach "$TMP/main" "$SHA"
cp "$ENV_FILE" "$TMP/main/apps/web/.env.local"

cd "$TMP/main"
pnpm install --frozen-lockfile
pnpm typecheck
pnpm build

git fetch --quiet origin main
[ "$(git rev-parse origin/main)" = "$SHA" ] || { echo "origin/main moved during the build. Run again."; exit 1; }

if [ "$DRY_RUN" = 1 ]; then
  echo "Dry run: built $SHA, nothing deployed."
  exit 0
fi
firebase deploy --only hosting --project uniflow-mrp -m "$SHA" ${FIREBASE_ACCOUNT:+--account "$FIREBASE_ACCOUNT"}
echo "Deployed $SHA"
