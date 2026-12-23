# The greeter's runtime flow: data before code, and a standing seat baseline

**Status:** Accepted (2026-08-20, revised 2026-12-23). The program [0017](0017-greeter-is-a-contract-deliverable.md)
ships; applies [0005](0005-identity-is-inert-data.md)'s ordering.

## The flow

1. **Prompt** — username at the host's front end, then flake URL and password from the broker
   between it and greetd ([0032](0032-the-greeter-brokers-greetds-protocol.md)).
2. **Fetch the source** as data, exactly as a follow fetches it — no registry, no cache to answer
   from — and no flake *output* is evaluated, so no user Nix has run. A stranger typed the URL and
   the helper is root, so the fetch reaches only what anyone could: a remote source over https (or
   `github:`, `gitlab:`, `sourcehut:`) or a path already in the store, and none of the host's
   credentials — no git config, access token, netrc or ssh key. That holds for the input closure
   step 6 fetches as well: the lock is the stranger's too, and neither git nor Mercurial runs ssh
   for it, so a `git+ssh:` or `hg+ssh:` input cannot borrow root's identity, which ssh finds
   through the password database rather than `$HOME`. And it holds for the build's evaluation:
   the posture is added to the uncredentialed configuration, never put in its place, so a
   `fetchTree` on a scheme the lock allows presents no netrc and no access token. Fetching as a separate unprivileged
   user was the alternative; it needs that user admitted to the Nix daemon, which a host restricting
   `allowed-users` would have to arrange by hand.
3. **Select the mode** from the member's published index — data, signed with the rest of the
   tree — by the contract's own kernel ([0013](0013-selection.md),
   [0020](0020-runtime-evaluates-the-kernels.md)). A member with no index has not published, and is
   refused by name.

The rest is the **home-arrival route** a follow runs ([0011](0011-prebuilt-binding-mode.md)), handed
the fetched tree, the selected mode and one fetch attempt, with the greeter's gate:

4. **Verify** the member's signature over the signed tree
   ([0019](0019-host-is-the-trust-anchor.md)) — the route's own step, as on a follow — and hold the
   name to its walk-up record ([0031](0031-a-seat-remembers-its-walk-ups.md)).
5. **Authenticate eval-free** — the gate's `admit`: `jq` the member's `users/<u>/identity.json` and
   verify the password with libc `crypt`. A tree step 4 refuses never has its password compared.
6. **Build** the user's own published home for that mode, under the tier's pinned eval posture —
   the first line of the stranger's Nix ever to run, built by the follow's own build step
   (`contract.homeBuilder`, by default the source's own contractPackage), which fetches the input
   closure first, and is the one place the tier is checked. The home is rooted against garbage
   collection.
7. **Provision** — the gate's `provision`: fully realize the account. Then the route activates the
   home, applies program scope ([0016](0016-program-scope.md)) and records provenance, as for a
   follow, and the session starts.

Fetching the input closure before the build is what makes step 6 coherent: a restricted eval cannot
reach the network, so every locked input must already be a store path. *Fetch as data, then build restricted* mirrors
*authenticate as data, then run code*.

An account the seat declares takes none of these steps: its home is followed, and at most its first
one is waited for ([0032](0032-the-greeter-brokers-greetds-protocol.md)).

## Tiers are a parameter, not a fork

The greeter classifies a flake URL into a trust **tier**, and the tier sets knobs — eval strictness,
build limits, home persistence — rather than selecting a code path.

- **Tier 1 — semi-trusted (own identities). Built.** The repo is signed by a host-pinned key. The
  threat is *"my own repo is buggy or stale"*, not adversarial: restricted eval guards accidents,
  builds use the normal daemon sandbox, and the home is persisted. Signing is
  **authenticity and integrity, not safety** — a signed config can still be buggy, so the eval
  posture still applies.
- **Tier 2 — untrusted (anyone). Designed for, deferred.** Hardened eval with restricted builtins
  and resource limits, builds under cgroup and closure limits, and an ephemeral account wiped on
  logout. This is research-grade and explicitly out of scope to build; the design only has to leave
  the knobs where Tier 2 can turn them up.

The question the tier split answers honestly is *"is this for one's own identities roaming across
one's own hosts, or genuinely anyone?"* The first is a tractable personal-fleet feature; the second
is "run arbitrary strangers' Nix on my hardware".

## No per-login rebuild — a standing seat baseline

NixOS accounts are declarative, but a greeter binds at runtime. It does **not** rebuild the system
per login. Every greeter login receives exactly the safe set, which is statically known at the
host's build time, so the system-side effects are **uniform across all greeter users**. A seat
pre-realizes them once, declaratively: the session stacks, the display binding, and a
`greeter-users` group. Provisioning then materializes the account and **enrolls** it.

**The invariant that keeps it rebuild-free:** safe-set membership requires an effect be uniformly
pre-realizable as a seat capability. Anything needing per-login system mutation is build-time-only,
exactly as privilege already is — so the greeter stays rebuild-free by construction.

Per-login `nixos-rebuild` was rejected, and not on safety grounds: it is privilege-safe and
confinement-safe. It is operationally fragile — it mutates the *global* generation, so one bad login
degrades the seat for everyone; it races concurrent logins; and because the runtime user is not in
the operator's flake, the next operator switch **deletes** them. That is the imperative drift the
contract exists to remove.

## Provisioning fully realizes the account

A greeter user is never built into the system, so the build-time realization never runs for them. If
provisioning did no more than `useradd`, the account would have no password — PAM lockout, so a
persisted user could not unlock a screen locker — no keys, no description, and none of its groups.
That would break the promise that a greeter-bound user realizes identically to an operator-bound
one.

So provisioning sets the same hash the auth step already verified, installs the keys, sets GECOS,
adds the session's groups and enrolls the account in the baseline. **Account realization and home
activation both complete before the session starts.**

It provisions only accounts that are its own. An account that already exists is touched only if it
carries the seat's `greeter-users` marker — a walk-up returning. Root, a service account, or an
account the host declares is refused by name, so a repo claiming that name cannot hand it a new
password, groups or keys. A returning walk-up's own account is protected the same way from a tree
that is not theirs to publish — an older one, or one signed by another key
([0031](0031-a-seat-remembers-its-walk-ups.md)).

## Consequences

- **Scope is single-seat personal machines.** greetd serializes the seat, so greeter logins never
  overlap, and a logout→login transition is an ordinary display-server handoff.
- **The contract ships no compositor.** A default one would be heavy, opinionated, and would force a
  desktop on every seat — the session backend is a host binding
  ([0021](0021-display-server-agnostic.md)).
- **Runtime provisioning is genuinely novel work.** A greetd greeter that evaluates a flake and
  provisions an account at login does not exist off the shelf.

## Considered alternatives

- **Build the untrusted tier first** — rejected: research-grade sandboxing would gate the useful
  feature indefinitely.
- **Build only the semi-trusted case** — rejected: cheap now, but it bakes "trusted" into the
  mechanism, so adding strangers later is a rewrite rather than a knob.
- **Account and home only, no system-side effect** — viable today, since logind hands the active
  session its device ACLs, but silently lossy the moment a session shape needs a group. The standing
  baseline subsumes it without a rebuild.
