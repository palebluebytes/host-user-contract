# A user may exclude a system, per mode

**Status:** Accepted (2026-11-29). Extends [0010](0010-user-declares-session-shapes.md); refines
the home matrix of [0012](0012-homes-are-keyed-by-mode.md) and the bind refusals of
[0013](0013-selection.md). Scoped by [0028](0028-only-bindable-systems.md).

The home matrix is per **system**: a row says what every seat on that system cannot run, for every
user at once. But whether a home *builds* on a system is a fact about the **home**. Picture a
graphical home that names an x86-only package beside a terminal home that builds anywhere, in a
users repo whose other members are fine on that system. The repo had no way to say it: subtract
the mode for everyone, or watch one user's home-eval check fail.

## Decision

**Each mode's declaration takes `excludedSystems`: the systems that mode's home cannot be built
for.**

```nix
contract.gui = {
  enable = true;
  configuration = ./gui.nix;
  excludedSystems = [ "aarch64-linux" ];
};
```

- **Per mode**, for the reason `configuration` is per mode. A home is built per mode, and it is
  that content that fails to build.
- **Subtractive**, like a matrix row and for the same reason. A list of the systems a home *cannot*
  build for keeps a fleet that adds a system building this user there by default. A list of the
  systems it *can* build for would drop the user from the new system without a word.
- **Only bindable systems**, by [0028](0028-only-bindable-systems.md)'s predicate. Naming a Mac is
  refused: it excludes nothing the contract would build.
- **Configured on a disabled mode, it is dead data**, refused by the existing dead-data guard like
  any other setting of a mode that is never built.

## What it narrows, and what it does not

It narrows what is **built**, never what the user **runs in**.

- `mkContractFleet` builds a member for `row ∩ enabled − excluded(system)`.
- `mkContractHome` and `mkContractUser` refuse to build or publish an excluded mode on that system.
  A producer below the fleet cannot publish a home the user has disowned.
- The binding index keeps `modes` exactly as the user declared them, and gains `excludedModes`: the
  modes the user runs in but excluded on this system.

The index carries the exclusion explicitly because of the trap [0013](0013-selection.md) already
guards against. Suppose a host runs `gui`, the user runs `gui`, and nothing was built here.
Selection would fall back to the floor and activate a terminal home on a graphical seat with no
message. The matrix-subtraction refusal exists to stop exactly that. Without `excludedModes`, an
exclusion would trip the same refusal and blame the **matrix**, sending the reader to edit a row
that took nothing away.

So `bindContractUser` now has three distinguishable refusals for a mode both sides want:

1. **excluded by the user**: names the user, the mode and the system. The fix belongs to the users
   repo, or to whoever chose to seat this user on that system.
2. **subtracted by the matrix**: unchanged.
3. **no mode in common**: selection's own, unchanged.

The exclusion is checked first. When both could apply, the user's own statement is the more
specific cause. An index baked before this record has no `excludedModes` and reads as excluding
nothing, which is what it meant.

The greeter refuses in the same three ways. Its index probe hands the evaluator the entry's
`modes`, `excludedModes` and built `contractPackages` names unchanged, and the evaluator runs these
same guards before selecting ([0020](0020-runtime-evaluates-the-kernels.md)). Subtracting the
exclusions in the greeter's shell and selecting over what was left would have quietly given a walk-up
user the floor on a graphical seat, the exact failure the guards exist to refuse.

## Why the user, and not the matrix

The matrix is the fleet's topology: what a system's seats can run. An exclusion is the user's own
knowledge of their own content. Putting it in the matrix would make a users repo state a per-user
fact in a per-system table. It would also stop being liftable: lift the user into their own repo,
and the fact would have to be found and re-stated there rather than travelling with the directory.

## Considered alternatives

- **One per-user `excludedSystems`, not per mode.** Rejected: the case that motivates this is a
  graphical home that does not build beside a terminal home that does. A per-user list would remove
  the terminal home too. A user excluding a system for every mode writes it once per mode, which is
  honest about what fails.
- **A per-user column in the matrix.** Rejected for the liftability reason above.
- **Drop the mode from `modes` on that system.** Rejected: the bind would then lose the fact it
  needs to refuse, and a graphical seat would silently get the floor.
