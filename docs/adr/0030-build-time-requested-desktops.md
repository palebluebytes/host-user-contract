# The bind publishes each user's requested desktop on the build-time path

**Status:** Accepted (2026-12-07). Completes [0021](0021-display-server-agnostic.md) for the
declarative path; rides the bind of [0015](0015-consumer-surface.md).

[0021](0021-display-server-agnostic.md) gave the user a free-form `contract.gui.desktop` and
published it in the binding index as `modeParams.gui.desktop`. Only the greeter read it. A host on
the declarative path, binding its users with `bindContractUsers` and logging them in through its own
display manager, had the value in principle and no way to reach it in practice. It would have to
walk `contractUsers.<system>.<user>` itself, repeat the selection the bind had just done to know
which users landed in gui, and only then read the parameter.

So a real fleet could not honour the parameter at all. Its seats offered whatever desktop its gui
profile switched on for everybody, a user's declaration changed nothing, and the only way to give
one user a different desktop was to switch it on fleet-wide, over every other user's stated intent.

## Decision

**`bindContractUsers` publishes what each bound user asked for, as a read-only
`contract.display.requestedDesktops = { <user> = "<desktop>"; }`, derived the way
`contract.display.enabled` is.**

- **Who is in it**: every account a bind selected in a mode whose registry entry carries a `desktop`
  parameter — today, gui — keyed by user, with the value that user declared.
- **Who is not**: a user bound only in cli; a gui-capable user this seat bound in the floor because
  the machine runs no gui; and an account the host assembled by hand, which no binding index stands
  behind. A headless binding never asks a seat for a desktop, and nobody asks on a user's behalf.
- **Values pass through raw.** The contract keeps no registry of desktops, maps no name to a session
  package and validates nothing. An empty declaration arrives as `""`, which means *the seat's
  default*. The set of names a seat must handle is the consumer's `unique (attrValues …)`; what it
  *offers* in answer — what each name launches, what `""` falls back to, what to do with a name it
  does not know — is the seat's business, as [0021](0021-display-server-agnostic.md) already says.
- **Read-only and derived.** A host reads it and never writes it, so a definition from the host is
  an eval error rather than a silent override.

The mechanism is small. The bind already reads the user's index to select a mode. It now also
carries that mode's parameters onto the account, as `contract.users.<u>.modeParams`, beside the
`mode` it already writes there, projected onto the mode registry's parameter set with each missing
one at the registry's default — the one place a missing value is normalised. An index baked before
`modeParams` existed therefore asks for every parameter's default: a gui user from such an index
requests `""`, the seat's default. The field is internal and **held**, in the posture of a bound
account's identity ([0005](0005-identity-is-inert-data.md)): read-only with no default, so the
bind's definition is the only one there can be, and a host defining it beside the bind — `mkForce`
included — is an eval error, not an override. The realization derives the seat-wide set from the accounts alone, just as it derives
`display.enabled` from `contract.modes`. It is generic over modes — it never names `gui`
([0009](0009-host-declares-modes.md)) — but keyed on the parameter *name* `desktop`.

## Why keyed by user

A plain list of names would have been enough to switch desktops on, and it is what a consumer most
often wants. The keyed form costs that consumer one `unique (attrValues …)` and keeps what a list
throws away: who asked. A seat can then default a session per user, or report which user named a
desktop it does not offer — neither of which a deduplicated list can recover.

## The greeter path is unchanged

The greeter reads the parameter itself, at login, one step after selection
([0021](0021-display-server-agnostic.md)). A user who arrives that way is never in
`contract.users`, so this set knows nothing about them, and it does not pretend to. On a greeter
seat with no build-time binds the set is empty, and that emptiness means *no build-time binds*, not
*nobody wants a desktop*.

## Consequences

- **A declarative host honours each user's desktop with no index walker of its own.** It keeps one
  table from the names it knows to the modules that offer them, and switches on each entry whose
  name some user requested.
- **No desktop has to be a fleet default any more.** A seat offers a desktop because a user bound
  there asked for it, or left the choice to the seat.
- **Adding a desktop is still a host edit**, never a contract release.
- **`contract.users.<u>` gains an internal `modeParams`**, written by the bind, and a read-only
  `requestedDesktop` derived from it. An account assembled by hand carries none and asks for
  nothing.
- **The hold protects a bound account, not a hand-made one.** On an account no bind wrote, a host
  that defines `modeParams` is the only definition, and nothing in the module system tells a bind's
  definition from a host's — `_file` is author-controlled, as [0005](0005-identity-is-inert-data.md)
  found when it tried exactly that. A check that caught the accident and passed the intent would be
  trusted for more than it does, so there is none. A host that writes the field is binding that
  account by hand, which the trust anchor may ([0019](0019-host-is-the-trust-anchor.md)); the field
  is internal, and never a documented surface of a host's. What the contract guarantees is that no
  host can override what a bind wrote.

## Considered alternatives

- **Each fleet reads the binding index itself** — rejected. Every host would carry the same generic
  index-walking code, and would have to repeat the bind's own mode selection to know which users
  landed in gui. That selection is the contract's ([0013](0013-selection.md)); a second spelling of
  it in each fleet is a rule with two behaviours.
- **A deduplicated list of names** — rejected for the reason under *Why keyed by user*: it is the
  keyed set with the user thrown away, and the consumer that wants it is one function call from it.
- **Count a hand-made account as asking for `""`** — rejected. No user stands behind such an
  account, so reading it as *the seat's default* would invent a request nobody made.
- **Adopt the greeter** — rejected for this need. The greeter already reads the parameter, but
  moving a fleet onto it replaces its display manager, its login flow and its binding mode. That is
  a fleet-wide change far bigger than letting a seat see what its users declared.
- **Map names to session packages contract-side** — rejected for the reasons
  [0021](0021-display-server-agnostic.md) rejects a desktop enum: the contract would have to know
  every desktop and cut a release to add one.
- **Validate names against a list the host supplies** — rejected. A user's commit could then break
  a host build. An unknown name is the seat's to warn about and default, never the contract's to
  refuse.
