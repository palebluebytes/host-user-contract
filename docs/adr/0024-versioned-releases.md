# The contract has one version; compatibility is by major release

**Status:** Accepted (2026-08-21); amended 2026-12-10 (#139), when the release job moved from
release-please on GitHub to knope on the forge runner.
It records a commitment to *consumers* — that this repo publishes
a changelogged, tagged surface — and settles what a version means here: there is exactly **one**, it
is what the release job computes from commit types, and it is also what a manifest declares and what
a bind refuses a mismatch on.

## The problem a release version solves here

A flake consumer already gets byte-exact reproducibility from `flake.lock`. The lock pins a revision
hash whether or not a tag ever exists, so a semver tag buys **nothing mechanically**. What it buys
is legible intent, and the repo had no way to express it: `nix flake update` either kept working or
did not, and the only account of why was `git log`.

That gap is not hypothetical. [0014](0014-producer-surface.md) and [0015](0015-consumer-surface.md)
landed as a breaking rewrite of the producer and consumer surfaces, and every consumer pinned to
`main` — including this project's own reference fleets — took the break with no announcement
attached.

So the deliverable is the **CHANGELOG**, and the tag is a cheap by-product of producing one.

## The decision

Conventional Commits on `main` drive the release job, which keeps a standing release PR carrying
the computed bump and the generated changelog, and tags the release when that PR merges. The
version itself lives in [`version.nix`](../../version.nix) — one annotated line the job rewrites.
The tool is [knope](https://knope.tech), configured in `knope.toml`, run by
`.forgejo/workflows/release.yml` on the forge runner; see
[the tool below](#the-release-job-is-knope-on-the-forge-runner) for why.

### The version's compatibility digit means "breaking", and nothing else

Pre-1.0 a breaking change bumps the **minor** — the minor stands in for the major until 1.0 — and
an ordinary `feat:` bumps the **patch**. (Under release-please these were its
`bump-minor-pre-major` and `bump-patch-for-minor-pre-major` knobs; knope does both by default.)

The feature-as-patch rule was rejected at first, on the grounds that rendering every feature as a patch
understates it. That reasoning was wrong once the version became load-bearing: the compatibility
digit has to mean *breaking* and nothing else, or a feature that breaks nothing would invalidate
every published package. **The version answers "can I still use this?"; the CHANGELOG answers "what
changed?"** Those are different questions and the changelog is the one that lists features.

So, concretely — pre-1.0: `fix:`/`feat:` → patch, `feat!:` → minor. From 1.0: `fix:` → patch,
`feat:` → minor, `feat!:` → major.

### One version, and why it also gates the manifest

The contract has **one** version: `version.nix`. A manifest declares it, and a bind refuses a
manifest that is not compatible with it. There is deliberately no second, narrower "wire format"
counter over the manifest's field set.

A field-set counter was built first and then removed, because it **gates the wrong thing**. The
producer↔consumer agreement is not four JSON fields — it is also what `activate` expects, what
`accountPlan` computes, which groups a mode confers, and how the realization reads an account. A
counter over the manifest's shape sees none of that, so a host several releases ahead of the producer
that baked a home passes the check while running realization code the home was never built against.

### Compatibility is by major version, so releases do not invalidate published packages

A manifest is accepted when it shares this contract's **compatibility line** — semver's caret rule,
the leftmost non-zero component:

| producer | consumer | line | |
| --- | --- | --- | --- |
| `1.2.0` | `1.9.3` | `1` | accepted |
| `1.9.3` | `2.0.0` | `1` vs `2` | refused |
| `0.3.1` | `0.3.9` | `0.3` | accepted |
| `0.3.9` | `0.4.0` | `0.3` vs `0.4` | refused |

**A package built by an older contract keeps working until a major release.** A fix, a feature or a
docs typo moves the patch and invalidates nothing — which is what makes it acceptable that every
`feat` and `fix` cuts a release. (A `docs`, `perf` or `refactor` commit is listed in the changelog
but cuts none on its own: knope bumps only for a fix, a feature or a break. release-please also
released on those; nothing here depended on it.)

An exact-match gate was implemented before this and rejected: it made every release, including a
docs typo, refuse every already-published package. It is only defensible if you never intend to keep
compatibility, and this contract does — up to a major release.

**The discipline this requires** is the flip side of the guarantee: **changing the manifest's field
set is a breaking change and must be committed as one** (`feat!:` or a `BREAKING CHANGE:` footer).
That is what moves the compatibility line and refuses the packages the change would otherwise
mis-read. Add a field quietly under `fix:` and old packages will be accepted by a reader that
expects it. `manifest.nix` says so at the point of the decision, and AGENTS.md says so where commits
are written.

A host's `users.inputs.contract.follows = "contract"` (which `examples/fleet` writes) keeps the
pin's reading in step, but not a followed home's ([0011](0011-prebuilt-binding-mode.md)): the host
builds that from the source's own lock, so its manifest is written by the contract the *source*
pins. A user stays on a host's line by updating their own contract and publishing again; a host on
a newer line refuses the home by name until they do, and keeps the one the account runs.

### The release job keeps the fixtures in step, and the check fails loudly if it does not

`conformance/contract-package.nix` byte-compares the two committed fixture manifests against
`writeManifest`'s output, to attest the fixtures are generated rather than hand-typed. Those
manifests must also carry the *live* version, or `readManifest` would refuse them and every bind
test would fail. So the version inside them has to move on every release.

`knope.toml`'s `versioned_files` therefore names `version.nix`, both fixture manifests and every
committed `published.json` (whose `version` `readPublished` gates on the same way), each by a regex
over its version string. All of them move in the same release PR. A regex replaces only the
digits, so the compact fixture manifests stay byte-identical to `writeManifest`'s output and the
pretty-printed indexes keep their layout.

If the release job ever fails to update one of them, the equality assertion fails on `main`. That
is a loud, self-correcting failure — a red build and one regeneration command — rather than a silent
drift, which is why the attestation is worth keeping in this shape. knope adds a second guard: it
reads the version from every file it moves and refuses to run when they disagree.

### The release job is knope on the forge runner

Until 0.2.0 the job was [release-please](https://github.com/googleapis/release-please) on GitHub.
It edits GitHub directly, and GitHub became a push mirror of the forge (Forgejo): a mirror must not
originate branches, tags or PRs, because the next mirror push deletes them. So the job moved to the
forge's Forgejo Actions runner (#139), and with it to [knope](https://knope.tech), which speaks
Forgejo through its Gitea API and is the tool the operator's other forge repo chose for the same
job. It keeps every rule above:

- **The bump.** Before 1.0 knope bumps a break as the minor and a `feat:` as the patch, which is
  this record's rule without configuration. Proven by a dry run over the commits since 0.2.0, which
  hold two `feat!:` commits: it computes 0.3.0, what release-please would have.
- **One version, moved together** — `versioned_files`, as above.
- **A generated `CHANGELOG.md`.** Breaking changes, features and fixes, plus `perf`, `refactor` and
  `docs` as extra sections; `test`, `chore`, `ci`, `build` and `style` stay out. knope writes a
  plainer heading (`## 0.3.0 (date)`, no compare link) under release-please's old sections.
- **A tag.** Merging the release PR makes the next push to `main` tag `v<version>` on the commit that
  set it; the tag reaches GitHub through the push mirror. Only a tag, with no Forgejo release: the
  forge has Releases switched off everywhere, and the notes are `CHANGELOG.md`. release-please's tags were
  `host-user-contract-v<version>`, which knope cannot read; the job aliases them to `v<version>`
  inside its own clone, so no old release is re-tagged on the forge.

Three knope gaps are covered by the job, not by configuration. Its `Release` step makes a forge
release, which this forge refuses, so the job tags with plain git instead. Its `CreatePullRequest` step finds an
existing PR by GitHub's `owner:branch` head filter, which Forgejo does not understand, so
`ci/release-pr.sh` opens or updates the PR instead. And `prepare-release` exits non-zero when
nothing is releasable, which the job treats as success.

The job runs as a `release-bot` user, through the `RELEASE_TOKEN` secret: a token with write access
to this repository. Run by hand, it is a dry run by default.

### There is no `stateVersion`, and that is a decision

NixOS and home-manager carry a version this repo does not: `system.stateVersion` /
`home.stateVersion`, which marks the generation of *stateful defaults* a deployment was created
under. It is set once at install and never moves on its own — genuinely a third thing, neither a
release number nor a compatibility gate.

The contract does not have one because it owns no stateful data.
[0023](0023-no-classification-of-home-content.md) already refuses to look inside a home, and
`mkContractHome` takes `stateVersion` and passes it straight to home-manager, which owns that
concept. Recorded because a NixOS-native reader will look for it, and "delegated" is an answer where
"absent" would look like an oversight.

### The README still pins `main`

Tags exist and can be pinned, but the recommended pin stays `main` + `flake.lock`. Under `0.x` with
breaking-as-minor, pinning a tag obliges a consumer to hand-bump on every feature as well as every
break, and this contract's known consumers are the same author's fleets. Revisit at 1.0.

## What was rejected

**Keeping the annotated line inside `flake.nix`.** Tried first, and it works right up until anything
other than the flake needs the value. `manifest.nix` does, and it cannot get there: a flake's outputs
are not an importable expression, and threading a second parameter through `kit.nix` is barred
because the greeter re-imports `kit.nix` at runtime with only `lib` in hand
([0020](0020-runtime-evaluates-the-kernels.md)) — a second parameter would break a seat at login. So
the version lives in a plain `version.nix` that both `flake.nix` and `manifest.nix` import. (`nixfmt`
was checked against the annotation: it round-trips unchanged, so the formatter and the bot do not
fight.) There is no `version.txt`: knope reads the version from the files it moves, and refuses to
run if they disagree.

**An exact-version gate.** Implemented before the compatibility rule, on the premise that this
contract owes nobody backward compatibility. It does — up to a major release — and an exact match
turns every routine release, a docs typo included, into a refusal of every published package. The
compatibility line keeps the broad gate while making the promise a consumer can actually plan
around.

**A separate manifest "wire format" version.** Built first, then removed. It looked right — a small
integer, moved by hand when the field set moves, unaffected by release churn — and it survives in
git history. It fails because it is *narrower than the agreement it guards*: it can only detect
changes to the fields it counts, so it silently permits exactly the mismatch that matters most, a
host and a producer on different contract revisions whose manifests happen to have the same shape.
Two versions also cost two explanations everywhere — in this record, in `CONTEXT.md`, in
`manifest.nix`'s header — and the amount of prose needed to keep them apart was itself the argument
against them.

**An advisory release-drift warning** (after home-manager's `home.enableNixpkgsReleaseCheck`), built
alongside the two-version design and removed with it. Once the release version *is* the gate, a
warning about release drift can only fire where the assert has already passed — which is nowhere.

**Stamping the version into `diagnostics.nix`.** That module owns what the contract says when it
*refuses* ([its whole point](../../diagnostics.nix) is that a refusal reads the same way every
time), and `check-kit.nix` asserts against those strings. A version in an error message would be
noise in the one place the reader has already lost, and churn in the assertions.

**Versioning `examples/users` and `examples/fleet` separately.** They are separate flakes, so the
tooling could. But [0022](0022-oracle-and-reference-fleets.md) frames them as oracles for the
contract, not independently consumable products, and giving them version numbers would imply a
consumer contract they do not offer. One version, root only.

**Gating the release PR on the CI matrix.** CI on the forge reports and gates nothing (palimpsest
ADR-0054): the x86 lane is a laptop that may be off for days, and the release PR edits only
`CHANGELOG.md`, `version.nix` and the version fields of committed JSON, which the checks compare
against the version they read. The checks run on the PR like any other; a red one is a signal, not a
lock.

**Calendar versioning (`26.11`), to match the ecosystem.** nixpkgs (`.version`) and home-manager
(`release.json`) both do it, and home-manager has *no git tags at all* — consumers pin the
`release-25.11` **branch**. Tempting for idiom, but calendar versions say nothing about breakage,
which is this record's entire purpose. That scheme works for nixpkgs because it comes with a fixed
six-month cadence, release branches and staffed backports; adopting the notation without the
machinery would copy the one part that does not function alone. Release branches are out for the
same reason: `release-0.x` means nothing unless somebody backports into it.

**Starting at `1.0.0`.** Defensible on maturity grounds — 23 prior records and a conformance oracle
is not a `0.x` posture — but the producer and consumer surfaces are still moving, and claiming
stability the repo is not yet holding itself to is the worse error.
