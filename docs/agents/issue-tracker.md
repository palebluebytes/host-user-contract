# Issue tracker: Forgejo

Issues and PRDs for this repo live on the private forge, as issues on
[`inkpotmonkey/host-user-contract`](https://forge.palebluebytes.space/inkpotmonkey/host-user-contract/issues).
Use the `tea` CLI for all operations. It is the developer's own, not the dev shell's: the
`users` repo's `forge-cli` module wraps tea 0.16 and logs it in through the environment
(`GITEA_INSTANCE_URL`, `GITEA_TOKEN`, the token read from the vault), so there is no
`~/.config/tea` login to look for. Older tea cannot open a git worktree
(`does not support extension: worktreeconfig`). The forge is tailnet-only.

The forge is the contract's home: the source of truth for code and issues. GitHub
`palebluebytes/host-user-contract` is a **push mirror** — consumers keep pinning
`github:palebluebytes/host-user-contract`. CI runs on the forge's own runners and the mirror runs
none (see [`AGENTS.md`](../../AGENTS.md) § Verifying a change). The tracker was imported from GitHub with
**every issue number preserved**, so a `#NNN` in a commit message or ADR still means the same
ticket. GitHub is no longer the tracker; do not file there.

## Conventions

- **Create an issue**: `tea issues create --title "..." --description-file - --labels "..." <<'EOF'` … `EOF`.
- **Read an issue**: `tea issues <number> --comments`. For structured output:
  `tea api /repos/{owner}/{repo}/issues/<number>` and `.../issues/<number>/comments`.
- **List issues**: `tea issues list --state open --labels "..." --output json`
  (`--state all|open|closed`, `--keyword` to search).
- **Comment on an issue**: `tea comment <number> "..."`
- **Apply / remove labels**: `tea issues edit <number> --add-labels "..."` / `--remove-labels "..."`
- **Close**: `tea comment <number> "..."`, then `tea issues close <number>`.

`tea` infers the repo from the `origin` remote when run inside the clone; elsewhere pass
`--repo inkpotmonkey/host-user-contract`.

## Pull requests as a triage surface

**PRs as a request surface: no.** _(Set to `yes` if this repo treats external PRs as feature
requests; `/triage` reads this flag.)_

Issues and PRs share one number space, so a bare `#42` may be either — resolve with
`tea pulls 42` and fall back to `tea issues 42`.

## When a skill says "publish to the issue tracker"

Create a forge issue with `tea issues create`.

## When a skill says "fetch the relevant ticket"

Run `tea issues <number> --comments`.

## Wayfinding operations

Used by `/wayfinder`. The **map** is a single issue with **child** issues as tickets.

- **Map**: a single issue labelled `wayfinder:map`, holding the Notes / Decisions-so-far / Fog body.
- **Child ticket**: Forgejo has **no sub-issue relation**. Add the child to a task list in the map
  body (`- [ ] #<n> <title>`; Forgejo renders it as a progress bar) and put `Part of #<map>` at the
  top of the child body. Labels: `wayfinder:<type>` (`research`/`prototype`/`grilling`/`task`). Once
  claimed, the ticket is assigned to the driving dev.
- **Blocking**: Forgejo's **native issue dependencies**. Add an edge with
  `echo '{"owner":"inkpotmonkey","repo":"host-user-contract","index":<blocker>}' | tea api -d @- /repos/{owner}/{repo}/issues/<child>/dependencies`.
  Read a child's blockers with `tea api /repos/{owner}/{repo}/issues/<child>/dependencies`. A ticket
  is unblocked when every blocker is closed.
- **Frontier query**: list the map's open children (from its task list), drop any with an open
  dependency or an assignee; first in map order wins. The issue list cannot filter on "is blocked",
  so check each candidate's `dependencies`.
- **Claim**: `tea issues edit <n> --add-assignees inkpotmonkey` — the session's first write.
- **Resolve**: `tea comment <n> "<answer>"`, then `tea issues close <n>`, then append a context
  pointer (gist + link) to the map's Decisions-so-far.
