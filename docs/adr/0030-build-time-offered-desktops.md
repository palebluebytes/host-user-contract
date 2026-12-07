# The contract derives a seat's offered desktops from mode parameters on the build-time path

**Status:** Accepted (2026-12-07). Completes [0021](0021-display-server-agnostic.md), which covered
only the greeter; rides the bind of [0015](0015-consumer-surface.md).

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

**`bindContractUsers` publishes the desktops a seat's users declared, as a read-only
`contract.display.desktops`, derived the way `contract.display.enabled` is.**

- **What is in it**: the `desktop` parameter of every account the bind selected in a mode that
  carries one, which today means gui. Duplicates collapse.
- **What is not**: a user bound only in cli, or a gui-capable user that this seat bound in the floor
  because the machine runs no gui. A headless binding never asks a seat for a desktop.
- **Names pass through raw.** The contract keeps no registry of desktops, maps no name to a session
  package and validates nothing. An empty declaration arrives as `""`, which means *the seat's
  default*. Deciding what each name launches, what `""` falls back to and what to do with a name the
  seat does not know is the seat's business, as [0021](0021-display-server-agnostic.md) already
  says.
- **Read-only and derived.** A host reads it and never writes it, so a definition from the host is
  an eval error rather than a silent override.

The mechanism is small. The bind already reads the user's index to select a mode. It now also
carries that mode's parameters onto the account, as `contract.users.<u>.modeParams`, beside the
`mode` it already writes there. The realization derives the seat-wide list from the accounts alone,
just as it derives `display.enabled` from `contract.modes`. Which modes carry a `desktop` is read
off the mode registry, not by naming `gui` ([0009](0009-host-declares-modes.md)).

## The greeter path is unchanged

The greeter reads the parameter itself, at login, one step after selection
([0021](0021-display-server-agnostic.md)). A user who arrives that way is never in
`contract.users`, so this list knows nothing about them, and it does not pretend to. On a greeter
seat with no build-time binds the list is empty, and that emptiness means *no build-time binds*, not
*no desktops*.

## Consequences

- **A declarative host honours each user's desktop with no index walker of its own.** It keeps one
  table from the names it knows to the modules that offer them, and switches on each entry whose
  name is in the list.
- **No desktop has to be a fleet default any more.** A seat offers a desktop because a user bound
  there asked for it, or left the choice to the seat.
- **Adding a desktop is still a host edit**, never a contract release.
- **`contract.users.<u>` gains `modeParams`**, written by the bind. An account assembled by hand
  carries none, and if it was bound in gui it asks for `""`, the same as a user who said nothing.

## Considered alternatives

- **Each fleet reads the binding index itself** — rejected. Every host would carry the same generic
  index-walking code, and would have to repeat the bind's own mode selection to know which users
  landed in gui. That selection is the contract's ([0013](0013-selection.md)); a second spelling of
  it in each fleet is a rule with two behaviours.
- **Adopt the greeter** — rejected for this need. The greeter already reads the parameter, but
  moving a fleet onto it replaces its display manager, its login flow and its binding mode. That is
  a fleet-wide change far bigger than letting a seat see what its users declared.
- **Map names to session packages contract-side** — rejected for the reasons
  [0021](0021-display-server-agnostic.md) rejects a desktop enum: the contract would have to know
  every desktop and cut a release to add one.
- **Validate names against a list the host supplies** — rejected. A user's commit could then break
  a host build. An unknown name is the seat's to warn about and default, never the contract's to
  refuse.
