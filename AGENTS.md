# AGENTS.md

Agent-facing configuration for this repo. See `README.md` for what the project is and
`docs/adr/` for the design.

## Dev environment

All dev tools come from `nix develop` (the flake inputs **only nixpkgs**), not from flake
inputs — there is no `treefmt-nix` or `git-hooks.nix`.

- **Work inside `nix develop`** (or direnv).
- **Format with `nix fmt`** before committing — treefmt over the whole tree.
- **Commit from inside the shell** — `.githooks/pre-commit` needs those tools on PATH, and a
  `git commit` from a bare shell is rejected. Via the Bash tool:
  `nix develop --command git commit …`

Detail — the hook's checks, the curated lint config, shell-program conventions:
[`docs/agents/dev-environment.md`](docs/agents/dev-environment.md).

## Verifying a change

"Run everything" is `nix flake check` in **three** targets:

```
nix flake check .                # the contract: synthetic conformance + runtime VMs
nix flake check ./examples/users # the reference user fleet
nix flake check ./examples/fleet # the reference host fleet
```

The two fleets carry their own checks because they need home-manager, which the contract does
not input — so nothing but running all three catches drift between them.
CI walks the same three targets on the forge's own runners: `.forgejo/workflows/checks.yml` runs
`ci/run-checks.sh` once per lane, `aarch64-kvm` (always on) and `x86_64-kvm` (an on-demand laptop,
so its status can sit pending for days). Only the newest commit per ref runs. **CI reports; it
gates nothing**: results are commit statuses, and red on `main` is the signal. The GitHub mirror
runs no CI.

The **`./` prefix is required** on the fleet targets: without it Nix reads `examples/fleet` as a
registry lookup and fails with `cannot find flake 'flake:examples/fleet' in the flake registries`,
which looks like a broken environment rather than a mistyped path.

New files must be **`git add`-ed before `nix flake check` sees them** — a flake only reads the
tracked tree.

## Commits are the changelog

Commit subjects are **load-bearing**, not housekeeping: the release job reads Conventional Commits
on `main` to compute the version bump and generate `CHANGELOG.md` (ADR-0024).

**The release job** is `.forgejo/workflows/release.yml`, running knope from `knope.toml` on the
forge runner. On every push to `main` it keeps one release PR (branch `release`) up to date: the
next version in `version.nix` and every file below, and the new `CHANGELOG.md` section. Merging that
PR (with a merge commit) is the only way to cut a release: the next push tags `v<version>` (only a
tag: the forge has Releases off), and the tag reaches GitHub through the push mirror. To see what the next
release would be, run the workflow by hand (a dry run by default), or locally:
`nix develop --command knope prepare-release --dry-run` (it needs a `v<last version>` tag; the job
aliases release-please's `host-user-contract-v*` tags itself).

- **Only `feat`, `fix` and breaking changes cut a release.** `perf`, `refactor` and `docs` show in
  the changelog but wait for the next release that one of those brings.

- **`type(scope): subject`** — a subject that doesn't parse is silently dropped from the changelog.
- **Mark breaks** with `!` or a `BREAKING CHANGE:` footer. This is load-bearing beyond the
  changelog: a break moves the **compatibility line**, and that is the only thing that makes a host
  refuse an already-published contractPackage. Pre-1.0 a break bumps the minor; a plain `feat:`
  bumps only the patch, because the compatibility digit must mean "breaking" and nothing else.
- **Changing `manifest.nix`'s field set — or `published.nix`'s index fields or signed payload — is
  always a break.** Adding, removing or retyping a field under `fix:` or `refactor:` leaves old
  packages passing a reader that expects the new shape. Commit it as `feat!:`.
- **Visible in the changelog:** `feat`, `fix`, `perf`, `refactor`, `docs`. **Hidden:** `test`,
  `chore`, `ci`, `build`, `style`.
- **Never hand-edit** `CHANGELOG.md`, `version.nix`, or the
  `version` field in `conformance/fixtures/*/contract-manifest.json` and in every committed
  `published.json` (`conformance/fixtures/sources/`, `examples/users/users/`) — the release job owns
  them all and moves them together. The fixtures must track the version because `readManifest` and
  `readPublished` gate on it; if they ever fall behind, the equality checks fail on `main` and one
  regeneration fixes it.
- **A new committed `published.json` goes in `knope.toml`'s `versioned_files`**, or the release
  job leaves it behind at the next version.

## Agent skills

- **Issue tracker** — issues and PRDs live on the forge (`inkpotmonkey/host-user-contract`); forge
  commands come from the forge guide (`~/.claude/forge.md`). GitHub `palebluebytes/host-user-contract`
  is a push mirror; file issues on the forge.
  See [`docs/agents/issue-tracker.md`](docs/agents/issue-tracker.md).
- **Triage labels** — `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`,
  `wontfix`. Each canonical role maps to a label of the same name.
- **Domain docs** — single-context: one `CONTEXT.md` (the glossary) + `docs/adr/` at the root.
  See [`docs/agents/domain.md`](docs/agents/domain.md).
