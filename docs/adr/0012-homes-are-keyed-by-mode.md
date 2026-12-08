# Homes are keyed by mode, and the manifest freezes it

**Status:** Accepted (2026-08-20). The published shape of
[0011](0011-prebuilt-binding-mode.md), keyed by [0007](0007-two-registries.md)'s mode registry.

Because a power can never change a home ([0007](0007-two-registries.md)), the only thing a home
varies on is the **session shape it was built for**:

```nix
homes.<system>.<user>.<mode>                              = <evaluated home>;
contractUsers.<system>.<user>.contractPackages.<mode>     = <package>;
```

A host reads neither attribute: it reads `users/<user>/published.json`, the published index, which
names the same modes per system as data, and a follow builds the one `contractPackages.<mode>` it
needs ([0011](0011-prebuilt-binding-mode.md)).

One key, one shape, no record and no pairing. N modes yield at most **N** homes per user.

This replaced a powerset over the features whose grant could reach home content — one home per
*combination*, plus a grant-less floor bake, plus a rule narrowing what a home was allowed to see,
plus a marker travelling with each home so the producer could verify it had been paired with the
right grant set. Every one of those structures existed to carry a pairing, and the pairing existed
only because a power could reach home content. Remove the cause and they disappear rather than
being renamed.

## The per-system matrix survives as a subtraction

A fleet still says which modes each system bakes, and the shape of that statement is the contract's
even though the fact is the fleet's:

```nix
mkHomeMatrix { systems = { x86_64-linux = { }; aarch64-linux = { gui = false; }; }; }
```

**A row names only the modes that system's seats cannot run; an omitted mode is baked.** The
direction of the default is the whole design, and both obvious alternatives fail the same way:

- a list of what a system **can** run silently drops each new mode from **every** system;
- a list of labels names combinations, so a new axis doubles them.

Inclusion lists are right when the enumerated thing is owned by the declarer and the risk of the
unknown is *admitting* something. Here the enumerated thing is owned by the **contract** and the
risk is *omitting* it. **Fail-closed is right for privilege; fail-open is right for coverage** —
under-baking is silent and costs a user their home content, while over-baking wastes build time and
nothing else.

Keying the matrix by system also makes three under-bakes **unwriteable** rather than asserted
against: a rule naming a system the fleet does not bake, a system left unclassified, and a claim of
unrestrictedness contradicting the rule. An unrestricted system is a row that takes nothing away, so
there is no second statement for a first to disagree with.

What a row can name is bounded twice. Its **systems** must be ones a contract seat can bind on, which
means Linux ([0028](0028-only-bindable-systems.md)): a row for a Mac would bake binding artifacts
nothing can bind. Below the matrix, a **user** can subtract further for itself, per mode
(`excludedSystems`, [0029](0029-a-user-may-exclude-a-system.md)). That is subtractive for the same
reason a row is, and it is the user's fact rather than the fleet's, so it lives in the declaration
and not here.

## The manifest freezes the mode

`contract-manifest.json`:

```json
{ "version": "0.0.0", "username": "ada", "packages": [ … ], "mode": "gui" }
```

The `version` is **the contract's own release version**, not a counter over this field set — see
[0024](0024-versioned-releases.md), which records why a separate "wire format" number was built and
then removed.

The mode is precisely the thing a bind **cannot** change, and therefore precisely the thing worth
asserting about: activating a graphical home on a machine with no display is a mismatch worth
refusing by name. A follow and a greeter login build a home with one shared step, and that step
refuses a package whose manifest freezes a mode other than the one the pin or the greeter selected.
Selection satisfies that by construction; the guard covers a host's own `contract.homeBuilder`
answering with the wrong home.

**There is no backward-compatibility read.** A manifest is written and read through one module, so
an incompatible version is a named refusal rather than a shape guessed at from whichever fields
happen to be present.

## Consequences

- **Publication is decided before any derivation is instantiated.** Reading a user's declaration
  forces the module fixpoint but not the activation package — stated explicitly, because otherwise
  it quietly becomes a double evaluation.
- **Identical bakes are unproducible.** Two homes of one user differ in the mode they were built
  for, so the redundancy that once made most users publish byte-identical artifacts cannot arise.
- **`homeConfigurations` is a pure `home-manager` CLI adapter**, publishing `<user>-<mode>`, and
  **the producer returns it** beside the homes it is derived from. Nothing in the contract reads it;
  it preserves `home-manager switch --flake .#ada-gui`, the loop a home author actually uses. The
  flat naming is forced from outside — `home-manager`'s CLI quotes the fragment name before it
  reaches Nix, so no nested spelling resolves — and forced *identically for every users repo*, which
  is why the fold has one owner rather than one per consumer
  ([0014](0014-producer-surface.md) records the reversal). What crosses is the **naming convention
  alone**: the values are the already-built homes, `<user>-<mode>` is a string, and no home-manager
  import or package appears ([0002](0002-contract-is-a-standalone-flake.md) intact). A CLI fragment
  has nowhere to put a system, so the adapter is one system's — `defaultSystem`, which a
  single-system fleet need not state and a multi-system one is refused for omitting **at the
  adapter**, not at the fold.

## Considered alternatives

- **Keep the powerset and express "gui-only" as a per-user omission** — rejected: not expressible
  without new producer surface, since the empty set is always a member of a powerset. More
  importantly it treats the symptom.
- **Prune homes that turn out identical** by comparing derivation paths — rejected on structure
  before measurement: the predicate *is* the comparison, so the expensive half — the second full
  evaluation — is paid whether or not the result is published. Pruning always pays the evaluation it
  prunes. And it is moot now: per-mode baking makes identical homes unproducible.
- **Nest `homeConfigurations` to match the `homes` tree** — rejected on measurement: no nested
  layout is reachable from home-manager's CLI, and `nix flake check` would not report the breakage.
