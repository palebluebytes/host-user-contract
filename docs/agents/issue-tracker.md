# Issue tracker: Forgejo

Issues and PRDs for this repo live on the private forge, as issues on
[`inkpotmonkey/host-user-contract`](https://forge.palebluebytes.space/inkpotmonkey/host-user-contract/issues).
Use the `gt` CLI (gitea-cli, the successor to `tea`) for all operations. It is the developer's own,
not the dev shell's: the `users` repo's `forge-cli` module wraps it and logs it in through the
environment (`GITEA_INSTANCE_URL`, `GITEA_TOKEN` read from the vault, and `GITEA_INSTANCE_SSH_HOST`
so it recognises the clone's `ssh://…:2222` remote), so there is no `gt auth` login to look for.
The forge is tailnet-only.

The forge is the contract's home: the source of truth for code and issues. GitHub
`palebluebytes/host-user-contract` is a **push mirror** — consumers keep pinning
`github:palebluebytes/host-user-contract`. CI runs on the forge's own runners and the mirror runs
none (see [`AGENTS.md`](../../AGENTS.md) § Verifying a change). The tracker was imported from GitHub with
**every issue number preserved**, so a `#NNN` in a commit message or ADR still means the same
ticket. GitHub is no longer the tracker; do not file there.

## Conventions

- **Create an issue**: `gt issue create --title "..." --body-file - --label "..." <<'EOF'` … `EOF`.
- **Read an issue**: `gt issue view <number> --comments`. For structured output, add
  `--json <fields>` (`gt schema issue` lists them).
- **List issues**: `gt issue list --state open --label "..." --json number,title,labels`
  (`--state all|open|closed`, `--search` to search).
- **Comment on an issue**: `gt issue comment <number> --body "..."`
- **Apply / remove labels**: `gt issue edit <number> --add-label "..."` / `--remove-label "..."`
- **Close**: `gt issue close <number> --comment "..."`, which posts the comment first.

`gt` infers the repo from the `origin` remote when run inside the clone; elsewhere pass
`--repo inkpotmonkey/host-user-contract`.

## Pull requests as a triage surface

**PRs as a request surface: no.** _(Set to `yes` if this repo treats external PRs as feature
requests; `/triage` reads this flag.)_

Issues and PRs share one number space, so a bare `#42` may be either — resolve with
`gt pr view 42` and fall back to `gt issue view 42`.

## When a skill says "publish to the issue tracker"

Create a forge issue with `gt issue create`.

## When a skill says "fetch the relevant ticket"

Run `gt issue view <number> --comments`.

## Wayfinding operations

Used by `/wayfinder`. The **map** is a single issue with **child** issues as tickets.

- **Map**: a single issue labelled `wayfinder:map`, holding the Notes / Decisions-so-far / Fog body.
- **Child ticket**: Forgejo has **no sub-issue relation**. Add the child to a task list in the map
  body (`- [ ] #<n> <title>`; Forgejo renders it as a progress bar) and put `Part of #<map>` at the
  top of the child body. Labels: `wayfinder:<type>` (`research`/`prototype`/`grilling`/`task`). Once
  claimed, the ticket is assigned to the driving dev.
- **Blocking**: Forgejo's **native issue dependencies**. Add an edge with
  `gt issue edit <child> --add-blocked-by <blocker>`. Read a child's blockers with
  `gt issue view <child> --json blocked_by` (numbers only; check each with `--json state`). A ticket
  is unblocked when every blocker is closed.
- **Frontier query**: list the map's open children (from its task list), drop any with an open
  dependency or an assignee; first in map order wins. The issue list cannot filter on "is blocked",
  so check each candidate's `blocked_by`.
- **Claim**: `gt issue edit <n> --add-assignee inkpotmonkey` — the session's first write.
- **Resolve**: `gt issue close <n> --comment "<answer>"`, then append a context
  pointer (gist + link) to the map's Decisions-so-far.
