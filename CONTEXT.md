# CONTEXT

The domain glossary for the **host↔user contract** — the shared interface a NixOS fleet's hosts and
users agree on, so any host can enable any user. It is neither host nor user: it is the negotiated
interface between them, and it depends on nothing but nixpkgs `lib`.

This file is the vocabulary. When an issue, a hypothesis, a test name or an ADR names a domain
concept, use the term as defined here and avoid the synonyms called out under
[Terms to keep distinct](#terms-to-keep-distinct). The rationale for each decision lives in
[`docs/adr/`](docs/adr/); this is the index of *language*, not decisions.

## The north star

**Any seat host runs a greeter that takes a flake URL, a username and a password, and transparently
enables that user — with a desktop by default.** Nothing is declared in advance on either side. The
declarative bind is the build-time version of the same handshake, not the other way round: when the
two paths disagree about what a machine can run, the greeter is what the design is answerable to.

## The boundary

- **the contract** — the shared schema, the host-invariant realization and the derivation logic both
  sides agree on. Ships as `nixosModules.default` / `homeModules.default` (the umbrella), `lib` (the
  functions) and a data surface (`features`, `featureGroups`, `privilegedGroups`, `safeSet`,
  `modes`, `floorMode`, `greeterAffordances`). Neither host nor user.
- **host** — a machine config that imports the contract, binds users, and supplies **bindings**. It
  says exactly two kinds of thing: what this MACHINE can run (`contract.modes`, once for the box)
  and what each PERSON may do (`affordances`, at each bind). Sovereign on both.
- **user** — a public identity plus a **declaration** naming the session shapes it runs in and the
  home for each. Host-agnostic: it never names a host's `self`/inputs. Its own home secrets (if any)
  ride its own key, provisioned by its own home module — never through the contract.
- **users repo** — one directory per user: `users/<u>/{identity.json, user.nix}` plus whatever home
  modules the declaration points at. Lifting one user out into its own repo is a directory move.
- **umbrella / kit** — the assembled shipped surface (`kit.nix`). `nixosModules.default` = the
  `contract.modes` declaration + the `contract.users` account schema + `contract.exposed` + the
  package policy + the realization + the insecure-package aggregator. `nixosModules.greeter` = the opt-in reference runtime greeter.
  `homeModules.default` = the identity a home is handed, at `contract.identity`.
- **`contract.*`** — the one option prefix, written by BOTH parties on their own eval-side: the
  host's declarations and the values a bind writes back, and the user's own declaration in
  `user.nix`. There is no second prefix and none per party
  ([0026](docs/adr/0026-one-option-prefix-per-party.md)).
- **mechanism vs binding** — the contract ships generic **mechanism**; the host supplies only
  **bindings** (the display/desktop launch, the home builder, the trust-tier policy). The split
  keeps every fleet from re-implementing — and drifting on — the security-critical parts.

## Features and the registry

- **feature** — one entry in `features.nix`: a POWER a host confers on a PERSON, decided per bind.
  Per-entry fields: `grant`, `groups`, `privilegedGroups`. A feature has **no parameters**, and
  every feature in the registry is **privileged** — what a machine can *do* is a mode, not a
  feature, so what is left here is exactly the set that needs a deliberate per-person decision.
- **registry** — `features.nix`, the single source of truth for the feature vocabulary.
- **projection** — any surface *derived* from a registry (`featureGroups`, `grantedOptions`,
  `safeSet`; and from the mode registry, the user declaration schema and `floorMode`). Keys cannot
  drift across projections because there is one set of keys.
- **grantLib** — the grant-projection helper set computed once in the kit and *injected* into the
  realization, the greeter and the derivation logic. It single-sources the three folds every
  grant-reading site would otherwise re-derive: `grantedNames`, `grantedGroups`, and `safeDeclared`
  (the **privileged-group filter**). One owner ⇒ it cannot drift between eval sites.
- **safe set** — the features declaring no `privilegedGroups`, derived rather than listed. Today
  **empty**, so a greeter confers no feature at all: a stranger gets a *session*, not powers. The
  derivation is kept and the conformance suite asserts the emptiness as a **tripwire** — it fails
  the day a non-privileged feature is added, which is when a human should be asked whether somebody
  who just typed a URL at a login prompt ought to receive it.
- **an identity describes a person, never their powers** — `identity.json` carries who somebody is
  (name, email) and how they log in (hashedPassword, sshKey, trustedKeys). Nothing in it decides
  what an account may DO. It used to carry `extraGroups`, filtered by a deny-list of privileged
  names — so anything outside that list (`networkmanager`, say) reached the account unconditionally,
  which on the greeter path meant a stranger could grant it to themselves by editing their own file.
  It is gone: escalation is impossible because the vocabulary does not exist, which is the same
  structural argument [[confinement]] makes about the home.
- **privileged-group filter** — what is left of the old clamp. Nothing untrusted reaches it now, so
  its remaining job is keeping contract-owned data honest: a privileged group added to `modes.nix`
  would otherwise reach every account in that mode with no grant.

## Modes

- **mode** — the **session shape a home is BUILT for** (`cli`, `gui`) and, on the host side, a
  **capability of the machine**. Those are one vocabulary because they are one question asked from
  two ends: *can this box run a graphical session?* and *was this home built for one?* Exactly one
  mode per home, and no bind can change it. Declared in `modes.nix`.
- **the registries touch nowhere** — a mode used to name the feature a host afforded in order to run
  it, which laundered a machine capability through a per-user policy namespace. A host declares its
  modes directly now, so no value crosses between `modes.nix` and `features.nix`.
- **mode groups** — groups an account needs in order to RUN a session shape (a graphical session's
  input devices). They ride the **selected mode**, not a grant, because needing them is a property
  of running that session rather than a judgement about who is running it. Non-privileged by
  construction, and `accountPlan` filters them anyway — see [[privileged-group filter]].
- **floor** — the one mode every host runs and every selection falls back to (`cli`). Carried as a
  registry **flag**, not a rank: a future `mobile` is incomparable with `gui`, not below it. Exactly
  one mode carries it; zero or two is a named error.
- **mode parameters** — a mode's own knobs, declared beside it in `modes.nix` and appearing on
  `contract.<mode>` in a user's declaration. Today: `gui.desktop`. Parameters live on the thing they
  parameterise, so there is no second namespace to keep in step. They are **published** in the
  binding index as `modeParams.<mode>` — a projection of the registry's `options`, exactly as the
  declaration schema is — because a parameter is a fact about the user that a seat needs *before*
  it opens anything. A mode declaring none publishes `{ }`.
- **requested desktop** — the desktop a build-time-bound user asked a seat for: its entry in
  `contract.display.requestedDesktops`, `{ <user> = "<desktop>"; }`, the `desktop` parameter of
  every account a bind selected in a mode that carries one. Raw: `""` means the user left it to the
  seat's default. Read-only and derived by the realization, as `display.enabled` is; an account no
  bind wrote, and a greeter-bound user, are not in it (the greeter reads the parameter itself). What
  the seat makes of a request — which desktops it *offers*, what each name launches — is the seat's
  choice ([0030](docs/adr/0030-build-time-requested-desktops.md)).
- **runs** — the modes a host runs: the floor, plus whatever `contract.modes` declares
  (`runsWith`). It **filters the registry** rather than concatenating the declaration, which makes
  the declaration a SET rather than a sequence — order and duplicates wash out, a redundantly
  written floor collapses, and there is no spelling that excludes the floor.
- **fail-closed, and deliberately the opposite default to the home matrix** — a host enumerates what
  it runs, because the risk of the unknown here is *admitting* something (a box claiming a display
  it lacks). A matrix row subtracts, because there the risk is *omitting* (a home nobody built).
- **selection** — `runs ∩ published`; a non-floor mode wins, the floor is the fallback, an empty
  intersection is a hard error naming both sides, and two non-floor modes is a hard error rather
  than an invented ordering. Both the declarative bind and the greeter select through the same
  kernel.

## The user declaration

- **declaration** — `users/<u>/user.nix`, the whole of what a user says:
  `contract.<mode> = { enable; configuration; <that mode's parameters> }`. It is **not** a
  home-manager module: it is evaluated by bare `evalModules`, which is what lets a producer — and a
  greeter, over the published index — learn a user's modes without building anything.
- **configuration** — the home-manager module a mode's declaration points at, a `deferredModule` so
  reading the declaration never forces it. Two modes may name one module (the common case) or two
  (when the content genuinely differs).
- **enabled modes** — the declaration's enabled-name projection, and the only shape anything
  downstream consumes. Nothing defaults to enabled; a user enabling none is a named error, because a
  default would set a user's essential nature without the user having said anything.
- **the user has no feature voice** — which powers an account holds is the host's decision alone. A
  user-side veto would be a second authority over one value with nothing forcing the two to agree,
  and the refusal a user actually needs — *never give me a desktop* — is already expressible by not
  enabling the gui mode.

## Grants and confinement

- **affordance** — what a host is willing to confer on **one** user, stated as an argument to
  `bindContractUser`. It rides the bind, at the site that already names the user, so per-user
  variation needs no second mechanism and there is no host-wide default to inherit. It is
  *policy about a person* — never a fact about the machine, which is `contract.modes`.
- **grant** — what that user therefore holds, conferred on the **account at activation**. On the
  declarative path the grant *is* the affordance; at a greeter the affordance is the safe set. A
  grant can never change a **home**.
- **granted** — a grant seen as an *option path* (`contract.users.<u>.granted`), never an argument.
- **deny** — the *absence* of a grant. There is no active block anywhere in the contract.
- **realization** — the host-invariant map from `contract.users.<u>` to a system account, via the
  shared **account plan**. It also derives the one neutral display fact a host's display binding
  reads.
- **account plan** — the single pure `(identity, grants, mode) → account record`. TWO group sources
  meet in one union with one owner: what the MODE needs ∪ what the GRANT confers. There is no third
  — an account's groups are always decisions somebody else made. `realization.nix` renders it into `users.users` at build time; the greeter's
  `provision` renders the same record at login. The rule has one owner, so what an account gets
  cannot differ between them; how each RENDERS it is two programs, and conformance holds each to
  the record.
- **display surface** — `contract.display.enabled`, derived from the `display` flag on the modes
  this MACHINE runs. It follows the box, not its users: a seat has one before anybody is bound,
  which is what a greeter needs.
- **confinement** — a user's home is a home-manager module with **no system channel**: `users.users`,
  `security.sudo`, `boot.*`, `sops.*` are *unexpressible*, not merely rejected. Privilege escalation
  is impossible because the vocabulary to ask for it does not exist.

## Secrets

The contract handles **no secrets beyond the login credential**. `identity.json` carries a public
identity and a one-way `hashedPassword`; a user's own home secrets ride the user's own key,
provisioned by the user's own home module.

- **credential posture** — how strong a repo requires its `hashedPassword` hashes to be. Consumer-
  owned and opt-in (`mkIdentityPostureCheck { require = … }`), because a private repo may
  legitimately ship `$6$` while a public one needs memory-hard `$y$`. The loader imposes none.

## Hosts and trust

- **seat** — a host with a display, which is the kind that runs a greeter.
- **exposed** — a plain host fact an operator records (`contract.exposed`); the contract enforces
  nothing on it.
- **incapacity, not a ban** — a headless host does not *refuse* a desktop, it *cannot* run one. That
  distinction is what separates `contract.modes` from `affordances`, and it is why a host that
  declares no gui mode is not "denying" anybody anything.
- **tier** — the trust classification a seat binds a walk-up repo at. `tier1` (semi-trusted: signed
  by a host-trusted key, home persisted, restricted eval) is built; `tier2` (untrusted, ephemeral)
  is designed-for and deferred, and refused by name rather than silently downgraded.
- **Tier-1 eval posture** — the canonical `NIX_CONFIG` a follow and a greeter hand the home builder:
  `accept-flake-config = false` (the un-widenable linchpin — a repo cannot self-certify its own
  eval), `restrict-eval`, no IFD, sandboxed build, plus `allowed-uris` for the schemes the source's
  own lock uses. The build step is handed a **tier** and looks the posture up itself; tier2 has none
  and is refused there. A host may add restrictions, never remove them.

## The greeter and binding

- **greeter** — the reference runtime login path, a **follow** at a login prompt: prompt → fetch
  the source → **authenticate eval-free** on `users/<u>/identity.json` and the member's signature →
  select the mode from their published index → build that home through `contract.homeBuilder` →
  provision the account → launch the session. Fetch, build and activation are the follow's own
  steps, run by the same programs. Its programs: a **front end**, the **broker**, the **bind
  helper** and the **first-home helper**. Opt-in per seat; replaceable, as long as a replacement
  honours the ordering and confers at most the safe set. What it *offers* is the machine's own
  `contract.modes`, frozen to a store file at build time — so a seat without a display no longer
  claims to run a graphical session, which a contract-level constant did.
- **data before code** — authenticate on inert data before any of the user's Nix is evaluated. Eval
  is not a sandbox.
- **homeBuilder** — `contract.homeBuilder`, invoked as `<builder> <src> <username> <mode>` by a
  follow and a greeter alike; null builds the source's own contractPackage. The **mode is the
  caller's answer**, not the binding's: a seat never hardcodes one.
- **walk-up** — a person at a greeter seat whose account the seat does not declare: they type their
  source's URL, and the seat learns who they are from it. _Avoid_: "guest", "stranger account".
- **walk-up record** — what a seat remembers about a walk-up name: the **home-arrival route**'s
  state for it when a greeter calls the route (`/var/lib/contract-greeter/walk-ups/<user>/`), the
  newest **publish serial** it accepted for the name and, when a wildcard key
  (`contract.greeter.trustedSigners`) published it, that key's fingerprint, pinned on first use.
  Recorded as soon as the route's gate admits the person, before the account can change. A
  returning walk-up whose tree is older, or signed by another key, is refused before its password
  is compared. Root-owned seat state that outlives the account: only the seat's operator frees a
  name, by removing its record ([0031](docs/adr/0031-a-seat-remembers-its-walk-ups.md)). Kept apart
  from a follow's state for a **bound** account (`/var/lib/contract-follow/<user>/`): the same
  route writes both, with the same rules, into the directory its caller names. Not the host's
  **pin**. A name the host pins keys for (`contract.trustedSigners.<user>`) is governed by those
  keys, and its record pins no key. An account the seat did not provision — one the host declares,
  say — is no walk-up, and gets no record.
- **front end** — the program a person at a greeter seat sees and types into: any program that
  speaks greetd's protocol (agreety by default, ReGreet, tuigreet), chosen by the host. It never
  knows the contract exists. _Avoid_: "greeter" for this program alone, "login UI".
- **broker** — the greeter's unprivileged half, between greetd and the **front end**, speaking
  greetd's protocol to both: it passes a declared account's conversation straight through — but for
  the wait for a **first home**, once greetd has accepted the login — holds a walk-up's
  (URL, password, progress) itself, asks a question again rather than pass on a **stray reply** (one
  nobody gave to that question), and chooses the session from the desktop the person picked or,
  failing a pick, the published one
  ([0032](docs/adr/0032-the-greeter-brokers-greetds-protocol.md)). _Avoid_: "proxy", "shim".
- **bind helper** — one of the greeter's two privileged programs (`contract-greeter-bind`), root,
  one instance per connection on a socket only the **broker** can reach. It fetches and selects the
  mode, then hands the walk-up to the **home-arrival route** with its gate — authentication and
  provisioning; the broker asks greetd for the session. Between the stages it reports, its server
  says how far along one is, from the counts in Nix's log and never its names.
- **first-home helper** — the other privileged program (`contract-greeter-first-home`), root, one
  instance per connection on a socket only the **broker** can reach. It starts the **follow** of
  one followed account that has no home here yet and says how it goes, from its **follow status**.
  It answers for no other account, and every way it can end opens the session.
- **provision** — the runtime, shell-side equivalent of the realization: it fully realizes the
  account from `identity.json` plus the safe-set grant, so a greeter user realizes identically to a
  build-time one — modulo the `greeter-users` seat marker, which is seat infrastructure rather than
  part of the portable account.
- **binding index** — `contractUsers.<system>.<user> = { identity; modes; modeParams; contractPackages }`,
  plain data, the producer's output. Rendered into each member's **published index**, which is what
  a host and a greeter actually read: select by *reading*, never by building every home to inspect
  a manifest.
- **source** — the user's repo. A host holds it twice: **pinned**, as a plain source tree (`source`
  in a bind), which the bind reads the account out of; and **unpinned**, at its flake URL (`url`),
  which a follow fetches the home from. Both are per-user with a top-level default, so one host can
  bind across repos — and a user who names their own `source` names their own `url` with it. A
  host may evaluate a source's Nix only in an evaluation of its own under the pinned posture —
  **never inside the host's system evaluation**.
- **url** — a source's flake URL: the one address a user has, the same one a greeter is handed.
  Never resolved through a flake registry: the URL is the source, not a name a registry entry could
  redirect.
- **published index** — the binding index rendered as a file **inside the user's directory** of the
  source (`users/<user>/published.json`), one entry per system, naming the homes the source
  publishes and holding no store path. It is what a bind reads, so a host binds without evaluating
  the source at all, and a user without one cannot be bound.
- **published revision** — the commit of the source a user has published, and what a follow and a
  greeter build for them. Named on main in `users/<user>/` —
  `contract.revision` (the commit and the **content hash** of its whole tree), `contract.serial`
  and `contract.sig` — and signed per user, by a key a host pins for that user, over the user, the
  serial, the commit and the content hash. The **whole tree** at that commit is what is signed,
  since a home's build may read any of it. A commit on main that publishes nothing changes no
  user's published revision, and one user publishing moves only their own. A fetched revision whose
  tree is not the one signed is refused, by its own message. _Avoid_: "pointer" or "release" as the
  name for it; "signed set" (the whole working tree, signed as it stood, before 2026-12-10).
- **content hash** — the sha256 of a listing of every file in a tree (its bytes, whether it is
  executable, where a symlink points), sorted by path: what a publish signs about its revision,
  and what a follow is triggered by.
- **publish serial** — the integer `users/<user>/contract.serial`, signed with the published
  revision, that only grows from one publish to the next. A follow refuses a publish whose serial is
  older than the one the account runs, so an old publish put back at the source does not verify its
  way back in; a
  greeter seat refuses one older than its **walk-up record** for that name.
- **publish** — the user's act of committing their published index, signing that commit as their
  **published revision** with a new serial (`contract-sign`), and pushing that to main. Each
  user publishes alone. Pushing a commit is not publishing: only a published revision is followed,
  and a commit nobody signed fails no follow. Usually done by the **publisher**, not by hand.
- **publisher** — whoever runs `contract-publish` over a users repo — CI, or a service on a host
  that holds the publishing key — and the only party besides humans that may push to its main. A
  run brings every user's published revision up to date with main: it publishes each **changed
  user** and nobody else, so a run after any gap catches up, a missed run costs nothing, and a
  second run publishes nothing. A changed user who fails stays on their published revision and is
  named; the others still publish.
- **changed user** — a user whose rendered index on main's head differs from the one committed at
  their published revision; or the derivation of any home their index publishes (every system,
  every mode) differs between the two, both evaluated with the **publish files** set aside; or
  whose published revision is not in main's history, or who has none. What the publisher
  publishes. A commit that changes no user's homes or index changes no user, so it publishes
  nobody — and a publish, which changes only publish files, never makes anybody a changed user, so
  a second run publishes nothing. A home whose derivation carries the whole source (`self`, or a
  path into it such as `"${./.}/init.el"`) changes with any other file, so its user is changed by
  any commit: its build may read that file. _Avoid_: "dirty user", "affected user".
- **publish files** — what a publish writes in a member's directory and nothing else should:
  `published.json` and the three `contract.*` files. A change confined to them is never, by
  itself, a change to anybody's home.
- **local activation** — a user activating a home they built themselves on one machine, before it
  is published, through the contract's `contract-activate-local <package>` (a users repo's
  `just live`). It leaves the contract's **active-home mark**, so it stands on that machine: a
  follow that builds the same home from their publish finds it the **active home** and activates
  nothing over it, and a follow of a different publish replaces it — a follow is edge-triggered on
  what was signed. So a user who changes a home and then pushes it sees it at once where they
  activated it, and everywhere else once it is published. A home activated by other means
  (`home-manager switch`) leaves no mark, so it is not recognised. _Avoid_: "hot reload", "live
  home".
- **the index key and the identity are ONE answer** — a host binds by the key and gets an account
  named by `identity.username`; the producer refuses to publish a user where the two disagree. The
  name a host writes therefore does SELECTION, never naming.
- **contractPackage** — what a producer publishes per home: the activation script plus a
  `contract-manifest.json` sidecar freezing `{ version, username, packages, mode }`.
- **follow** — the act that brings a bound account's home up to date: fetch main's head at the
  source's `url`, verify the user's **published revision** on it against keys the host pins, fetch
  that revision and check its content hash, build the home for the bound mode under the pinned
  posture, activate it as the user — when the **edge key** moved and the package is not already the
  **active home**. It runs at boot, at login and on `contract-follow`; at login it **stages** the
  home rather than activating it, and at boot it activates only with no session open — but a **first
  home** it activates at once. Any reason it declines — unreachable, unsigned, the mode no longer
  published, a failed build — keeps the current home and is a failure, said as one. A failed *fetch*
  alone is **retried**, for a boot's or a login's follow: at once, then less and less often for
  about a day awake; `contract-follow` fails and is asked again. Also a verb: a host *follows* a
  user's home. A follow is the first caller of the **home-arrival route**.
- **first home** — the home a follow brings a bound account that has none on this machine: none was
  ever successfully ACTIVATED here. It is activated as soon as it is ready, session or not, and a
  login at a greeter waits, for a while, until it is active. A home that is only rooted — its
  activation under way, failed or cut off — is still a first one; a home wiped by a reboot is not,
  since the **last rooted home** comes back.
- **follow status** — the one record a follow keeps of what it is doing
  (`/run/contract-follow/<user>/status`): the run, its stage or how it ended, and the cause when it
  failed. It holds codes and never text, belongs to the run that began it, and is gone after a
  reboot. That a failed fetch is still being **retried** is read off systemd beside it.
  `contract-follow --status`, the desktop notification and the greeter's wait all read it. It does
  not say whether a home is **staged**: the follow's state does. _Avoid_: "progress file".
- **staged home** — a home a follow has fetched, verified, built and GC-rooted for a bound account
  but not activated, because a session is using the home: what a login's follow leaves. It is
  recorded under the follow's state (`/var/lib/contract-follow/<user>/staged/`) with its own
  provenance, apart from the **active home**'s (`/var/lib/contract-follow/<user>/provenance`), and
  activated at a moment no session uses the home — when the user's last session closes, or at boot
  with nobody logged in — or at once by `contract-follow`, which the user asked for, even when that
  cannot reach the source for a newer one. A follow that finds the account already running the
  published revision discards it. _Avoid_: "pending home".
- **last rooted home** — the home a follow last activated for a name, rooted against garbage
  collection in the follow's state (`/var/lib/contract-follow/<user>/home`). It is the "last home" a
  failed follow keeps: a follow that finds nothing activated in the account's home — no
  **active-home mark**; a `/home` on tmpfs, after a reboot — activates it again before fetching,
  and only then. A host with an ephemeral root must persist the state directory; without it a
  wiped home stays empty until a follow succeeds.
- **edge key** — what a follow records once the account runs a home, and activates only when it
  changes: what was signed (the **content hash**), the bound mode, and this host's **terms** — its
  builder, the programs its program-scope policy allows and the tier's posture, as SETTINGS, never
  the store paths of the tools that carry them out. So a commit nobody signed, another user's
  publish, or a host that only moved its nixpkgs activates nothing, and a home the user activated
  themselves stands. _Avoid_: keying on the commit, or on the host's build step as a store path
  (0.2.0).
- **active home** — the home an account runs now, as the contract knows it: the contractPackage
  the **active-home mark** names. A contractPackage is the active home when its `activate` is the
  marked package's, so two builds of one home are one active home. A follow whose built package is
  already the active home records the publish and its provenance, says it is already following,
  and activates nothing. _Avoid_: reading it off home-manager's `current-home` — the contract
  depends on no home-manager, and two signals could disagree.
- **active-home mark** — `~/.local/state/contract/home`, a link in the account's home to the
  contractPackage it runs: the active home's ONE signal. Left by whoever activates a home through
  the contract — the home-arrival route, activating a home or finding it active already, and a
  **local activation**. A home without it has nothing activated in it, and only then does a follow
  restore the **last rooted home**.
- **home-arrival route** — the one program (`contract-home-arrival`) that owns the order a home
  arrives by: [restore the **last rooted home**, for a follow whose home holds nothing activated]
  → fetch main's head as data → verify the user's published revision → fetch it and
  check its content hash → refuse an older serial than
  the name has had, or a key other than the one it was pinned to → check the index still publishes
  the mode → build under the tier's posture → GC root → activate as the user, unless the package is
  the active home already → program scope → provenance — or, asked to stage, GC root as the
  **staged home** and stop. Its callers hand it only what differs between them: the source, the user, the mode
  somebody else decided, the signers, the tier, the fetch attempts and — for a greeter, whose
  account does not exist in advance — a **gate** that admits the person (a walk-up's name, then
  their password) before anything is built or written for the name, and provisions the account
  before activation. Each caller also names where the route keeps its state and how it signs its
  journal lines. A follow and a greeter login are its two callers.
- **followed home** — a user's home as their **published revision** describes it. The user
  accepts a new one by publishing; no host change is involved. Every home is a followed home: a
  bind binds an **account**, never a home. _Avoid_: "latest home", "live home", "pinned home".
- **pin** — the revision of a source a host's lock names. It decides the **account** (identity,
  modes) and nothing else, so a host moves it only when an account changes.
- **coupling guard** — a host may activate a home only if it is a home for the mode that was
  selected. Selection satisfies it by construction; the shared build step refuses a package whose
  manifest freezes another mode, which covers a host's own `homeBuilder` answering wrongly.
- **matrix subtraction guard** — a mode this host runs and this user runs in, which this system's
  home matrix took away, is a disagreement with no home to bind. Without it, selection would quietly
  fall back to the floor and activate a terminal home on a graphical seat with no message at all.
- **exclusion refusal** — the same disagreement with a different owner: the mode is missing because
  the USER excluded it on this system, which the binding index records in `excludedModes`. Checked
  before the matrix subtraction guard, and worded so a reader never edits a matrix row that took
  nothing away ([0029](docs/adr/0029-a-user-may-exclude-a-system.md)).

## The producer surface

- **member** — one user in a users repo, resolved once: `{ name; dir; identity; declaration }`. It
  is what everything downstream takes, so no path is re-derived and no file is read twice.
- **member set** — `mkMembers { usersDir }`, the contract's one answer to *who is in this users repo
  and what does each one say*. A directory holding no member at all is a named error, never an empty
  set that bakes nothing while every output stays green.
- **home matrix** — `mkHomeMatrix { systems }`: which modes each system bakes. Declared as
  **subtraction** — a row names only what its seats CANNOT run — because an under-bake is silent and
  an omitted mode must therefore default to baked. A contract that gains a mode bakes it everywhere
  with no consumer edit. Its systems must be **bindable**.
- **bindable system** — a system a contract seat can exist on: one `lib.systems.elaborate` parses as
  Linux (`bindableSystem`). The matrix, `mkContractHome`, `mkContractUser` and a user's exclusions
  admit nothing else,
  because the consumer half is NixOS modules and a home baked for a seatless system is a binding
  artifact nothing can bind ([0028](docs/adr/0028-only-bindable-systems.md)). A Mac runs its home
  WITHOUT the contract: the users repo builds it from the same declaration.
- **excluded system** — `contract.<mode>.excludedSystems`, the user's own statement that a mode's
  home cannot be built for a system. Subtractive like a row, and per mode like `configuration`. It
  narrows what is BUILT, never what the user runs in: `modes` is unchanged and the gap is recorded
  in the index's `excludedModes`. Must be spelled as nixpkgs' own double (`x86_64-linux`): a triple
  names the same platform but matches no build, so it is refused rather than left to exclude nothing.
- **row** vs **modes** — a **row** is what a fleet *declares* into `mkHomeMatrix`
  (`{ <mode> = bool; }`); **modes** is what it *returns* (`[ <mode> ]`). They sit either side of one
  function; a consumer never writes what the fold reads.
- **home** — one built home, identified by its mode: `homes.<system>.<user>.<mode>`. What a
  consumer's checks read; a follow and a greeter build its contractPackage.
- **CLI adapter** — `homeConfigurations.<user>-<mode>`, the flat shape home-manager's own CLI
  resolves, returned by the producer over the same homes. Nothing in the contract reads it: a host
  binds through the published index and builds the contractPackage. The flat naming is not a fleet's
  choice — home-manager quotes the fragment before it reaches Nix, so no nested spelling resolves —
  and being *external and identical for every users repo* is precisely why it has one owner rather
  than a fold per repo.
- **default system** — which system the CLI adapter publishes on (`defaultSystem`). The one thing
  the adapter cannot derive, because a CLI fragment carries a user and a mode and has nowhere to put
  a third. A fleet baking for one system is not asked; a multi-system fleet that stays silent is
  refused when the adapter is read, never before.
- **publication** — a system's row ∩ the modes the user runs in, minus the modes the user excludes
  there. The fold intersects *before* it
  builds, so a home nobody could bind is never built. A system baking none of a user's modes
  publishes an empty index entry there rather than refusing: the matrix is fail-**open** on
  coverage, and the refusal belongs at the bind, where both sides can be named.
- **hostFacts** — the whole of what a home is told: `{ mode; platform; exposed }`. `granted` is
  deliberately absent — no grant can affect a home, so showing one the grant set would be showing it
  something it must not use.

## Program scope and package policy

The contract governs **system effects** (privilege, services, groups). **Program scope** — which
applications a user runs — is the user's own concern, and advisory whenever daemon access is
present.

- **package policy** — `contract.packagePolicy.allowedPrograms`: after activation, the host
  replaces `~/.nix-profile` with the intersection of that list and the user's manifest packages —
  for a followed home and a greeter's walk-up alike, since both arrive by the home-arrival route.
  Meaningful for a **daemon-restricted** user (no `nix-daemon` grant), for whom that profile is the
  only store they can reach.

## Testing

- **conformance suite** — the contract's own synthetic proof: adversarial worlds probing the
  decision logic (the filter DROPS, the guard FIRES), with no host repo and no home-manager.
- **reference implementations** — `examples/users` and `examples/fleet`: the positive space a
  consumer copies, and where home-manager actually lives. The synthetic suite borrows real atoms
  from them, **never the reverse**.
- **check kit** — `check-kit.nix`: the proofs a CONSUMER runs over its OWN repo
  (`mkConfinementCheck`, `mkIdentityPostureCheck`, `mkHomeEvalCheck`, and `mkMemberChecks` folding
  the three over a member set), plus `mkClaimReport` and `mkProofPrelude`, which prove nothing and
  own how a suite REPORTS what it found. A third thing beside the two above: the contract ships the
  **technique**, never the verdict, because the material — a repo's real imports, identities and
  homes — is on the far side of the boundary ([0025](docs/adr/0025-consumer-check-kit.md)).
- **seat harness** — the seat-host scaffolding the conformance suite owns (boot base, greeter
  preamble, greetd wiring) plus the fixtures a seat test varies against, so a runtime proof is a
  record of what it VARIES. Published as the `testing.mkSeatHarness` output. The THIRD surface
  beside `lib` and the check kit, and the one that hands over a MACHINE rather than a function or a
  technique — it boots a seat; the claim stays the caller's. Named at the flake surface because its
  one consumer outside the suite (the reference fleet's end-to-end greeter test) must not read the
  oracle's file layout ([0022](docs/adr/0022-oracle-and-reference-fleets.md)).
- **claim report** — a suite's own output, through `mkClaimReport`: named claims rendered
  `ok`/`FAIL`, execution proofs threaded in as build inputs, non-zero exit if anything failed. Two
  KINDS of claim — an **eval claim** (`{ name; ok; }`, a boolean already decided) and an **execution
  proof** (a derivation whose being built IS the verdict, for a claim only answerable from realized
  content).
- **proof prelude** — `mkProofPrelude "<proof name>"`, the shell side of the same ownership: the
  `fail <message>` an execution proof opens its builder with, which names the proof it speaks for.
  A report decides at eval; a proof decides in shell, and both decisions have one owner.
- **positive control** — the legitimate case a negative check must still ACCEPT. Without it a
  harness that rejects everything reads as a passing check. Asserted before the negative claim, so
  a broken harness is reported as one.
- **anti-vacuity** — a fold over nothing produces nothing and reports success, so the failure is
  invisible. Every empty-input case in this repo is a hard error, and every negative claim carries a
  positive control.

## Terms to keep distinct

- **`contract.modes`** (what the MACHINE can run — a capability) vs **`affordances`** (what a PERSON
  may do — a policy). Never call a mode an affordance, and never say a host "grants gui": it runs
  the gui mode, and the mode carries its own groups.
- **affordance** (what a host is willing to confer) vs **grant** (what an account holds) vs
  **granted** (the option path). One word, one type; do not introduce a third spelling.
- **deny** is the *absence of a grant*, never a "veto" or a default-open block.
- **ban / prohibition** is reserved for a real security *rule*. A headless host lacking a greeter is
  **incapacity**, not a ban.
- **mode** vs **grant** — a mode is what a home IS; a grant is what a host confers on an account at
  activation. A grant can never change a home; a bind can never change a mode. Never say "the gui
  grant" when you mean the gui mode, and never call the mode set a grant set.
- **mode** is one word for one value: the matrix row, the builder's argument, the published key, the
  manifest field and `hostFacts.mode`.
- **declaration** (what a user says, in `user.nix`) vs **configuration** (the home-manager module a
  mode points at). The first is read as data; the second is built.
- **desktop** vs **session type** — **desktop** (`contract.gui.desktop`) is the user's intent, an
  experience that travels with the user as a published mode parameter, and the only thing the
  contract carries. **Session type** (`wayland`/`x11`) is not a contract concern at all: the seat's
  launch command owns it.
- **walk-up record** vs **pin** — two things that each remember something about a user, held by
  different parties: the **pin** is the host's lock naming a source revision for a bound account;
  the **walk-up record** is the home-arrival route's state for a **walk-up** name — serial and
  first-use key — kept by the same rules as, but apart from, the state it keeps for a bound
  account's home. A host pinning signers for a
  name (`contract.trustedSigners.<user>`) is a third: a trust binding, not a record. Never call a
  walk-up record "a pin".
- **active home** vs **staged home** vs **last rooted home** — three homes a followed account can
  have at once, said apart by where each is recorded. The **active home** is what the account RUNS
  now, by the contract's mark in the home (`~/.local/state/contract/home`), whoever activated it.
  The **staged home** is one a login's follow built and verified but has NOT activated yet
  (`/var/lib/contract-follow/<user>/staged/`). The **last rooted home** is the one the route last
  activated and ROOTED for the name (`/var/lib/contract-follow/<user>/home`) — what it restores
  when the mark is gone. A local activation makes the active home differ from the last rooted one;
  a login makes a staged home differ from both. Never call the staged or the rooted home "current".
- **published revision** vs **pin** — two revisions of the same source, chosen by different
  parties: the **pin** is the revision the HOST's lock names, and decides the account; the
  **published revision** is the one the USER signed, and decides the home. Neither moves the other.
- **user secret** is ambiguous on its own — say *public identity*, *hashedPassword*, or *feature
  secret* (and note the contract handles only the first two).
- **program scope vs system effects** — do not conflate "the host decides feature grants" with "the
  host decides what programs can run."
- **member set vs home matrix** — the member set answers *who is in this users repo*; the home
  matrix answers *which modes this fleet bakes, per system*. Never let a hand-listed set of names
  stand in for either.
- **bake is a verb, and only a verb** — "fails the bake", "baked under". The object is a **home**,
  or once published a **contractPackage**.
- **`contractPackage` vs `activationPackage`** — `contractPackage` is the contract-level
  content-addressed flake output (activation + manifest sidecar); `activationPackage` is
  home-manager's own term for the derivation that activates the home. `contractPackage` wraps it.
- **the contract version** — ONE number (`version.nix`, owned by the release job). It is the repo's
  release version *and* what a manifest declares *and* what `readManifest` refuses a mismatch on.
  There is no separate "wire format" version: a counter over the manifest's field set would gate
  only those fields, while the producer↔consumer agreement is also the activation, the account plan
  and the mode groups ([0024](docs/adr/0024-versioned-releases.md)). Say **the contract version**,
  never "the manifest version" or "the release version" as if they were different things.
- **compatibility line** — a version's leftmost non-zero component (`1.9.3` → `1`; `0.3.9` → `0.3`),
  the part a BREAKING change moves. Two versions are compatible exactly when their lines match, so a
  published package keeps binding until a **major** release. Say *compatible* / *incompatible*, never
  "same version": an older release on the line is accepted, and that is the guarantee.
- **an incompatible version is a refusal, not a warning** — a manifest off this contract's line is a
  hard, named error. There is no migration path and no advisory mode: a major release moved the
  agreement, and a bind would assemble an account against realization code the home was never built
  for. A followed home's manifest is written by the contract the SOURCE locks, so the user stays on
  a host's line by updating their own contract and publishing; the host's
  `users.inputs.contract.follows = "contract"` keeps only the pin's reading in step.

## Load-bearing invariants

- The contract **depends only on nixpkgs `lib`** — no `self`, no `inputs`, no secrets backend, no
  package, and **no home-manager**. Every home-manager-shaped thing arrives by injection.
- **The user controls their own nixpkgs pin**: the home is baked by the producer, so there is no
  one-nixpkgs constraint.
- **Privilege is build-time-only.** A greeter confers the safe set and nothing else, and the safe
  set is derived from the registry rather than maintained. It is currently empty, so a greeter
  confers nothing at all.
- **A machine capability is not a power.** What a box can run is declared once for the box; what a
  person may do is decided at the bind that names them. Nothing has to agree between the two,
  because they answer different questions.
- **A grant rides the bind and can never change a home**; **a mode is what a home IS and no bind can
  change it.**
- **The user's declaration is typed and carries no freeform**, so a misspelled mode or parameter is
  an eval error in the user's own repo rather than a user nothing can bind.
- **A user can only see what it may vary on** — a home is handed the mode it was built for and no
  grant at all.
- **Data before code** — authenticate on `identity.json` before evaluating any user Nix.
- **A missing check reads exactly like a passing one**, so nothing is allowed to fold over nothing.
