# The greeter brokers greetd's protocol, and any greetd front end is its UI

**Status:** Accepted (2026-12-14).

[0017](0017-greeter-is-a-contract-deliverable.md) calls the greeter's UI *reference and replaceable*.
It was replaceable only on paper. The UI was a bespoke Python program, `ui.py`, and the protocol it
spoke to the bind helper was undocumented: three lines in, free text back, `ok <desktop>` on the
last line. A host that wanted a different login screen had to rewrite both. And the UI got PAM wrong:
it answered the first secret prompt with the typed password and treated a second prompt as a failed
login, so a seat whose PAM stack asks for anything more — a one-time code, a fingerprint, an expired
password — could not log anyone in.

That mattered once seats ran it. sawtoothShark and stargazer log in through the greeter, so the
login every day was a text prompt from `ui.py`, on machines with a graphical greeter profile sitting
unused beside it.

greetd itself makes the opposite choice: *it does not care what the greeter is*. Anything that
speaks its small JSON protocol is a greeter, which is why a dozen of them exist, text and graphical.
Its protocol also refuses to assume anything about authentication: a login is a conversation of
`visible`, `secret`, `info` and `error` messages, as many as PAM needs.

## Decision

**The contract ships a broker, not a UI.** The broker sits between greetd and any program that
speaks greetd's protocol, and that program — the **front end** — is the host's choice.

- **greetd runs the broker** as its default session. The broker runs the host's front end
  (`contract.greeter.frontEnd`, a command) with `GREETD_SOCK` pointing at the broker. The front end
  cannot tell it is not talking to greetd.
- **A declared account passes straight through.** Every message of its conversation goes to greetd
  and back unchanged, so whatever PAM asks, the person answers.
- **A walk-up is a conversation the broker holds.** On `create_session` for a name the seat does not
  declare, the broker asks the front end for the flake URL (a `visible` prompt) and the password (a
  `secret` one), and hands them to the bind helper. While the helper works, the broker reports each
  stage as an `info` message. A refusal arrives as an `error` message carrying the helper's reason,
  then an `auth_error` reply with the same reason, so a front end that shows only one of the two
  still shows why. On success the broker opens the real greetd session and answers PAM's first
  secret prompt with the password already typed; any further prompt goes to the person.
- **The broker chooses the session.** The front end's `start_session` never runs its `cmd` as
  written (see below), and its `env` is dropped: the front end runs as the unprivileged `greeter`
  user, and nothing that user says may reach another user's session.
- **The default front end is agreety**, the text greeter shipped in the `greetd` package. The
  contract still ships no UI code of its own, and the conformance suite drives agreety on a terminal,
  which proves a stock front end works. `ui.py` is gone.
- **The broker is Python**, standard library only, as `ui.py` was.

### Picking a desktop at the front end

A front end with a session list always sends a `cmd`, so the broker cannot tell "the person chose"
from "the front end's default" by looking at the command alone. The greeter module therefore writes
the session list the front end sees:

- one entry per desktop in `contract.greeter.desktops`, whose command is a marker,
  `contract-desktop <name>`, never the desktop's real command;
- a first entry, **Default**, meaning *the user's published desktop*.

The front end is started with an `XDG_DATA_DIRS` under which it finds only these entries, so a
desktop package's own session file does not appear twice. The session list comes first; after it
comes each data dir the broker inherited, with its `wayland-sessions/` and `xsessions/` left out,
so a graphical front end still finds the system's icon themes, cursors and schemas. The broker reads the name from the marker
and resolves it against `contract.greeter.desktops` as before. The real command only ever comes
from the seat.

**A pick overrides the published desktop for that login only.** Nothing is written back, and the
published desktop stays the default at the next login. Default, an un-offered name, or any `cmd`
that is not a marker — agreety's `!command`, a command typed into tuigreet — all resolve to the
published desktop, the last of them with a warning. An unknown command never runs. This is the one
change to [0021](0021-display-server-agnostic.md): the user's choice is the default rather than the
only answer.

### The bind socket speaks greetd's framing

The bind helper's socket carries length-prefixed JSON messages, framed as greetd frames its own:
the request (URL, username, password), then any number of `progress` messages (fetching, verifying,
building, provisioning, activating), then exactly one `refused` (with a reason) or `ok` (with the
desktop). It is internal between the broker and the helper, not an interface a host or a front end
writes to.

### What a cancelled or dropped login means

greetd's protocol is strictly request then reply. While the helper works, the front end is waiting
for the reply to the password and has no way to send `cancel_session`; it can cancel only while the
broker is waiting for an answer, before the helper starts. So the only interruption a running bind
can see is the connection dropping — the front end crashed, or greetd restarted.

**A bind whose connection dropped runs to completion.** The person had already given the password
the gate admits, and the walk-up record is written at admission
([0031](0031-a-seat-remembers-its-walk-ups.md)), so finishing realizes nothing the person had not
asked for. No session starts, and their next login finds the home already built. Aborting instead
would risk a build or an activation left half done.

## What stays host-side

The front end and how it looks; greetd's `[terminal]` section (`vt`, `switch`), `source_profile`, and
`initial_session`. The contract offers **no auto-login**: a walk-up has nothing to bind without the
URL and password they type, and auto-login for a declared account is the host's greetd
configuration like any other.

## Consequences

- **Any greetd front end works unmodified** — agreety, tuigreet, ReGreet, gtkgreet. A graphical
  login is a host option, not contract work.
- **Multi-prompt PAM stacks work** on both paths.
- **A host that sets greetd's `default_session.command` itself bypasses the broker**, and with it
  walk-ups and the desktop markers. That is the host's call; the canonical half of
  [0017](0017-greeter-is-a-contract-deliverable.md) is enforced by the bind helper and the route,
  not by the broker.
- **Progress depends on the front end.** The broker sends `info` messages; whether a front end shows
  them as a status line, a dialog or not at all is its own business.
- **The broker holds the password, as `ui.py` did.** It runs as greetd's unprivileged `greeter` user;
  nothing gained power.

## Considered alternatives

- **Polish `ui.py`** — fix the PAM loop, add progress and cancel. Rejected as the end state: the UI
  stays bespoke, a host still cannot swap it, and a graphical login means writing a GUI. The PAM fix
  ships first anyway, on its own, because it is right under every option.
- **A typed bind protocol as the public interface**, so others can write contract-aware greeters.
  Rejected: it invents a second protocol no existing greeter speaks. The broker uses the same typed
  messages internally and exposes only greetd's.
- **A PAM module that does the walk-up**, so greetd and every PAM login would bind with no broker.
  Rejected: fetch, build and provisioning would run inside greetd's PAM stack as root, minutes long,
  and a misconfigured stack would put them in front of every PAM service on the machine.
- **Ignore the front end's `cmd` and always launch the published desktop.** Rejected: a session list
  that does nothing is a lie on screen.
- **Run the front end's `cmd` as written.** Rejected: it drops the published desktop from greeter
  seats entirely, and any session file on the system becomes something a login can start.
- **Write the broker in Rust on greetd's `greetd_ipc` crate.** Rejected for now: typed messages are
  not worth the contract's first compiled component.
- **Remember a walk-up's URL** as a default answer at the next login. Deferred: no seat of the
  reference fleet admits walk-ups yet. A stock front end cannot pre-fill an answer, and showing the
  URL to whoever types a name would tell them where that person's repo lives, so if it comes back it
  is *Enter reuses the last URL*, unshown.
