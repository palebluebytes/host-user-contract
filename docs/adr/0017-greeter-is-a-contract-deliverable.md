# The greeter is a contract deliverable

**Status:** Accepted (2026-08-20, revised 2026-12-23). Makes [0001](0001-host-user-contract.md)'s
north star the contract's promise rather than each fleet's rebuild.

*"Any host runs a greeter that takes a flake URL, a username and a password, and transparently
enables that person"* is the contract's north star. Describing the greeter as a **consumer**
concern — every fleet authoring its own greetd wiring and its own binding flow — reintroduces
exactly the drift the contract exists to remove, and on the one path where the security-critical
code lives.

## Decision

**The contract ships the greeter.** `nixosModules.greeter` is a separate module a seat host enables;
the host supplies only bindings.

The split is drawn to keep the security-critical part uniform while letting the heavy, opinionated
part be a reference a host can replace — and, deliberately, to keep the contract's hard dependency
package-free ([0002](0002-contract-is-a-standalone-flake.md)).

| | what | where |
| --- | --- | --- |
| **Canonical & mandatory** | the eval-free auth ordering, the mode-selection rule, the account rule, the derived safe set | pure `lib`/modules, no package |
| **Reference & replaceable** | the greetd integration, the broker, the privileged helpers | the module a host may swap |

A replacement greeter is **conformant** iff it (1) authenticates eval-free on inert identity data
before any user Nix runs, (2) builds the user's own published home through the contract, and
(3) confers at most the safe set. Those three are the contract; everything else about a greeter is
the host's to change.

A host **cannot weaken** the canonical half: it is the contract, not the program.

## The reference greeter is split by privilege

The reference program runs in four parts, and the boundary between them is the point:

- **The broker** runs as greetd's unprivileged `greeter` user, between greetd and the **front end** —
  any program that speaks greetd's protocol, the host's choice
  ([0032](0032-the-greeter-brokers-greetds-protocol.md)). It collects what the person types and
  holds no power: it never touches the store or the account database.
- **The bind helper** runs as root, one instance per connection on a socket only the greeter user
  can open. It does the steps that need power — fetch, eval-free authentication, mode selection,
  build, provision — for a walk-up, and answers with the desktop to launch.
- **The first-home helper** runs as root too, one instance per connection on a second socket with the
  same owner and mode. It has the power for one thing: to start the follow of an account this seat
  declares and follows, and say how it goes, while the broker holds back the login of an account that
  has no home here yet ([0032](0032-the-greeter-brokers-greetds-protocol.md)). It takes a name and
  nothing else, and it cannot refuse a login: however it ends, the session opens.
- **The session** is greetd's own. The broker asks greetd to authenticate the user through PAM and start
  the session, so it is a real logind session with its own seat, runtime directory and user manager,
  and PAM's session modules (a keyring unlock among them) run as at any login.

PAM at the last step is session establishment, not the authorisation: a walk-up was already decided
on inert data before any Nix ran, and the account it realized carries the identity's password. An
account the seat itself declares takes the short path — username and password straight to greetd —
because its home is already followed and there is nothing to fetch. Only its **first** home may still
be on its way: then the login waits for it once greetd has accepted the password, up to a limit
([0032](0032-the-greeter-brokers-greetds-protocol.md)).

Running the whole flow as root inside greetd's greeter session was rejected: the front end faces
whoever is at the keyboard, and a desktop launched from inside the greeter's session gets none of a
login's session machinery.

## What stays host-side

Bindings only, never mechanism: which seats enable it, the display and theme, the trust-tier policy,
the desktops offered and each one's launch command, and the `homeBuilder` that actually builds a
home (which needs home-manager, and so cannot be the contract's).

A headless host simply never enables it — **incapacity, not a ban**. That distinction carries
weight: a host with no display cannot run a greeter, which is not a security decision; *prohibition*
is the security verb and must not be diluted by modelling "no screen" as one.

The contract evaluates with the greeter module present but **unbound**, which is the second litmus
test of [0002](0002-contract-is-a-standalone-flake.md).

## Consequences

- **A greeter-bound user and an operator-bound user realize identically**, because both go through
  the same rules — see [0020](0020-runtime-evaluates-the-kernels.md).
- **The conformance suite gains a greeter dimension** proven against synthetic users with no host
  repo: the auth flow is executed, the eval posture is asserted, and the provisioning helper runs in
  a VM against a stub.
- **The end-to-end proof lives where home-manager does** — the reference fleets
  ([0022](0022-oracle-and-reference-fleets.md)) — because the contract cannot build a home.

## Considered alternatives

- **The greeter as a fleet-authored profile** — rejected: it re-authors the security-critical auth
  flow per fleet, and contradicts *"any host runs a greeter"* being a promise rather than a rebuild.
- **The binding logic in the contract but the greeter module host-side** — rejected: it splits one
  mechanism across the boundary, so the runtime path is half-contract and half-fleet.
- **A single non-replaceable greeter baked in** — rejected: it makes the contract ship a bespoke
  privileged binary as a *hard* dependency and forces one greetd front end on every fleet. Shipping
  it as an overridable reference keeps the mechanism canonical while the program stays replaceable.
- **Ship the rules and a spec, no reference greeter** — rejected: it abandons the north star and
  makes every fleet re-derive the auth flow. A tested reference is the point; replaceability is the
  escape hatch, not the default.
