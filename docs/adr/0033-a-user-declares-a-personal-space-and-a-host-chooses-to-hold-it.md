# A user declares a personal space, and a host chooses to hold it

**Status:** Proposed (2026-12-15). Follows the pattern of [0030](0030-build-time-requested-desktops.md):
the user declares something, the bind publishes it read-only, and the host decides what to provide.

A fleet user wants one git-annex **personal space**: a body of files they keep as ordinary folders on
their own machines (through the annex drive's FUSE space view), with a copy on a fleet host and,
optionally, in the drive's web UI. Today the user cannot say this anywhere.
- `user.nix` is closed ([0010](0010-user-declares-session-shapes.md)), and a space is not a session
  shape, so it cannot be a mode parameter.
- Features ([0008](0008-features-are-atomic-and-privileged.md)) are group memberships only, so
  "hold my space" cannot be a feature.

The alternative was plain host config beside the bind, as weedySeadragon does for eyeofalligator.
That means the user never declares the space; the operator writes it twice, once per repo.

## Decision

**A user may declare one personal space in `user.nix`, as `contract.space`. `bindContractUsers`
publishes, read-only, which bound users declared one. Each host decides, at its own bind, whether
to be that space's space host.**

- **What the user declares:** the space exists (`contract.space.enable`), and the public keys
  of the devices that may work on it natively (`contract.space.deviceKeys.<device>`). Nothing
  else. A device key is not a login key: a host accepts it only through a forced command pinned
  to that user's spaces, so a laptop's space key can never open a shell.
- **What the host decides:** whether it holds the copy, the quota, the copies and retention, and
  whether it also offers the space in the drive's web UI. Each of these costs the host disk or
  exposure, so each is a host decision, like every power ([0006](0006-identity-describes-a-person.md)).
  The user's declaration never names a host.
- **What the contract does not do:** create repos, run services or check keys. It publishes the
  declaration; the host's own modules act on it, as with requested desktops.
- **One space for now.** A list can come later; the field is shaped so that `space` can become
  `spaces.<name>` without changing what a single space means.

## Consequences

- The published index gains a field, which is breaking on the 0.x line, so this ships as a minor
  release (`feat!`, v0.4.0), with a conformance test like `requested-desktops.nix`.
- Users without a host account (people who only sign in to apps) have no `user.nix`. Their
  spaces stay declared by the operator in the fleet's own registry.
- The annex drive's side of this is its ADR-0006 and an amendment to its ADR-0002.
