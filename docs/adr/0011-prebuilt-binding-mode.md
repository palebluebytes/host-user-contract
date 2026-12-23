# A bind binds an account; the home is followed from the user's signed source

**Status:** Accepted (2026-08-20, revised 2026-12-08, twice 2026-12-10, and three times
2026-12-23). The seam between the two repos of [0001](0001-host-user-contract.md).

Two parties meet at a bound account, and each owns part of it. The **host** decides who may get in
and what they may do: the identity it realizes, the keys it accepts, the mode a seat runs, the
powers it affords. The **user** decides what their home contains. The seam carries each decision
from its owner to where it takes effect, and nothing else.

The first two designs each got one of these wrong.

- **Inline evaluation** ran the user's home module inside the host's NixOS build. Nix evaluation is
  not a sandbox — a module body can trigger IFD, arbitrary fetches or non-termination — so the host
  ran code it did not own on its build-time path, where it was least expected. And it gave the host
  control of package versions the user should own: **packages are only advisory when the user has
  daemon access**, since a user with the daemon socket can `nix shell nixpkgs#anything` whatever
  their home declares. Host control of content was never enforceable, so the user owning their
  versions is the coherent position rather than a trade-off.
- **The pre-built bind** that replaced it pinned a built `contractPackage` through the host's lock
  and activated it after the switch. It meant to stop the host evaluating user Nix, but with a users
  *flake* as the source, reading `contractUsers.<system>.<user>` evaluated every home inside the
  host's system evaluation, and reading the manifest out of the built package was
  import-from-derivation. And it handed the host the one decision it does not own: **every change to
  a home waited on a host lock bump**, and every bump rebuilt every system the user was bound on.

## Decision

**A bind binds an account, never a home.**

- **The source is the user's flake URL** — the one address a user has, the same one a greeter is
  handed. A host pins a revision of it as a plain source tree (`flake = false`), never as a flake,
  and follows it at that URL — never through a flake registry, whose entry would then decide what
  the account's home is. A user bound from a source of their own is followed from a URL of their own.
- **The pin decides the account and nothing else.** A bind reads `users/<user>/identity.json` and
  `users/<user>/published.json` out of the pinned tree as data. The **published index** says, per
  system, which modes the user runs in, their parameters and exclusions, and which homes the source
  publishes; it holds no store path. The bind selects the mode ([0013](0013-selection.md)), grants
  what the host afforded and realizes the account. The host's system evaluation runs none of the
  user's Nix and imports no derivation. A missing index is a named error: a host commits to an
  account in advance only for a user who has published.
- **The home is followed from main.** It is the user's **published revision**: the commit named in
  their directory on the source's main, signed by a key the host pins for that user
  (`contract.trustedSigners.<user>`) over the user, their publish serial, the revision and the
  content hash of the **whole tree** at it ([0019](0019-host-is-the-trust-anchor.md)). A follow
  fetches main's head as data, verifies the published revision named there, fetches the source at
  it, checks its content hash, and builds exactly that tree: the user's
  contractPackage for the bound mode with the host's `contract.homeBuilder` under the pinned
  posture ([0019](0019-host-is-the-trust-anchor.md)), and activates it as the user — **at a moment
  no session is using the home**. Activating under a running session rewrites the home beneath it,
  and for a graphical user that is a running desktop. A follow runs at three moments:
  - **Login stages.** A PAM session hook on every service that opens a systemd session — SSH, a
    console, a display manager — enqueues the account's follow and returns: a session never waits on
    it, with the one exception below, and the hook cannot refuse a login. The follow fetches,
    verifies, builds and roots the home, and records it as the account's **staged home**, with
    provenance of its own; it does not activate it. **The last logout activates it**: the same hook,
    at every session close, asks for the staged home to be activated, which happens once no session
    of the user's is open. A follow that finishes after the last session has already closed
    activates at once.
  - **Boot activates.** With nobody logged in, the boot's follow activates the newest published
    home, or — when it cannot reach or verify one — the home staged before it, verified when it was
    staged. A session open by the time the build is done makes it stage instead.
  - **`contract-follow` activates now**, session or not, because the user asked. When it cannot get a
    newer home it activates the staged one, which was verified when it was staged, and still fails,
    saying that there may be a newer one. A user may run it for themselves without privilege — a
    polkit rule lets each user start their own follow and no other.

  **An account's FIRST home is activated as soon as it is ready, at any of them.** One that has no
  home here has nothing under its session to rewrite, and staging would leave its user in an empty
  session until they logged out of it. They are advised to log out and back in, since what is already
  running started without the home. **Having a home means one was successfully activated here**: its
  mark is in the account's home, or, in one wiped since, the follow's state holds the edge key it
  wrote once an activation had succeeded, beside the root to restore. A root alone says nothing,
  because it is made before the activation. So a first home whose activation is under way is waited
  for, and one whose activation failed or was cut off is activated again by the next follow. Every
  later home is staged as above. And **a login at the greeter waits for a first home**, for ten
  minutes at most and never to the point of refusing the login: the one session that waits on a
  follow, since it is the one with nothing to open on
  ([0032](0032-the-greeter-brokers-greetds-protocol.md)). SSH, a console and another login manager
  do not wait.

  The moments share the account's follow state, so they run one at a time. The account lingers, so
  the user services a home starts outlive the session its activation ran in, including at boot with
  nobody logged in — and so its manager is up from boot, and a later login never starts it: a login
  and a logout are seen by the session, not the manager.
- **Publishing is the user's act of acceptance, and each user's alone.** The user commits their
  index, `contract-sign` signs a revision (the head by default) with a new serial and writes what
  names it — `contract.revision`, `contract.serial`, `contract.sig` in `users/<user>/` — which is
  committed and pushed to main. Pushing alone publishes nothing: a commit nobody signed
  publishes no revision, so it is never built, and it fails no follow either. One user publishing
  leaves every other user on the revision they published.
- **A publisher catches up rather than reacting.** `contract-publish` brings every user's published
  revision up to date with main: it publishes each **changed user** — whose rendered index or home
  derivations differ from those at their published revision, judged with the **publish files**
  (every member's `published.json` and `contract.*`) set aside — and nobody else, signing main's
  head for each and writing their `contract.*` files in one commit. A run after any gap catches up,
  a missed run costs nothing, and a second run publishes nothing. A changed user who fails is left
  where they were and named, and the others still publish; a push that loses a race is the
  caller's to retry. Comparing derivations rather than diffing files is what tells "touches
  nobody's home" from "touches everybody's" when a shared module changes. Setting the publish files
  aside is what makes a publish settle: a home whose derivation carries the whole source (`self`, a
  path into it) changes with every file, its own publish included, and would otherwise be
  republished by every run forever. Such a home is still republished by any other commit — its
  build may read the file that changed, so that is the honest answer. When a changed user's
  rendered index differs from main's, the run first commits the rendered indexes and signs that
  commit, since a follower reads the index out of the revision it builds.

### What a follow promises

- **Edge-triggered on what was signed.** A follow activates only when the signed content hash, the
  bound mode, or the host's own terms — its builder, posture and program-scope policy — change. The
  terms are keyed as **settings**, never as the store paths of the tools that carry them out, so a
  host that only moves its nixpkgs re-activates no home; its new packages reach the account through
  program scope. A home the user activated themselves stands until they publish again.
- **Activates only when the home would change.** When the package a follow builds is already the
  account's **active home**, the follow records the publish and its provenance, says it is already
  following, and activates nothing. The active home has ONE signal, and it is the contract's own:
  the mark `~/.local/state/contract/home`, a link to the contractPackage the account runs, left by
  whoever activated it through the contract — the route, and a user's **local activation** through
  `contract-activate-local <package>` (from `mkSourceTools`; a users repo's `just live` runs it).
  A package is the active home when its `activate` is the marked package's. Not home-manager's
  `current-home` generation: the contract depends on no home-manager, so it reads none of its
  state, and two signals could disagree. So a home the user activated themselves through the tool, then published,
  stands — at the follow of that publish, and at the activation of a home a login staged before
  they activated the same one. A home activated by other means (`home-manager switch`) leaves no
  mark: the next publish's follow activates over it.
  **The upgrade from 0.2.0 re-activates each followed home once.** 0.2.0 left no mark, and its edge
  key spelled the host's terms as store paths, so the first follow after the upgrade finds nothing
  activated, restores the last rooted home (below), and then builds the published home again,
  activating it only if it is not that one. A home the user activated by hand on 0.2.0 is replaced
  at that follow. Chosen over carrying the old spelling forward: it happens once, and the account
  ends on its published home.
- **Never goes back.** A published revision whose serial is older than the publish the account runs
  is refused: a source rolled back, a mirror that kept an old main, or an old publish replayed onto
  a new commit cannot return a home the user has since replaced.
- **Fails closed and keeps the last home.** An unreachable source, an unverifiable publish, a
  fetched revision whose tree is not the one signed, a revision that no longer publishes the bound
  mode, or a failed build leaves the current home in place. A commit on main that published nothing
  is none of these: the follow succeeds, already following.
  **The last home is the last *rooted* home**, not whatever the home directory holds. A host whose
  `/home` is tmpfs has no current home after a reboot, so a follow that finds nothing activated in
  the account's home first activates again the home it last rooted for the name, if any was ever
  activated here, before it fetches and whatever the fetch does; a home staged meanwhile, or a
  newer published revision, then replaces it as usual. The host must persist the follow's state
  directory for that — with it go the GC root and the serial *never goes back* holds to — and one
  that does not gets the fallback below. A machine that has never followed has the account with an
  empty home until it can. So does a home whose package carries no manifest this contract can read,
  or one for another user or mode: without it the mode check and program scope would have nothing
  to check. Each is a **failed follow**, said as one — the follow's unit fails — so a follow that
  reports success means the account runs the user's published revision. An unreachable source fails
  only after attempts that outlast a boot whose names resolve late, and a follow fetches with no
  cache to answer from, so it never reports a stale publish as current. A follow that runs past its
  start timeout — a fetch that never answers, an evaluation that never ends — is killed and failed
  too: a start joins the follow already running, so one that hung would hold every later one. The
  timeout is generous enough for a first build from source.
- **Tries a failed fetch again, and nothing else.** A machine that boots or logs somebody in before
  its network is up would otherwise keep the old home until the next boot or login. So when the
  follow a boot or a login asked for could not **fetch** — main's head, the published revision, or an
  input its lock names — systemd restarts it: at once (five seconds later), saying what failed and
  that it is trying again, then quietly, after about 30 seconds and rising to every 15 minutes. After
  about 24 hours awake it says it gave up, until the next boot, login or `contract-follow`. A bad
  signature, a refused publish or a failed build is not retried: trying again would answer the same.
  Nor is a source that is no flake, or whose lock is incomplete, though the command that fetches its
  inputs fails on it too: Nix is asked again offline, where a sound flake can be read and a broken
  one cannot.
  - Each try is a failed follow of its own, so the boot is released at the first, and between tries
    nothing runs and nothing is locked: a login during the wait starts a follow at once, and
    `contract-follow` and the last logout go ahead as ever. A staged home is activated after a failed
    try as after any failed follow.
  - **A login starts the schedule afresh**, whatever the tries before it had come to: its follow says
    that it is trying again, and does so five seconds later. systemd counts a plain start during the
    wait as one more retry of the schedule under way, so the login hook *restarts* a unit that is
    waiting, which stops nothing, and resets the count of one that is running, which it joins.
  - `contract-follow` never retries. The user asked, so it fails, says why, and they ask again.
- **Says what it is doing, in one place.** A follow keeps one record per account,
  `/run/contract-follow/<user>/status`: which run it is, the stage it is in or how it ended, and why
  it failed. `contract-follow --status` tells the user from it, over SSH and on a console too, and a
  failed `contract-follow` gives its reason rather than systemd's; the notification and the greeter
  read the same record. Whether a home is **staged** is read from the follow's state, where it
  already is, and not recorded twice.
  - The record holds **codes, never text**: every word is the contract's, so nothing a home's Nix
    prints reaches a desktop or a login screen. The account and root can read it, and only root can
    write it.
  - It **survives a killed follow honestly**. Only the run that began the record writes to it, and
    systemd runs a last step however that run ended, which marks an unfinished one as stopped, or as
    having taken too long. A reboot clears it. Between two tries there is no run, so whether there
    will be another is asked of systemd: a unit stopped during the wait reads as failed, not as being
    tried again. (A notification already shown says so only at the next change.) And a last logout
    that activates a staged home during the wait leaves the record alone, since what it says of the
    source is still so.
  - **A graphical account is notified** when a home starts to build, when it is staged and how to
    apply it, and when a follow fails or is tried again: one notification, replaced in place, and none
    when there is nothing new. A user service that starts with `graphical-session.target` sends it,
    because a boot's or a login's follow often starts before anything can show one. It only reads the
    record, so no session waits on it or fails with it. A desktop that never reaches that target has
    `--status` alone. `contract.follow.notifications = false` turns it off.
- **Never touches the account.** A newer revision's identity or modes reach the account only
  through the pin. Following can change what a home contains, never who gets in or what they may do.
- **Moves aside what it would overwrite.** Activation runs with a backup extension, so a file a
  settings app rewrote does not make every later follow fail.
- **Records what it did.** The activated revision, mode and package are written beside the follow's
  state: the provenance the host's lock used to carry. A staged home's are written apart from them,
  so a staged home is never mistaken for the one the account runs.
- **Applies program scope on every follow that succeeds** ([0016](0016-program-scope.md)): after
  an activation, and over the home it already runs. The system fetches and builds, so a
  daemon-restricted user still receives their home.

### Builds need no cache

A follower builds from source. Whatever caches the host already trusts are used, as Nix always uses
them; the contract requires none. One rule falls on the producer: **a published home must build
with import-from-derivation off**, because that is the posture it is built under. `contract-sign`
checks it before it signs, by evaluating every home the index publishes with IFD off — evaluation
only, so the check builds nothing.

Restricted evaluation refuses even a locked input already in the store, and `allowed-uris` cannot
match a repo URL followed by a query string. A follow therefore allows the **schemes** the source's
own lock uses. Flake evaluation stays pure, so every fetch must still be locked. A lock input on the
host's own filesystem — an absolute path outside the store, or a `file:` URL — is refused before
anything is fetched: the fetch runs as root, and the source's author chose the path.

### Who may publish

A host pins keys per principal and a signature names one user and lives in that user's
directory, so in a repo with several members each publishes for themselves, and alone: their
published revision moves, nobody else's does. One person may hold the key for every member of a
repo they control; that adds nothing to what write access already gave them.

## Trade-offs accepted

- **The host no longer reviews home content.** Whoever holds a publishing key can put code in that
  account on every host, at its next follow. The account stays confined and its access stays pinned,
  but where the account holds passwordless `sudo`, the key is as sensitive as that root. Keep it
  dedicated, off any host that runs agents, and ideally hardware-backed.
- **A host's lock no longer reproduces the machine as the user sees it.** Rebuilding from the lock
  gives the same accounts and the newest signed home. Rollback is the user's: publish an older
  revision (`contract-sign <user> <key> <rev>`), which a new serial carries forward.
- **Following needs the source reachable.** A private source needs a host credential to fetch — a
  read-only deploy key, say — and how a host gets read access is the host's business.
- **The publishing key can read whatever that credential reads.** A follow fetches the source's
  lock inputs as root, with the same credentials it fetched the source with, and the lock is the
  publisher's to write. So whoever holds the publishing key can lock any repository the host's
  credential reaches and have it copied into the store, where every account on the host can read
  it. Give a host a credential that reads the users repo and nothing else — a deploy key for that
  one repository, never root's own SSH identity or a token for the whole forge. The same holds
  for the home's evaluation: it runs with the host's Nix configuration, so a `fetchTree` on a
  scheme the lock allows presents the host's `netrc-file` and `access-tokens` too. A greeter has
  no such trade-off: it fetches, and evaluates, with no credentials at all.
- **A host cannot force a security patch onto a user's packages.** A nixpkgs CVE is fixed by the
  user updating their own lock and publishing; automating that is the producer's discipline, not a
  structural guarantee.
- **The one-nixpkgs invariant is relaxed.** A user owns their pin. The base closure is still shared
  when the user's nixpkgs matches the host's; only what differs builds.

## Consequences

- **The two binding paths converge.** A greeter and a build-time bind share one model for the home —
  fetch as data, verify, build under the posture, activate. "The declarative bind is the build-time
  version of the same handshake" is literal: the build-time part is the account and its powers.
- **A home change is one command and no host change.** The pin moves only when an account does.
- **The producer's overlays stay sandboxed.** An overlay is `nixpkgs → nixpkgs`, i.e. arbitrary
  code; it materializes only in the user's own home build, never in the host's system `pkgs`.
- **IFD is banned throughout, and that is load-bearing elsewhere.** It is what closes the
  auto-classification route in [0023](0023-no-classification-of-home-content.md).
- **The greeter is the same flow at a login prompt.** A walk-up's home arrives through the
  **home-arrival route** a follow runs — one program that fetches, verifies, decides by the same
  plan, builds with the same `contract.homeBuilder` under the tier's posture, roots the home against
  garbage collection, activates it with the same backup extension, applies program scope
  ([0016](0016-program-scope.md)) and records provenance. The route's state for the name is the
  seat's **walk-up record** ([0031](0031-a-seat-remembers-its-walk-ups.md)), so the greeter keeps
  *never goes back* by the follow's own rule. What still differs is what a walk-up seat lacks a pin
  for, and the person waiting at it:
  - **It decides the account and mode at runtime.** It selects the mode from the same published
    index before calling the route, and hands the route a **gate**: once the tree is verified and
    the plan would not refuse it, the gate authenticates the password, before anything is built;
    once the home is built, it provisions the account with the safe set, before activation. A
    follow has no gate and never touches the account.
  - **It may trust keys for any name**, and the route then pins a name to the first such key that
    publishes it; a follow verifies only keys the host pins for that principal.
  - **It fetches what a stranger typed**: only a git source anyone could reach — a publish points
    at a revision, so a tarball or a `path:` has nothing to publish — with none of the host's
    credentials, for the source, for every input its lock names and for whatever the home's
    evaluation fetches: no netrc, no access token, and no ssh for git or Mercurial, so neither a
    `git+ssh:` or `hg+ssh:` input nor an eval-time `fetchTree` reaches what the host's identity
    reads. A fetch that fails is tried once more, and the person waiting is told so; then the login
    ends, saying why, and they can try again
    ([0032](0032-the-greeter-brokers-greetds-protocol.md)).
  - **Its account may be new.** An account that does not exist runs no home, so the route
    activates one for it even when the name's record says the same tree was activated before.
  - **It restores no last home.** Nobody is admitted until the fetched tree says who they are, so a
    walk-up whose source is unreachable is refused before a home could matter; and a seat that
    greets walk-ups persists their homes ([0018](0018-greeter-runtime-flow.md)). A walk-up whose
    home holds nothing activated gets one activated at their next accepted login.

## Considered alternatives

- **Keep inline eval for hosts that want hard package enforcement** — retained for a while, then
  deleted with zero callers. Package restriction was never host-enforceable with daemon access
  ([0016](0016-program-scope.md)), which is precisely *why* the user owning content is coherent.
- **Pin a pre-built home through the host's lock** — the 2026-08 decision, reversed here. It kept
  the host accepting content it does not own, every change rebuilt every system the user was bound
  on, and reading it evaluated user Nix inside the system evaluation. Automating the bump fixes
  only the toil.
- **A pinned home as an opt-out, or as a first-boot floor** — rejected: two meanings for the pin,
  for a case (a machine that has never reached its source) that is rare and heals itself. The
  last rooted home is not that floor: it is a home this machine already followed, kept by the route,
  and it is never read from the pin.
- **Don't pin at all; provision accounts at runtime** — rejected. Privilege is build-time-only;
  identity decides who logs in to accounts that may hold `sudo`, so following it would hand the
  publishing key every host's access; and a host whose own account comes from a source it serves
  would lock itself out whenever that source is down.
- **A periodic timer** — rejected: it swaps homes mid-session for no reason the handshake has.
  Boot, login and on demand are the three moments.
- **Follow when the network comes up** — rejected: "online" is not "the source answers". On
  the boot this was decided from, `network-online` was reached while the forge's name did not yet
  resolve, and the VPN it sits behind still had no connection eight minutes later. Trying the fetch
  is the only test of the fetch.
- **Queue a second follow behind the one a login finds running** — rejected: the second would most
  likely fail as the first did, and only a login would ever ask for it.
- **Retry inside the follow** — rejected: it would hold the account's follow lock, and the boot, for
  as long as the source stayed away.
- **Activate at login** — the first login moment, revised 2026-12-10: the follow a login asked for
  activated as soon as it had built, under the session that was starting — the same mid-session
  swap the timer was rejected for. A login now stages, and the last logout or the next boot
  activates.
- **Stage a first home like any other** — the behaviour until 2026-12-23. It protected a session
  that had nothing in it, and a new user's first sight of the machine was an empty desktop with no
  word of why.
- **Notify from the follow itself** — rejected: it runs as root outside the session, and mostly
  before the desktop can show anything.
- **Ask for a follow from the user's own manager at login** — the first login trigger, replaced:
  the account lingers, so its manager starts once at boot and no later login reaches it. Login was
  boot-only in practice, and only a PAM session hook sees every session open.
- **Substitute published store paths from a cache** — rejected: it makes a cache part of the
  contract, and the source is enough.
- **A separate branch, repo or URL for the index** — rejected: the flake URL stays the user's one
  address, and the index travels with what it describes.
- **Git commit signatures** — rejected: a second trust mechanism beside the tree signature a greeter
  already verifies against host-pinned signers.
- **Sign the whole working tree, and follow the newest signed one** — the 2026-12-08 decision,
  revised 2026-12-10. Any commit, one user's publish included, invalidated every other member's
  signature, so publishing was always for everyone; every unsigned push to main failed every
  host's follow until somebody published, so a failed follow meant nothing; and the signer listed
  the working tree, so signing from a git worktree signed files no follower would fetch. A
  published revision keeps the whole tree signed, at a fixed commit.
- **Follow a separate branch per user** — rejected: the URL a user hands a greeter would then
  name one branch per person, and a directory on main costs nothing a branch would save.
- **Build the home from source inside the host's system evaluation** — rejected: that is inline
  evaluation again. A follow builds in an evaluation of its own, after verifying the tree, under the
  pinned posture.
