# The host is the sole trust anchor: pinned signers and a pinned eval posture

**Status:** Accepted (2026-08-20, revised 2026-12-10: the signed payload). Two applications of
one rule to [0018](0018-greeter-runtime-flow.md)'s tiers.

> **A repo cannot vouch for itself.**

The rule shows up twice, in two places that look unrelated until they are stated together.

## 1. Classification — the operator pins the signers

The first design had the greeter verify a repo's signature against a key **carried in that repo**.
That is circular: a hostile repo names its own key, signs with it, and self-certifies into the
trusted tier, collapsing it into "anyone".

A signature proves *integrity* — this tree is internally consistent — never *authenticity relative
to this host*.

So the operator pins the allowed signers (`contract.greeter.trustedSigners`), and a repo is
trusted-tier iff its signature verifies against an **operator-pinned** key. The repo's own key list
is not consulted for classification.

The terms stay distinct, and conflating them was the original error:

| term | who owns it | what it is for |
| --- | --- | --- |
| `trustedSigners` | the **host** | the tier-1 signing authority |
| `identity.trustedKeys` | the **repo** | SSH **login** keys, realized as `authorizedKeys` |

A signature covers one member's **published revision**: the member's name, their **publish
serial**, a commit of the source, and the **content hash** of the whole tree at that commit — every
file, by its bytes, whether it is executable, and where its symlinks point. It is checked by one
verifier on both paths, which also tells apart *no signature for this user* and *signed, but the
tree fetched at that revision is not the one signed*. The whole tree, because a home's build may
read any of it: a shared module, an overlay, another member's directory. A file the build reads
that nobody signed would be a way in for anyone who can push. A fixed revision, because a tree
signed as it stood on main was invalidated by the next commit to main, anyone's: the published
revision stays put while main moves, so an unsigned push fails no follow and one member's publish
leaves every other member's standing (revised 2026-12-10, [0011](0011-prebuilt-binding-mode.md)).
The name, because a signature copied into another member's directory must sign nothing there. The
serial only grows, so a follower refuses an older publish put back at the source: a signature never
expires, and without it a rollback would verify. The greeter checks it too: a seat keeps a
**walk-up record** per name and refuses a returning walk-up's publish older than the one it last
accepted ([0031](0031-a-seat-remembers-its-walk-ups.md)). A host pins keys **per principal**
(`contract.trustedSigners.<user>`), which a followed home ([0011](0011-prebuilt-binding-mode.md))
and a greeter login both honour; a greeter seat may also pin keys that publish for **any** name
(`contract.greeter.trustedSigners`), because a walk-up seat cannot know its users in advance. A name
the host pins keys for is governed by those keys alone; for any other name, the seat pins the
wildcard key that first published it, so one wildcard key cannot take over a walk-up another
published ([0031](0031-a-seat-remembers-its-walk-ups.md)).

An intersection — *"both must vouch"* — was rejected as strictly worse than host-only: the
repo-side key is attacker-controlled, so requiring it vouches for nothing, and it only adds a
failure mode where an operator-trusted repo forgot to list a key.

## 2. Evaluation — the contract pins the posture, and the repo cannot widen it

The same hole reappears through eval policy. A flake's own `nixConfig` is honoured by default, so a
repo could set `allow-import-from-derivation = true`, add substituters, and **relax the very
settings meant to contain it** — self-certification, applied to evaluation instead of to
classification.

The contract pins the posture as data (`tier1EvalConfig`), the greeter applies it, and the repo
cannot widen it:

```
accept-flake-config           = false   # the un-widenable linchpin
restrict-eval                 = true    # no reading /etc/shadow, no eval-time fetch
allow-import-from-derivation  = false   # eval cannot force a build and import its output
sandbox                       = true    # the build itself is isolated
```

`accept-flake-config = false` is the one that makes the other three mean anything.

The greeter renders this (`renderNixConfig`, single-sourced) and hands it to the host's `homeBuilder`
as `NIX_CONFIG`, which **augments** the seat's own configuration — so a naive `nix build` binding
inherits the floor for free. A host may **add** restrictions; it cannot remove these. The value is
exposed read-only for operator audit, fixed to the contract's.

A follow and a greeter build apply the same posture with one addition: `allowed-uris` set to the URL **schemes** the
source's own `flake.lock` uses. Restricted evaluation otherwise refuses even a locked input already
in the store, and a prefix match cannot name a repo URL that carries a query. Evaluation stays pure,
so this admits only locked fetches; it widens nothing a flake's own config could reach.

The posture **owns its enforcement** (`posture.nix`). The step that builds a home is handed a
**tier**, not a posture string, and looks the posture up itself: the rendered settings, the
lock-scheme `allowed-uris`, and the refusal of a source whose lock reads the host's own filesystem.
A tier with no posture — tier2, deferred — is refused there, in one place, so no caller can build a
tier2 home under tier1's floor. The producer's IFD check before signing evaluates under the same
rendered posture rather than restating `allow-import-from-derivation = false` by hand.

## Consequences

- **Two seats running the same signed repo evaluate it under the same rules.** Before, the posture
  was the host's to invent.
- **Defence in depth, at three independent layers**: what an identity may say
  ([0006](0006-identity-describes-a-person.md)), what may be conferred
  ([0008](0008-features-are-atomic-and-privileged.md)), and now what evaluation itself may touch.
- **Tier 2 will pin a stricter posture** — the data shape generalizes — but stays deferred.

## Considered alternatives

- **Verify against a key in the repo** — rejected: self-certification, which defeats the point of a
  tier.
- **Leave the eval posture to the host** — rejected: no canonical floor, no enforcement, and the
  repo could widen its own eval.
- **Trust a signed repo fully and skip restricted eval** — rejected: a signature vouches for
  provenance, not for the repo being free of accidents or later compromise. The floor is cheap
  insurance.
- **A reference `homeBuilder` that enforces the posture itself** — rejected: building needs
  home-manager, which the contract does not ship. Pinning the posture as data and exporting it as
  `NIX_CONFIG` delivers the floor to whatever builder a host binds.
