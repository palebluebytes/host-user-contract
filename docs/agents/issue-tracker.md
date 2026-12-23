# Issue tracker: Forgejo

Issues and PRDs for this repo live on the private forge, as issues on
[`inkpotmonkey/host-user-contract`](https://forge.palebluebytes.space/inkpotmonkey/host-user-contract/issues).
Every forge operation (create, read, list, comment, label, close, dependencies, PRs) runs through the
forge CLI exactly as the **forge guide** (`~/.claude/forge.md`) gives it; read that guide before the
first forge call. The developer's CLI arrives already logged in. The forge is tailnet-only.

The forge is the contract's home: the source of truth for code and issues. GitHub
`palebluebytes/host-user-contract` is a **push mirror** — consumers keep pinning
`github:palebluebytes/host-user-contract`. CI runs on the forge's own runners and the mirror runs
none (see [`AGENTS.md`](../../AGENTS.md) § Verifying a change). The tracker was imported from GitHub with
**every issue number preserved**, so a `#NNN` in a commit message or ADR still means the same
ticket. File issues and PRs on the forge only.

## Pull requests as a triage surface

**PRs as a request surface: no.** _(Set to `yes` if this repo treats external PRs as feature
requests; `/triage` reads this flag.)_

Issues and PRs share one number space, so a bare `#42` may be either: look it up as a PR first,
then as an issue.

## When a skill says "publish to the issue tracker"

Create an issue on the forge repo above.

## When a skill says "fetch the relevant ticket"

Read the forge issue with its comments.

## Wayfinding operations

Used by `/wayfinder`. The **map** is a single issue with **child** issues as tickets.

- **Map**: a single issue labelled `wayfinder:map`, holding the Notes / Decisions-so-far / Fog body.
- **Child ticket**: Forgejo has **no sub-issue relation**. Add the child to a task list in the map
  body (`- [ ] #<n> <title>`; Forgejo renders it as a progress bar) and put `Part of #<map>` at the
  top of the child body. Labels: `wayfinder:<type>` (`research`/`prototype`/`grilling`/`task`). Once
  claimed, the ticket is assigned to the driving dev.
- **Blocking**: Forgejo's **native issue dependencies** (the child is blocked by its blocker). A
  child's blocker list gives numbers only, so check each blocker's state. A ticket is unblocked
  when every blocker is closed.
- **Frontier query**: list the map's open children (from its task list), drop any with an open
  dependency or an assignee; first in map order wins. The issue list cannot filter on "is blocked",
  so check each candidate's blockers.
- **Claim**: assign the ticket to `inkpotmonkey` — the session's first write.
- **Resolve**: close the ticket with the answer as its closing comment, then append a context
  pointer (gist + link) to the map's Decisions-so-far.
