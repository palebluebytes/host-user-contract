# The contract kit — a pure function of nixpkgs `lib` that ASSEMBLES the contract from its two
# registries: it computes their projections (the data), then wires the derivation logic (./lib.nix)
# and the umbrella modules (./modules.nix) and returns the public surface. It depends on NOTHING
# but `lib` — no `self`, no `inputs`, and no home-manager — which is what lets the contract be a
# standalone flake (./flake.nix wraps this).
{ lib }:
let
  registry = import ./features.nix;
  # THE DIAGNOSTIC MODULE — the one owner of what the contract says when it refuses. Imported HERE
  # and injected into everything that refuses (./lib.nix, ./check-kit.nix) rather than imported
  # separately by each, so "one voice" is one instance rather than a convention two files keep —
  # which also means the suite unit-tests the instance the guards actually use.
  diag = import ./diagnostics.nix { inherit lib; };
  # The MODE registry — the second single source beside the feature one, and the backbone of the
  # user-facing surface: a user's whole declaration is a projection of it.
  modeRegistry = import ./modes.nix { inherit lib; };
  # The USER DECLARATION schema, projected off the mode registry: `contract.<mode> = { enable;
  # configuration; <the mode's own parameters> }`. It is a plain module, evaluated by bare
  # `evalModules` (no home-manager), which is what lets the producer and a greeter read a user's
  # modes without building anything.
  userOptions = import ./contract-user.nix { inherit lib modeRegistry; };

  # --- projections of the single registry (the data) ---
  # Groups that are privilege-protected before any feature has been written to grant them.
  # Each entry here is a "todo": move it into a feature's `privilegedGroups` when the
  # feature is added rather than listing it here.
  reservedPrivilegedGroups = [ "kvm" ]; # no feature grants kvm yet
  privilegedGroups = lib.unique (
    lib.concatMap (f: f.privilegedGroups or [ ]) (lib.attrValues registry) ++ reservedPrivilegedGroups
  );
  featureGroups = lib.mapAttrs (_: f: (f.groups or [ ]) ++ (f.privilegedGroups or [ ])) (
    lib.filterAttrs (_: f: f ? groups || f ? privilegedGroups) registry
  );

  # The grant-projection helper set (issue #28, deepening candidate 04): the single owner of the
  # three folds every grant-reading site would otherwise re-derive — the granted-feature-names
  # projection, the grant→groups fold, and the privileged-group clamp. Computed once here (over the
  # featureGroups/privilegedGroups projections above) and injected into the realization and greeter
  # modules and the derivation logic (./lib.nix) exactly as featureGroups/privilegedGroups are, so
  # the privileged-group filter is single-sourced.
  grantLib =
    let
      # Granted-feature-names projection: the enabled feature names in a grant attrset
      # `{ <feature> = bool; }` (the registry's grantedOptions shape).
      grantedNames = grants: lib.filter (f: grants.${f} or false) (lib.attrNames grants);
    in
    {
      inherit grantedNames;
      # grant→groups fold: the privileged + input groups the enabled features of a grant confer.
      # Takes a grant (the same shape grantedNames does), so both folds compose over one input.
      grantedGroups = grants: lib.concatMap (f: featureGroups.${f} or [ ]) (grantedNames grants);
      # The privileged-group filter. Nothing UNTRUSTED reaches it any more — an identity cannot
      # name groups at all — so its remaining job is to keep contract-owned data honest: a
      # privileged group added to `modes.nix` would otherwise reach every account in that mode with
      # no grant. Named for what it does rather than for what used to feed it.
      withoutPrivileged = groups: lib.filter (g: !lib.elem g privilegedGroups) groups;
    };
  # The grant option fragment: ONE BOOL PER FEATURE, `{ <feature> = bool; }`. It is the shape of
  # every grant-ish value in the contract — what a host affords at a bind, and what an account was
  # granted — so the grant algebra needs no normalising shim anywhere. There is no `.enable` suffix:
  # a feature never carried a second flag, and features are ATOMIC (ADR-0008), so a word that never
  # varied was ceremony.
  grantedOptions = lib.mapAttrs (_: f: lib.mkEnableOption f.grant) registry;

  # The shared account plan (issue #30): the single pure `accountPlan (identity, grants) → account
  # record`, closed over grantLib so its clamp + grant→groups fold are single-sourced (issue #28).
  # `realization.nix` renders it into `users.users` at build time; the greeter's runtime provisioning
  # renders the same record to data (issue #31), so the two adapters cannot drift.
  inherit (import ./account-plan.nix { inherit lib grantLib modeRegistry; }) accountPlan;

  # --- closed-over modules + option fragments ---
  realization = import ./realization.nix {
    inherit accountPlan modeRegistry;
    inherit (contractLib) runsWith;
  };
  identityOptions = import ./identity.nix { inherit lib; };
  identityJson = import ./identity-json.nix { inherit lib identityOptions; };

  # THE HELD FORM of the identity option set, and the only form either surface declares. A holder
  # is handed its identity and cannot author it: `readOnly`, so a second definition is an eval
  # error rather than a merge, and no `default`, because the module system counts one as a
  # definition and a defaulted readOnly option could never be defined at all (lib/modules.nix).
  # The defaults live on in `identity.nix` as the declaration of what an omitted field becomes,
  # read by `identityJson.resolveIdentity` and by nothing else.
  #
  # ONE projection for BOTH surfaces, made here rather than twice in modules.nix: the posture is
  # the same claim on either side of the boundary — a bind writes a host account's identity once,
  # a producer writes a home's once — and two spellings of it could drift.
  heldIdentityOptions = lib.mapAttrs (
    _: o:
    removeAttrs o [ "default" ]
    // {
      readOnly = true;
    }
  ) identityOptions;
  # The manifest module: the single owner of the `contract-manifest.json` schema — the seam
  # `mkContractPackage` writes through and a follow reads the built home's mode through.
  manifest = import ./manifest.nix { inherit lib; };

  # The check kit: the proofs a CONSUMER runs over its own repo (ADR-0025).
  checkKit = import ./check-kit.nix { inherit lib diag; };
  # …and, on the same public surface but NOT one of its proofs, how a suite REPORTS what it found —
  # at eval (`mkClaimReport`) and in a proof's own shell (`mkProofPrelude`).
  # A sibling import rather than a member of `check-kit.nix`: everything in that file fails LOUDLY
  # at eval with a named message, and these two put their verdict deliberately in the BUILDER, so
  # folding them in would make that file's own header false (issues #87, #91).
  claimReport = import ./claim-report.nix { inherit lib diag; };

  # The PUBLISHED INDEX and the published revision (./published.nix), and FOLLOWING (./follow.nix).
  published = import ./published.nix {
    inherit lib manifest modeRegistry;
    inherit (identityJson) identityFile;
  };
  # The Tier-1 eval POSTURE and everything that enforces it (./posture.nix).
  posture = import ./posture.nix { inherit lib; };
  # A follow's decision, as a pure plan its script carries out (./follow-plan.nix).
  followPlan = import ./follow-plan.nix { inherit lib; };
  # What a follow records of itself, and the words everybody is told it in (./follow-status.nix).
  followStatus = import ./follow-status.nix { inherit lib; };
  follow = import ./follow.nix {
    inherit
      lib
      published
      posture
      followPlan
      followStatus
      ;
    inherit (manifest) manifestFileName;
  };

  # --- the two substantial pieces, split out for focus ---
  contractLib = import ./lib.nix {
    inherit
      lib
      registry
      modeRegistry
      manifest
      grantLib
      userOptions
      diag
      published
      follow
      ;
    inherit (identityJson) resolveIdentity loadIdentity;
  };
  modules = import ./modules.nix {
    inherit
      lib
      realization
      heldIdentityOptions
      grantedOptions
      ;
    inherit (contractLib) modeNames floorMode;
  };

  # The opt-in reference greeter: a SEPARATE nixosModule a seat host enables, not part of
  # nixosModule.default (a headless host wants the schema, not the greeter). It is the one module
  # that references real packages — supplied by the host's `pkgs`, so the contract FLAKE still
  # inputs only nixpkgs `lib`. It is closed over what a greeter affords, the modes that makes a
  # seat run, and the identity.json filename it authenticates on.
  greeterModule = import ./greeter.nix {
    inherit lib modeRegistry;
    inherit (contractLib)
      greeterAffordances
      runsWith
      ;
    inherit (posture) tier1EvalConfig;
    inherit (identityJson) identityFields;
    # The member layout, the published revision's verifier, the lock's schemes and the default
    # builder — shared with following, so a walk-up login and a followed home agree on all four
    # (ADR-0011).
    inherit published follow;
  };
in
{
  # ── Public DATA surface ──────────────────────────────────────────────────────────────────────
  # Introspection for consumers: the vocabulary this contract speaks, so a host or a users repo
  # reads the names rather than re-spelling them.
  features = registry;
  inherit
    featureGroups
    privilegedGroups
    ;
  # The MODE registry, exposed exactly as `features` is and for the same reason: it is the
  # vocabulary a consumer reads — the names a per-system matrix row may take away, the keys a
  # user's declaration is written under, and (through `description`) what each mode IS. The FLOOR
  # travels beside it because it is derived, not declared: a consumer asking "what does a host that
  # affords nothing run?" must not have to re-scan the registry for the flag.
  modes = modeRegistry;
  inherit (contractLib)
    safeSet
    floorMode
    greeterAffordances
    ;
  inherit (posture) tier1EvalConfig;

  # The identity.json schema, exposed so a host/greeter can introspect the jq-readable shape it
  # authenticates against before any eval.
  inherit (identityJson) identityFile identitySchema;

  # ── Public FUNCTIONS ─────────────────────────────────────────────────────────────────────────
  # The package-level kernels (mkContractPackage/mkContractPackageForHome) and the bind's data half
  # (bindAccount/readMember) stay INTERNAL — see `internal` below.
  lib = {
    inherit (posture) renderNixConfig;

    # ── CONSUMER (a host) — the whole of it ──────────────────────────────────────────────────
    # bindContractUsers `{ source; users; all ? false }`: a host's whole user list in one call.
    # Each entry is that person's affordances, plus an optional `source` when they come from
    # somewhere other than the default. `all = true` binds everybody the source publishes.
    #
    # bindContractUser `{ source; username; affordances }` is the singular underneath — the true
    # partner of `mkContractUser`, and what a host binding one user reaches for. Both read the
    # binding index, take the modes the machine runs, select one, confer what was afforded, and
    # realize the account.
    inherit (contractLib) bindContractUser bindContractUsers;

    # ── PRODUCER (a users repo) ──────────────────────────────────────────────────────────────
    # mkMembers: the MEMBER-SET derivation over a users directory —
    # `{ <name> = { name; dir; identity; declaration; }; }`, the contract's one answer to "who is
    # in this users repo, and what does each one say" (ADR-0014).
    mkMembers = args: contractLib.mkMembers (args // { inherit (identityJson) loadIdentity; });

    # mkHomeMatrix: the per-system HOME MATRIX over `contract.modes`. The caller declares its whole
    # matrix as one fact — `{ <system> = { <mode> = bool; }; }`, a row per system it bakes, each
    # row naming only the modes that system's seats CANNOT run — and gets the subtraction plus its
    # guards. Which modes a fleet bakes stays the fleet's; the SHAPE of the declaration is the
    # contract's (ADR-0012).
    inherit (contractLib) mkHomeMatrix;

    # mkContractFleet `{ members; homeMatrix; pkgsFor; buildHome; defaultSystem ? null }` → the
    # whole published surface
    # (`{ homes; homeConfigurations; packages; contractUsers; systems; pkgsBySystem; }`). The
    # fleet-level producer, and the one a multi-user repo calls: it owns the members × system ×
    # mode fold, the output merges, the once-per-system `pkgs`, and the flat `<user>-<mode>`
    # home-manager CLI adapter over `defaultSystem` — a naming rule forced on every users repo
    # from outside (ADR-0012). Package-free by injection (ADR-0014).
    mkContractFleet =
      args: contractLib.mkContractFleet (args // { inherit (identityJson) loadIdentity; });

    # The two rungs below the fleet, for a producer whose bake is not a full cross-product:
    #   - mkContractUser (singular): bake ONE user's homes into contractPackages + its
    #     `contractUsers.<sys>.<user>` index entry. The per-user partner of bindContractUser.
    #   - mkContractUsers: that mapped over a member set and merged.
    mkContractUser =
      args: contractLib.mkContractUser (args // { inherit (identityJson) loadIdentity; });
    mkContractUsers =
      args: contractLib.mkContractUsers (args // { inherit (identityJson) loadIdentity; });

    # mkContractHome: the producer HOME builder — the contract-owned composition (umbrella +
    # baseline + the desktop dotfile + the mode's own `configuration` + the identity/home.* inline
    # module + the hostFacts specialArg), applying the consumer's own
    # `homeManagerConfiguration` verbatim (ADR-0014). A caller passes only its own side:
    # `{ homeManagerConfiguration; pkgs; member (or memberDir); mode; stateVersion; … }`.
    mkContractHome =
      args:
      contractLib.mkContractHome (
        args
        // {
          inherit (identityJson) loadIdentity;
          inherit (modules)
            homeModule
            homeBaselineModule
            ;
        }
      );

    # The identity.json loader: parse + validate + resolve, for a consumer reading an identity
    # outside the member set (a greeter fixture, a hand-driven build). It returns a COMPLETE record,
    # which is what both option surfaces require now that neither carries defaults.
    #
    # `resolveIdentity` is the same completion without the file: what a consumer assembling an
    # account BY HAND needs, since a partial record handed to either surface leaves fields with no
    # definition and no default, and forcing one is an error.
    inherit (identityJson) loadIdentity resolveIdentity;

    # evalUser `{ userFile }` → a user's evaluated declaration, `{ <mode> = { enable;
    # configuration; … }; }`. The producer reads every declaration through this; it is public so a
    # consumer can answer "which modes does this user run in?" without building anything, which is
    # the same question a greeter asks over the published index.
    evalUser = { userFile }: contractLib.evalUserFile userFile;
    # …and its enabled-name projection, so a caller asking that question does not re-derive it.
    inherit (contractLib) enabledModesOf;
    # bindableSystem `system` → whether a contract seat can exist there (Linux, by nixpkgs' own
    # parse). Public so a users repo that ALSO builds homes for a machine with no seat — a Mac —
    # can keep those systems out of its matrix by the contract's own rule rather than a copy of it
    # (ADR-0028).
    inherit (contractLib) bindableSystem;

    # ── The CHECK KIT — the proofs only a consumer can run, over material only it has ─────────
    # ADR-0025; `check-kit.nix` carries each signature.
    #   - mkConfinementCheck: does this repo's REAL module set still have no system channel?
    #   - mkIdentityPostureCheck: does this repo's own members carry the credential posture THIS
    #     repo has chosen?
    #   - mkHomeEvalCheck: does everything this repo BAKES for one user actually evaluate, on every
    #     system it bakes for?
    #   - mkMemberChecks: all three applied across a whole member set in ONE call.
    inherit (checkKit)
      mkConfinementCheck
      mkIdentityPostureCheck
      mkHomeEvalCheck
      mkMemberChecks
      ;

    # …and beside them, the two entries here that prove NOTHING: how a suite of named claims REPORTS
    # itself — the `ok`/`FAIL` fold, the execution proofs threaded in as build inputs, and the
    # non-zero exit — and, for the shell side of the same question, the prelude an execution proof
    # opens its builder with, whose `fail` names the proof it speaks for. Same surface and same
    # package-free rule as the four above, different question (`claim-report.nix` carries both
    # signatures, and why they are one file).
    inherit (claimReport) mkClaimReport mkProofPrelude;

    # mkSourceTools `pkgs` → `{ sign; verify; publish; activateLocal; }`: the producer's
    # `contract-sign <user> <key> [<rev>]`, which signs a member's published revision; the
    # publisher's `contract-publish <key>`, which publishes every changed user on main; the
    # `contract-verify` a follower runs; and `contract-activate-local <package>`, a user's local
    # activation, which a follow of the same home recognises. One file owns them all, so they cannot
    # hash a tree, or mark a home, differently (ADR-0011).
    inherit (follow) mkSourceTools;
  };

  # ── INTERNAL ─────────────────────────────────────────────────────────────────────────────────
  # NOT flake outputs. An entry is here when something IN THIS REPO must import it by name and a
  # public export would be wrong — usually the conformance suite proving a kernel in isolation, but
  # not only: `accountPlan` is imported at LOGIN TIME by the greeter's `contract-account-plan`
  # tool, which re-evaluates it from a pinned contract source (`greeter/account-plan-eval.nix`), so
  # this attrset is load-bearing at runtime and must not be renamed to something that says "for the
  # tests".
  internal = {
    # The steps a follow and a greeter login share — fetch, build, activate (./follow.nix). Internal
    # because a host reaches them only through a bind or the greeter; exposed so the follow VM can
    # drive the fetch step on its own and prove it consults no registry.
    inherit (follow) mkHomeTools mkHomeArrival;
    # The posture's own shell (lock schemes, on-host lock refusal, tier dispatch), exposed so the
    # suite can drive it table-first rather than only through a VM's build.
    inherit posture;
    # A follow's decision as a pure plan (./follow-plan.nix): proven by the suite, and executed at
    # runtime by the follow's `contract-follow-plan`, which re-imports it from the contract source.
    inherit followPlan;
    # A follow's status record and its reader (./follow-status.nix), each run by the suite.
    inherit followStatus;
    # The DIAGNOSTIC MODULE itself. Every refusal in this repo is `diag.say`'s output, and the shape
    # rules are provable only at that constructor (the argument is in ./diagnostics.nix), so the
    # suite unit-tests it directly. NOT a consumer surface — how the contract phrases its own
    # refusals is not a facility to build on — which is why it is `internal` and not `lib`.
    inherit diag;
    # The floor kernel behind `floorMode`, taking a mode registry explicitly. Internal because no
    # consumer needs it — `floorMode` is the answer — and exposed because its two failure
    # directions are only demonstrable against a synthetic registry (see lib.nix).
    inherit (contractLib) floorOf;
    # The run-set derivation: what a machine DECLARED → the modes it runs. Exposed so the suite can
    # claim things about the derivation itself rather than only through a whole bind.
    inherit (contractLib) runsWith;
    # The SELECTION kernel, taking the floor explicitly. The registry has ONE non-floor mode, so
    # "two rich modes is a hard error" is only demonstrable against a synthetic world.
    inherit (contractLib) selectModeOver;
    # The home-matrix kernel, taking the upper bound to narrow instead of closing over `modes`: the
    # suite cannot otherwise prove that a contract which GAINS a mode extends every system's bake.
    inherit (contractLib) homeMatrixOver;
    # THE LOAD-BEARING REFUSALS, AS DATA. Each is a kernel above with its guard chain returned
    # rather than raised, so the suite can assert that these messages NAME what they promise to
    # name and not merely that they fire (the argument, and the split's shape, are in
    # ./diagnostics.nix). These are the sites whose message IS the diagnosis rather than a label on
    # one: a non-mode matrix key bakes the full set while reading as restricted, an uncovered
    # member's missing check reads exactly like a passing one, and the bind's two refusals are
    # distinguishable ONLY by what they say.
    inherit (contractLib)
      featureNamesUnguarded
      floorUnguarded
      selectionUnguarded
      homeMatrixUnguarded
      bindModeUnguarded
      ;
    inherit (checkKit) memberChecksUnguarded;
    # The bind, split at its one read (ADR-0011): `readMember` reads a pinned source as data, and
    # `bindAccount` is everything after it. The suite drives the second with fabricated members and
    # proves the first against a committed source tree; `published` is the index's own renderer
    # and reader, so a fabricated member is rendered exactly as `publish` renders a real one.
    inherit (contractLib) bindAccount readMember;
    inherit published;
    # The package-level kernels the public surface bakes and binds THROUGH.
    inherit (contractLib)
      mkContractPackage
      mkContractPackageForHome
      ;
    # The USER DECLARATION schema module, so the suite can evaluate a synthetic declaration against
    # the real options rather than a copy of them.
    inherit userOptions;
    # The shared account plan — the entry with a RUNTIME consumer as well as a test one (see
    # above). The greeter-provision VM asserts the runtime render reproduces the BUILD-TIME account
    # for a fixture identity, proving build↔runtime parity from the ONE plan both adapters execute.
    inherit accountPlan;
    # The manifest schema owner: the producer/consumer seam, exposed so the conformance suite
    # proves the write→read round-trip and generates its fixtures through it.
    inherit (manifest)
      writeManifest
      readManifest
      manifestFileName
      contractVersion
      versionsCompatible
      ;
    # The out-of-universe probe set: the negative space `mkConfinementCheck` probes with, exposed
    # so the umbrella's own proof reads the SAME list rather than keeping a second copy of "what a
    # user must not be able to say".
    inherit (checkKit) outOfUniverseProbes;
  };

  # The umbrella modules (one per eval-side) + the opt-in reference greeter + the home baseline,
  # which is SEPARATE from the umbrella because it sets home-manager options and the umbrella must
  # stay evaluable with none present.
  inherit (modules)
    nixosModule
    homeModule
    homeBaselineModule
    ;
  inherit greeterModule;
}
