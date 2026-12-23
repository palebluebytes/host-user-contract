# Conformance domain: the reference greeter module — the NORTH-STAR path — and the Tier-1
# restricted-eval posture it applies. Eval-level claims (the present-but-unbound litmus, the FIXED safe-set
# grant, the pinned eval posture) plus two EXECUTION proofs built as sub-derivations: the eval-free
# auth flow and the restricted-eval enforcement. Returns those drvs so ./default.nix builds them.
{
  lib,
  pkgs,
  toolkit,
  greeterModule,
  greeterAffordances,
  runsWith,
  safeSet,
  tier1EvalConfig,
  renderNixConfig,
  # The producer's `contract-sign`, so the Tier-1 fixture is signed exactly as `publish` signs.
  mkSourceTools,
  # The published index's owner (../published.nix), which renders the Tier-1 fixture's index.
  published,
}:
let
  inherit (toolkit) eval;

  # The opt-in greetd + eval-free-bind + provision module. Present-but-UNBOUND must turn nothing
  # on; ENABLED it wires greetd to the broker, conferring the (empty) safe set.
  greeterUnbound = eval [ greeterModule ];
  seat =
    modes:
    eval [
      greeterModule
      {
        contract.modes = modes;
        contract.greeter.enable = true;
        contract.homeBuilder = "/run/current-system/sw/bin/true";
      }
    ];
  greeterOptions = (toolkit.base [ greeterModule ]).options;
  # A seat WITH a display, and one without. The pair is the point: what a greeter offers a stranger
  # is now a property of the machine, so these two must differ — and before the machine capability
  # existed they could not.
  greeterBound = seat [ "gui" ];
  greeterHeadless = seat [ ];

  # Whether a seat offering a desktop under `name` evaluates as far as the program greetd runs,
  # whose seat file carries every desktop name and whose session list runs `contract-desktop
  # <name>` for each. A name the marker round-trip cannot carry must stop the seat here, at eval.
  seatOffers =
    name:
    (builtins.tryEval (
      builtins.seq
        (eval [
          greeterModule
          {
            contract.greeter.enable = true;
            contract.homeBuilder = "/run/current-system/sw/bin/true";
            contract.greeter.desktops.${name}.command = "true";
          }
        ]).services.greetd.settings.default_session.command
        true
    )).success;

  # Whether a seat may set its progress interval to `n`, as far as the program greetd runs.
  progressEvery =
    n:
    builtins.tryEval (
      builtins.seq
        (eval [
          greeterModule
          {
            contract.greeter.enable = true;
            contract.greeter.progressInterval = n;
          }
        ]).services.greetd.settings.default_session.command
        true
    );

  # The auth-flow EXECUTION test (the CANONICAL eval-free auth): pull the
  # actual shipped `contract-greeter-auth` script out of the enabled greeter's systemPackages and
  # run it against the PORTABLE reference user's real identity.json. It must accept the right
  # password and reject a wrong one / a mismatched username — having read only data (`jq` + libc
  # crypt), never the user's Nix. Whether the tree is PUBLISHED is not auth's question any more: it
  # is the home-arrival route's verify step, run before auth is asked, and proven below on the
  # shared `contract-verify` with the very signers file a seat renders.
  authScript =
    lib.findFirst (p: lib.hasInfix "contract-greeter-auth" (p.name or ""))
      (throw "conformance: contract-greeter-auth not found in the greeter's systemPackages")
      greeterBound.environment.systemPackages;
  # The reference fleet's PORTABLE user — her real directory, her real username and the cleartext
  # behind her real `hashedPassword` — borrowed by role through the toolkit's reference seam
  # (../conformance/toolkit.nix), so this proof names no path and no person.
  inherit (toolkit) referenceSecret;
  portable = toolkit.referenceUsers.portable;
  portableSrc = portable.dir;
  # The username the AUTH SCRIPT matches on is the one inside `identity.json`, not the directory
  # name — so this reads the identity, and ./members.nix is what keeps the two spellings honest.
  portableName = portable.identity.username;
  # The Tier-1 fixture's index, rendered by its owner: on this contract's line and publishing no
  # home, so `contract-sign`'s check has nothing to evaluate in the stand-in flake.
  emptyIndex = pkgs.writeText "published.json" (builtins.toJSON (published.renderPublished { }));
  authFlowTest =
    pkgs.runCommand "contract-greeter-auth-flow"
      {
        nativeBuildInputs = [
          authScript
          pkgs.openssh
          pkgs.git
          (mkSourceTools pkgs).sign
          (mkSourceTools pkgs).verify
        ];
      }
      ''
        export HOME=$PWD
        # A SOURCE holds members under `users/<u>/` (ADR-0011): the portable user's real identity,
        # laid out as a users repo lays it out.
        mkdir -p src/users/${portableName}
        cp ${portableSrc}/identity.json src/users/${portableName}/identity.json
        src=$PWD/src

        echo "# right password ⇒ accepts"
        printf '%s\n' '${referenceSecret}' | contract-greeter-auth "$src" ${portableName}

        echo "# wrong password ⇒ rejects"
        if printf '%s\n' 'wrong-password' | contract-greeter-auth "$src" ${portableName} 2>/dev/null; then
          echo "FAIL: a wrong password was accepted" >&2; exit 1
        fi

        echo "# username mismatch ⇒ rejects (no impersonation)"
        if printf '%s\n' '${referenceSecret}' | contract-greeter-auth "$src" someone-else 2>/dev/null; then
          echo "FAIL: a mismatched username was accepted" >&2; exit 1
        fi

        # --- sha512crypt hash format ---
        # The auth script re-hashes with libc crypt (via perl), which is ALGORITHM-AGNOSTIC: it
        # reads the stored `$id$` prefix and applies the matching KDF, exactly as /etc/shadow does.
        # Proving that needs both branches driven, so the two fixtures are deliberately split by
        # algorithm:
        #   - the reference user above carries $y$ yescrypt — the REAL shipped identity, since
        #     examples/users is a public repo, and a public repo takes the yescrypt posture;
        #   - this synthetic fixture carries $6$ sha512crypt — legal under the PRIVATE-repo
        #     posture, and the branch a roaming user from a private repo will arrive with.
        # A format-handling regression on either therefore cannot pass conformance unnoticed. The
        # cleartext is the same canonical secret; only the stored format differs.
        mkdir -p sha512-src/users/sixto
        cat > sha512-src/users/sixto/identity.json <<'IDENTITY'
        {
          "name": "Sha512 Fixture",
          "username": "sixto",
          "hashedPassword": "$6$PlK5/zSEHPgdAG32$FCvLAFwEDuoUxclrrYNQ4Q1PgQ3F8SSQpCZYiRy5/H0pDp/Ppjtg88cnsJ0t2sjsn.u5sp2NxrGxuzKc/.ctq/"
        }
        IDENTITY

        echo "# sha512crypt: right password ⇒ accepts (the \$6\$ branch)"
        # A LITERAL, not `referenceSecret`: the hash above is a frozen blob, so this cleartext
        # cannot follow the reference fleet rotating its own. It is the same secret today and
        # says so in prose; tying it to the atom would break this fixture the day that changed.
        printf '%s\n' 'correct-horse-battery-staple' | contract-greeter-auth sha512-src sixto

        echo "# sha512crypt: wrong password ⇒ rejects"
        if printf '%s\n' 'wrong-password' | contract-greeter-auth sha512-src sixto 2>/dev/null; then
          echo "FAIL: a wrong password was accepted against the sha512crypt fixture" >&2; exit 1
        fi

        # --- Tier 1: the member must be PUBLISHED by a key that governs the name ---
        # A published source: a git repository holding the member's directory with its index, the
        # root flake.nix and flake.lock, and the member's published revision, signed — made by the
        # producer's own `contract-sign`, and checked by the shared `contract-verify` the route
        # runs. What the verifier answers about the tree itself is ./published-revision.nix's.
        export GIT_AUTHOR_NAME=p GIT_AUTHOR_EMAIL=p@example.invalid \
          GIT_COMMITTER_NAME=p GIT_COMMITTER_EMAIL=p@example.invalid
        ssh-keygen -q -t ed25519 -N "" -C trusted -f trusted
        ssh-keygen -q -t ed25519 -N "" -C attacker -f attacker
        ssh-keygen -q -t ed25519 -N "" -C pinned -f pinned
        mkdir -p signed/users/${portableName}
        cp src/users/${portableName}/identity.json signed/users/${portableName}/identity.json
        cp ${emptyIndex} signed/users/${portableName}/published.json
        echo '{ outputs = _: { }; }' > signed/flake.nix
        echo '{}' > signed/flake.lock
        git init -q -b main signed && git -C signed add -A && git -C signed commit -q -m tree
        cp -r signed bypin
        (cd signed && contract-sign ${portableName} ../trusted)
        (cd bypin && contract-sign ${portableName} ../pinned)
        fp() { ssh-keygen -lf "$1.pub" | cut -d' ' -f2; }
        # The files a seat renders: keys for ANY name (`*`), keys pinned PER PRINCIPAL, or both.
        printf '* %s\n' "$(cat trusted.pub)" > trusted-signers
        printf '* %s\n' "$(cat attacker.pub)" > attacker-signers
        printf '${portableName} %s\n' "$(cat trusted.pub)" > principal-signers
        printf 'somebody-else %s\n' "$(cat trusted.pub)" > other-principal-signers
        { cat trusted-signers; printf '${portableName} %s\n' "$(cat pinned.pub)"; } > pinning

        # The verifier answers `<serial> <revision> <content> <key> <governed>`: what to hold the
        # name to.
        verified() { # <tree> <signers> <expected key> <expected governed>
          answer=$(contract-verify "$1" ${portableName} "$2") || { echo "FAIL: $1 by $2 was refused" >&2; exit 1; }
          read -r s _ _ k g <<<"$answer"
          [ "$s $k $g" = "$(cat "$1/users/${portableName}/contract.serial") $3 $4" ] || { echo "FAIL: $1 by $2 answered '$answer'" >&2; exit 1; }
        }
        refused() { # <what> <tree> <signers>
          if contract-verify "$2" ${portableName} "$3" >/dev/null 2>&1; then
            echo "FAIL: $1 was accepted" >&2; exit 1
          fi
        }

        echo "# tier1: a key trusted for ANY name publishes a name no host pin governs"
        verified signed trusted-signers "$(fp trusted)" any

        echo "# tier1: the key pinned for THIS principal ⇒ accepts, governed by the host's pin"
        verified signed principal-signers "$(fp trusted)" principal

        echo "# tier1: a name the host pins is governed by its pin alone"
        verified bypin pinning "$(fp pinned)" principal
        refused "a key trusted for any name, signing a name the host pins" signed pinning

        echo "# tier1: the same key pinned only for ANOTHER principal ⇒ rejects"
        refused "a key pinned for somebody else" signed other-principal-signers

        echo "# tier1: a signature by an UNTRUSTED key ⇒ rejects"
        refused "a signature by an untrusted key" signed attacker-signers

        echo "# tier1: no signature at all ⇒ rejects"
        refused "an unsigned repo" "$src" trusted-signers

        echo "eval-free auth flow OK" ; touch $out
      '';

  # The restricted-eval EXECUTION test: prove the contract's PINNED Tier-1 posture, when
  # rendered to NIX_CONFIG exactly as the greeter hands it to the homeBuilder, actually RESTRICTS a
  # real Nix eval — not just that the attrset spells the right words. We run the very renderer the
  # greeter uses (renderNixConfig tier1EvalConfig) into NIX_CONFIG, then evaluate a hostile
  # expression that reads a host file. Under the posture restrict-eval=true MUST block it; without
  # the posture the same eval succeeds (the control), proving the posture is what restricts.
  tier1NixConfigFile = builtins.toFile "tier1-nix.conf" (renderNixConfig tier1EvalConfig);
  restrictedEvalTest =
    pkgs.runCommand "contract-tier1-restricted-eval"
      {
        nativeBuildInputs = [ pkgs.nix ];
      }
      ''
        export HOME=$PWD NIX_STATE_DIR=$PWD/nix/var NIX_STORE_DIR=/nix/store

        # A host file OUTSIDE the store the hostile expression tries to read by absolute path.
        secret=$PWD/host-secret
        echo "a host file no user repo should reach" > "$secret"
        expr="builtins.readFile \"$secret\""

        echo "# control: a hostile readFile evaluates WITHOUT the posture"
        nix-instantiate --eval --expr "$expr" >/dev/null \
          || { echo "FAIL: the control eval did not even run" >&2; exit 1; }

        echo "# the contract's pinned posture (via NIX_CONFIG) BLOCKS the same hostile readFile"
        export NIX_CONFIG=$(cat ${tier1NixConfigFile})
        if nix-instantiate --eval --expr "$expr" >/dev/null 2>err; then
          echo "FAIL: restrict-eval did NOT block a host-file read under the pinned posture" >&2
          exit 1
        fi
        grep -q "access to absolute path" err || grep -qi "restricted" err \
          || { echo "FAIL: blocked, but not by the restricted-eval policy:" >&2; cat err >&2; exit 1; }

        echo "tier1 restricted-eval posture OK (restrict-eval enforced via NIX_CONFIG)"
        touch $out
      '';
in
{
  drvs = {
    greeterAuthFlow = authFlowTest;
    tier1RestrictedEval = restrictedEvalTest;
  };

  assertions = [
    {
      # What a greeter affords: default-open over the safe set — it enables exactly
      # the runtime-eligible features, no operator choice, no more.
      name = "greeterAffordances: exactly the safe set (default-open, nothing beyond it)";
      ok =
        (lib.sort (a: b: a < b) (lib.attrNames greeterAffordances) == lib.sort (a: b: a < b) safeSet)
        && lib.all (n: greeterAffordances.${n}) (lib.attrNames greeterAffordances);
    }
    {
      # A greeter affords AT MOST the safe set, so a
      # runtime-bound user can never receive a privileged-group feature — escalation is
      # impossible by construction, not by a deny rule.
      name = "greeterAffordances: affords no privileged-group feature (no escalation)";
      ok = lib.all (f: !(lib.elem f (lib.attrNames greeterAffordances))) [
        "containers"
        "sudo"
        "virtualization"
        "nix-daemon"
      ];
    }
    {
      # The litmus: the greeter ships in the eval but a host that does not enable it gets
      # nothing — greetd stays off, no seat is bound.
      name = "greeter: present-but-unbound turns nothing on (greetd disabled)";
      ok = !greeterUnbound.services.greetd.enable;
    }
    {
      # greetd runs the BROKER (ADR-0032), never a UI of the contract's own: the front end is the
      # host's, and by default the stock text greeter from greetd's own package.
      name = "greeter: enabling it wires greetd to the broker, fronted by agreety by default";
      ok =
        greeterBound.services.greetd.enable
        && lib.hasSuffix "/bin/contract-greeter-broker" greeterBound.services.greetd.settings.default_session.command
        && lib.hasInfix "/bin/agreety " greeterBound.contract.greeter.frontEnd
        && lib.hasInfix "contract-desktop Default" greeterBound.contract.greeter.frontEnd;
    }
    {
      # ReGreet hides a message after five seconds, so the default must come round sooner; and a
      # host whose front end cannot take a stream of messages turns the updates off (ADR-0032).
      name = "greeter: a long stage is updated often enough for every default front end, or never when the host says null";
      ok =
        greeterBound.contract.greeter.progressInterval < 5
        && (progressEvery null).success
        && !(progressEvery 0).success;
    }
    {
      # Its description says what it is, but it is no knob: a host's documentation does not list it.
      name = "greeter: a first home is waited for ten minutes at most, which is no public option";
      ok =
        greeterBound.contract.greeter.firstHomeLimit == 600
        && greeterOptions.contract.greeter.firstHomeLimit.internal;
    }
    {
      # A desktop's NAME is one word of a marker command (`contract-desktop <name>`), which a front
      # end hands back and greetd re-parses with `sh`: a name with a blank, a quote or any other
      # shell syntax would come back as something else. And `Default` is the session list's own
      # entry, the published desktop, so no desktop may take it.
      name = "greeter: a desktop's name is a plain word the session list can carry, never Default";
      ok =
        seatOffers "plasma"
        && seatOffers "gnome-46.x_wayland"
        && !(seatOffers "my desktop")
        && !(seatOffers "x;touch")
        && !(seatOffers "it's")
        && !(seatOffers "-dash")
        && !(seatOffers "Default");
    }
    {
      # What stays host-side (ADR-0032): no auto-login, and greetd's own session settings untouched.
      name = "greeter: sets no initial_session (no auto-login) and no source_profile";
      ok =
        !(greeterBound.services.greetd.settings ? initial_session)
        && !(greeterBound.services.greetd.settings ? source_profile);
    }
    {
      # The runtime affordance is FIXED to the safe set — not an operator choice,
      # impossible to widen here. So a greeter login can never receive a privileged feature.
      name = "greeter: what a seat affords is fixed to the safe set, unwidenable";
      ok =
        greeterBound.contract.greeter.affordances == greeterAffordances
        && !(lib.elem "containers" (lib.attrNames greeterBound.contract.greeter.affordances));
    }
    {
      # …and therefore what a seat RUNS. Derived from the affordances by the same function a
      # declarative bind uses, so the two paths cannot come to different answers about what this
      # machine can run — which is what makes a walk-up login and a declared one the same
      # experience. Because `gui` is the one feature conferring no privileged group, a greeter seat
      # runs the graphical mode for everybody: "gui by default", with nothing declared on either
      # side.
      name = "greeter: the modes a seat runs are derived from what it affords (the same derivation a bind uses)";
      ok =
        greeterBound.contract.greeter.runs == runsWith [ "gui" ]
        && lib.elem "gui" greeterBound.contract.greeter.runs;
    }
    {
      # THE BUG THE MACHINE/PERSON SPLIT FIXES, pinned so it cannot come back: a greeter on a
      # machine that declares no display must not claim to run a graphical session. Before
      # `contract.modes` existed there was no way to express this — the run set was a CONSTANT
      # (`runsFor safeSet`), identical on every host — so a headless seat would select a walk-up
      # user's gui home and fail at the `nix build`, at a login prompt, with a raw error.
      name = "greeter: a seat that declares no display runs the floor alone";
      ok = greeterHeadless.contract.greeter.runs == runsWith [ ];
    }
    {
      # The greeter reads a user's `desktop` itself, at login; the build-time derivation knows
      # nothing about users who arrive that way, and must not pretend to.
      name = "greeter: a greeter seat with no build-time binds has no requested desktops on the build-time path";
      ok = greeterBound.contract.display.requestedDesktops == { };
    }
    {
      # SELECTION IS SINGLE-SOURCED. The greeter does not re-spell `selectModeOver` in shell: it
      # ships `contract-select-mode`, which evaluates the contract's own kernel at login. The
      # wiring is what needs asserting here — that the tool is actually on the seat — because a
      # rule with two spellings is a rule with two behaviours, and the one it replaced had already
      # drifted on the two-incomparable-modes case. The kernel's own cases are proven at eval level
      # in ./modes.nix; that the greeter USES it is proven by the bind-loop VM.
      name = "greeter: a seat ships the mode-selection evaluator (selection is not re-spelled in shell)";
      ok = lib.any (
        p: lib.hasInfix "contract-select-mode" "${p}"
      ) greeterBound.environment.systemPackages;
    }
    {
      # The home BUILD is the host's binding, shared with following: null by default, which builds
      # the source's own contractPackage for the selected mode — what a follow builds (ADR-0011).
      name = "greeter: the home builder is the contract's shared binding, null (the default builder) unless bound";
      ok = greeterUnbound.contract.homeBuilder == null;
    }
    {
      # The contract PINS the Tier-1 eval posture. accept-flake-config=false is the
      # un-widenable linchpin (a repo cannot self-certify its eval by
      # declaring its own nixConfig); the rest are restrict-eval, no IFD, and a sandboxed build.
      name = "tier1 eval: the posture forbids the repo widening its own eval (accept-flake-config=false)";
      ok = tier1EvalConfig.accept-flake-config == false;
    }
    {
      name = "tier1 eval: the posture restricts eval, bans IFD, and sandboxes the build";
      ok =
        tier1EvalConfig.restrict-eval == true
        && tier1EvalConfig.allow-import-from-derivation == false
        && tier1EvalConfig.sandbox == true;
    }
    {
      # The renderer the greeter uses produces a valid nix.conf body (newline-separated key = value)
      # carrying the un-widenable linchpin — this is the exact string handed to homeBuilder as NIX_CONFIG.
      name = "tier1 eval: the rendered NIX_CONFIG carries the posture verbatim";
      ok =
        let
          rendered = renderNixConfig tier1EvalConfig;
        in
        lib.hasInfix "accept-flake-config = false" rendered && lib.hasInfix "restrict-eval = true" rendered;
    }
    {
      # The greeter EXPOSES the posture it will apply (read-only introspection, like `grants`) — fixed
      # to the contract's tier1EvalConfig, so an operator can audit the eval floor a login builds under.
      name = "greeter: it exposes the pinned tier1 eval posture, unwidenable (== tier1EvalConfig)";
      ok = greeterBound.contract.greeter.tier1EvalConfig == tier1EvalConfig;
    }
  ];
}
