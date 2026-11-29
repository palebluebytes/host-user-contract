# The contract builds only for systems a seat can bind on

**Status:** Accepted (2026-11-29). Narrows [0012](0012-homes-are-keyed-by-mode.md) and
[0014](0014-producer-surface.md); the system-level counterpart to [0013](0013-selection.md)'s
"refuse rather than degrade".

The question came from a consumer: the operator wants their own home on a MacBook. The users repo's
home matrix accepted `aarch64-darwin` without complaint, and the home it baked evaluated. But it was
wrong in a way nothing reported. `mkContractHome` fixes `home.homeDirectory = "/home/<u>"`, because
that is where the realized account lives, and the baseline asks for a systemd user session. On a Mac
the home lives under `/Users`, there is no systemd, and no account is realized at all.

## Decision

**A system is bindable when `lib.systems.elaborate` parses it as Linux. The contract refuses every
other system at every rung that bakes.**

- `mkHomeMatrix` refuses a row for a non-bindable system, whatever the row says. `{ }` reads as the
  most permissive row there is, and it is refused too.
- `mkContractHome` refuses `pkgs` for a non-bindable system, and `mkContractUser` refuses to
  publish binding artifacts for one. If only the matrix refused, a producer could call a rung below
  it directly and bake the same wrong home or index, so the refusal would just be a detour.
- A user's `excludedSystems` ([0029](0029-a-user-may-exclude-a-system.md)) may name only bindable
  systems, by the same predicate.

The predicate is `bindableSystem`, public in `lib`, so a users repo can keep its other systems out
of the matrix by the contract's own rule rather than a copy of it.

## Why refuse, rather than make the home platform-aware

Everything the producer publishes is **for a seat**. `contractPackages` and the binding index exist
to be read by `bindContractUser`. `homes` is what a greeter builds. The matrix's rows say what a
system's **seats** can run, and a mode is a capability a **host** declares
([0007](0007-two-registries.md), [0009](0009-host-declares-modes.md)). The consumer half that reads
all of it is a set of NixOS modules: a `users.users` account, a systemd oneshot, `runuser`, a
lingering user manager.

So a Darwin row produces binding artifacts that no host can ever bind. That is the vacuity this
contract refuses everywhere else: an empty row, an empty member set, a user that enables no mode.
Fixing the home directory alone would turn a loudly wrong artifact into a quietly useless one.

The contract's own glossary already answered the question. It is "the shared interface a NixOS
fleet's hosts and users agree on". This record makes the code say what that sentence says.

## What a Mac gets instead

A machine with Nix but no NixOS still runs a user's home. It just does so without the contract,
because on such a machine there is no host on the other side of a boundary. The contract exists to
stop a user's repo from reaching system power on a host it does not own
([0001](0001-host-user-contract.md)). On a personal laptop the person *is* the administrator, so
there is no boundary to police.

The users repo builds that home itself, from the **same declaration**: the mode's `configuration`,
plus `homeModules.default` for the `contract.identity` options the home reads. It sets its own
`home.homeDirectory`. It hands the home no `hostFacts`, because no host supplied any, and it
publishes no contractPackage and no index entry, because nothing binds it. Those homes are the users
repo's output, outside the contract's surface, and the contract makes no claim about them.

## Consequences

- A users repo that put a Darwin row in its matrix now fails to evaluate, with a message naming the
  system and the way out. No such repo could have been working: what it published could not be
  bound, and its home pointed at a directory that does not exist on a Mac.
- This is not a break in the compatibility sense. A break moves the compatibility line, which makes
  every host refuse every already-published contractPackage, and every package published so far was
  built for a Linux system this rule still admits. The only input it newly refuses could never be
  bound, so no working consumer loses anything.
- The day the contract ships a consumer half for another platform (a nix-darwin bind),
  `bindableSystem` is the one edit that admits it. Until then, admitting a system with no seat would
  be a promise the contract cannot keep.

## Considered alternatives

- **Derive the home directory from the platform and keep accepting Darwin rows.** Rejected: it
  fixes the one visible symptom and keeps publishing contractPackages and index entries that nothing
  can bind. The contract would be claiming a platform it does not serve.
- **Ship a nix-darwin bind.** Out of scope, not rejected forever. Most of what a bind does has no
  meaning on a single-person Mac: features are powers conferred on a person, and the operator
  already holds all of them. The `gui` mode's groups (`input`, `uinput`, `plugdev`, `dialout`), the
  password hash and the greeter have no Darwin counterpart. Revisit when there is a Mac with a user
  who is not its administrator.
- **Refuse in the matrix only.** Rejected for the detour reason above, which is also why the bake
  below `mkContractHome` refuses.
