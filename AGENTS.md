# Rules for every developer and AI agent

Several people and AI tools work on this repository. These rules keep GitHub,
the database and the live site in step. Project overview and setup: README.md.

## Before you start
- `git fetch --prune`, then check `origin/main`, open pull requests and other branches
  for work that touches the same files.
- Branch from the latest `origin/main`: one task per branch, small pull requests.
- Do not discard or overwrite uncommitted work that is not yours.

## Getting code into main
- Pull requests only. Direct and force pushes to `main` are blocked.
- CI (`web` and `db`) must pass and the branch must be up to date with `main`.
- Run locally first: `pnpm typecheck`, `pnpm build`, `pnpm db:test:local`.
- Never put secrets, `.env*` files or real customer data in the repo. It is public.

## Database
- Migrations are append-only: never edit, rename or delete one that is on `main`.
  Add a new file with a current timestamp (`bash scripts/check-migrations.sh`).
- Never change the hosted schema from the Supabase dashboard or SQL editor.
- The hosted project holds live data. Push migrations only with `pnpm db:push`
  (lists what would run) and, after the owner approves, `pnpm db:push --apply`.
  Both use the latest `origin/main`; never run `supabase db push` from your working folder.
- Deploy Edge Functions only from an up-to-date `main` with no local changes,
  and only with the owner's approval.

## Deploying the web app
- Only with `pnpm deploy:hosting`. It builds the latest `origin/main` in a clean
  worktree and refuses if CI has not passed.
- Never run `firebase deploy` from your working folder.
- Before deploying, check what is live: https://uniflow-mrp.web.app/version.json
  (commit and UTC time, written by `pnpm deploy:hosting`). A missing file means
  someone deployed another way: tell the owner.
- If a change needs a migration or function, deploy those before the web app.
