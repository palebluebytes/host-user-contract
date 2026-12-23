# The greeter brokers greetd's protocol, and any greetd front end is its UI

**Status:** Accepted (2026-12-14, revised three times 2026-12-23).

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
  and back unchanged, so whatever PAM asks, the person answers. One thing may come between greetd's
  success and the session: a wait for the account's first home (below).
- **A walk-up is a conversation the broker holds.** On `create_session` for a name the seat does not
  declare, the broker asks the front end for the flake URL (a `visible` prompt) and the password (a
  `secret` one), and hands them to the bind helper. While the helper works, the broker reports each
  stage as an `info` message, and how far along it is within one (below). A refusal arrives as an `error` message carrying the helper's reason,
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

### A long stage says how far along it is

Fetching and building a home can take minutes, and a line that does not move looks like a hang. So
within a stage the broker sends one more `info` message every `contract.greeter.progressInterval`
seconds, each a whole line of plain ASCII:

- `downloading your home [######--------] 40% 310/790 MiB, about 2 min left`
- `building your home [#########-----------] 46% 12/26 built, 2m10s so far`
- `building your home, 2m10s so far`, when Nix gives no numbers: a git fetch, or a
  `contract.homeBuilder` that does not run the new `nix` command.

A source or an input that is downloaded as a file, with a length, gets the same bar as *your
sources*. Time left is estimated for downloads alone, from about ten seconds of data on; for builds
Nix gives only counts, so they show the time so far. The bar never moves backwards when Nix finds
more work, though the counts beside it do say so. A line fits 80 columns after agreety's `info: `,
so a download's bar is a little narrower than a build's.

**The numbers are Nix's, the words are ours.** The bind helper adds Nix's `json-log-path` to the
settings its walk-up's fetches and build run under, beside those that withhold the host's
credentials and under the tier's posture, which it leaves as they are. The log goes to a file only
root reads, in a directory that goes when the bind ends. It carries whatever the walk-up's own code
says, and the login screen is no place for it, so only counts are read from it: no package name, no
build output. It is read a bounded piece at a time and emptied as it is read, and a line that is not
Nix's is skipped. The rendering (`greeter/progress.py`) is a pure function of that log and the
clock, and knows nothing of walk-ups.

**The interval is the host's**, because front ends differ in what they do with a message. The
default, 4 seconds, is for ReGreet, which hides one after 5; agreety prints each on a new line.
`null` sends one line per stage and keeps no log: tuigreet appends every message and crashes once
they outgrow the screen, and gtkgreet wants a click for each.

### An unreachable source is tried once more

A fetch that fails — the source, or an input its lock names — is tried once more, five seconds
later, and the person is told: `can't reach <host>, trying again`, naming the host alone, since the
URL they typed may carry a token. If that fails too, the login ends with the reason. It is one retry
for the whole login, not per fetch, and there is none in the background: the person is at the prompt
and can try again. A refused publish or a wrong password is never tried again
([0011](0011-prebuilt-binding-mode.md)).

### A first home is waited for

A declared account whose home has not reached this machine yet used to log in to an empty session.
So once **greetd has accepted the login**, and only then, the broker holds that success back while the
account's first home arrives, and shows it arriving as it does a walk-up's.

- **Who waits**: a declared account this seat follows, for which no home was ever successfully
  activated here. One whose first home is being activated as they log in waits for the end of that,
  and one whose first activation failed waits on a new follow. A home wiped by a tmpfs `/home` is
  restored in a moment and is not a first one ([0011](0011-prebuilt-binding-mode.md)). Every other
  declared login passes straight through. A wrong password never gets this far, so it learns
  nothing about the account's home.
- **What is waited for** is the account's own follow, the one its login asks for anyway. It is
  systemd's, so nothing that happens to the login stops it. It may say nothing for a while, waiting
  for the network or for another follow of the account's to finish, so the person reads *waiting
  for your home* at once, and how long it has been, like any stage.
- **Every way out opens the session.** The home arrived; the source is out of reach, tried once more
  as above; the build or anything else failed; or ten minutes passed, which is not a host option.
  Without a home the person reads *couldn't get your home, starting without it*, and why, or that it
  is taking long, for a few seconds before the session clears the screen. A helper that is missing, dies
  or says nothing sensible is one more way out: the wait can never lock anybody out. The follow goes
  on after it, and the home is activated in the session when it is ready.
- `progressInterval = null` means one line per stage here too, and no log of Nix's.

greetd puts no time limit on a session that was authenticated and not started.

**The broker still holds no power.** It asks over a second socket, `first-home.sock`, with the bind
socket's owner, mode and framing: root's, and admitting greetd's `greeter` user alone. All it can say
is `first-home <username>`. A name the seat does not follow is refused, with the words any failure
gets. For one it does follow, the root helper behind it can only

- start that account's follow, as any login of the account does; and
- answer with the stage the follow is in, how far along it is, and how it ended, or that there is a
  home already: the contract's own words, and counts from Nix's log.

It cannot choose a source, pass a setting, stop a follow or read a home. The helper cannot know that
a password was accepted: that it is asked only afterwards is the broker's doing. So a front end that
broke out of its protocol, running as the same `greeter` user, could start the follow of a followed account and
learn whether it has a home here yet. It could learn no more, and could not log in.

### A stray reply answers nothing

Progress means many more `info` messages, and a front end acknowledges each at once with a null
reply. ReGreet leaves its Login button live meanwhile. Pressing Enter there sends an empty reply and
starts a second run of acknowledgements, so there is one reply too many from then on, and the last
one lands on whatever PAM asks next, where greetd fails the login over it. So the broker asks the
question again, rather than pass the reply on, when:

- the reply is **null**, which only ever acknowledges a message, and which greetd refuses as an
  answer in any case; or
- the reply is **empty**, comes within a second of the question, and messages came before that
  question: it was sent before the person could read what it would answer.

Any other empty reply goes to PAM, because a stack may ask for *a touch, or Enter*. A person who does
press Enter that fast after a message is asked once more. In the same way, a stray reply after a
login succeeded or failed is told that again instead of undoing or hiding it, and a PAM message is
acknowledged with null whatever the front end acknowledged it with.

### The bind socket speaks greetd's framing

The bind helper's socket carries length-prefixed JSON messages, framed as greetd frames its own:
the request (URL, username, password), then a `progress` message as each stage begins (fetching,
verifying, building, provisioning, activating), any number of `notice` messages (a line to show: how
far along a stage is, or that a fetch is tried again), then exactly one `refused` (with a reason) or `ok` (with the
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
  them as a status line, a dialog or not at all is its own business, and a host whose front end takes
  a stream of them badly sets `progressInterval` to `null`.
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
- **Wait for the first home in PAM or in the session launcher**, so that every login manager would
  wait. Rejected: PAM would hold every service's login as root with no way to show progress, and the
  launcher runs once the screen has already been handed over.
- **Let the broker start the follow itself**, by a polkit rule for `greeter`, and read its status.
  Rejected: it would let an unprivileged user that strangers type at read every account's status at
  any time, where the socket answers one question while a login waits.
- **Name what is being built or downloaded.** Rejected: the names come from the walk-up's own code,
  so a stranger would write on the login screen.
- **Ask every question again on an empty reply.** Rejected: it breaks a PAM stack for which Enter is
  an answer. Never passing on the *first* one after a message was close, but it asks such a person
  twice however long they waited, and lets a second stray reply through.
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
