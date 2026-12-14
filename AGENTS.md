# Rules for every developer and AI agent

Several people and AI tools work on this repository. These rules keep GitHub,
the database and the live site in step. Project overview and setup: README.md.

## Before you start
- `git fetch --prune`, then check `origin/main`, open pull requests and other branches
  for work that touches the same files.
- Branch from the latest `origin/main`: one task per branch, small pull requests.
- Do not discard or overwrite uncommitted work that is not yours.
- State the goal, what must not change and how you will test it. If your work
  overlaps someone else's (same files, API, schema, translations or lockfile),
  agree who goes first before editing that part.
- Do only the steps you were authorised to do. Editing, merging, deploying and
  pushing migrations are separate permissions; this file grants none of them.
- Never run `git reset --hard`, `git clean -fd` or stash other people's work.
  Use a separate worktree instead.

## Getting code into main
- Pull requests only. Direct and force pushes to `main` are blocked.
- CI (`web` and `db`) must pass and the branch must be up to date with `main`.
- Run locally first: `pnpm typecheck`, `pnpm build`, `pnpm db:test:local`.
- Never put secrets, `.env*` files or real customer data in the repo. It is public.

## Pull request description
- What changes for users, and any impact on API, database, permissions or settings.
- QA evidence: commit tested, commands run, actual results, what was not tested.
- Release plan: order of migration, functions and web; how to verify; how to roll back.

Read your whole diff before merging. Never turn off CI or branch protection to get
a change through. To undo merged work, open a revert PR; do not rewrite `main`.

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
- After deploying, check the changed screens and the browser console without
  creating real customer data. If something is badly wrong, stop and tell the owner;
  roll back only with approval, after checking the database is still compatible.

## Secrets exposed
Stop, tell the owner privately and have the key revoked or rotated. Do not copy
the value into an issue, pull request or log.

## Handoff report (every task)
State what was not done. Never report a check as passed if it did not run, and
never call a deploy successful because the build or merge succeeded.

```text
Task and what the user will see
Branch / PR
Files changed and impact on others
QA: commands, actual results, not tested
CI and review on the latest commit
Merge: SHA on main, or what is pending
Deploy: target, live version, URL, what was verified
Open items, risks and who does the next step
```
