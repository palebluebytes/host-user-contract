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
  # on; ENABLED it wires greetd to the contract bind command, conferring the (empty) safe set.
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
  # A seat WITH a display, and one without. The pair is the point: what a greeter offers a stranger
  # is now a property of the machine, so these two must differ — and before the machine capability
  # existed they could not.
  greeterBound = seat [ "gui" ];
  greeterHeadless = seat [ ];

  # The auth-flow EXECUTION test (the CANONICAL eval-free auth): pull the
  # actual shipped `contract-greeter-auth` script out of the enabled greeter's systemPackages and
  # run it against the PORTABLE reference user's real identity.json. It must accept the right
  # password and reject a wrong one / a mismatched username — having read only data (`jq` + libc
  # crypt), never the user's Nix. Tier 2 isolates the password check (no signature); the Tier-1
  # block then exercises the signature branch with a real SSH key (good signature accepts,
  # untrusted-key and absent signatures reject).
  authScript =
    lib.findFirst (p: lib.hasInfix "contract-greeter-auth" (p.name or ""))
      (throw "conformance: contract-greeter-auth not found in the greeter's systemPackages")
      greeterBound.environment.systemPackages;
  # The seat's walk-up record keeper (ADR-0031), which the bind runs once a login has provisioned.
  walkUpScript =
    lib.findFirst (p: lib.hasInfix "contract-greeter-walk-up" (p.name or ""))
      (throw "conformance: contract-greeter-walk-up not found in the greeter's systemPackages")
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
          walkUpScript
          pkgs.openssh
          (mkSourceTools pkgs).sign
        ];
      }
      ''
        export HOME=$PWD
        # A SOURCE holds members under `users/<u>/` (ADR-0011): the portable user's real identity,
        # laid out as a users repo lays it out.
        mkdir -p src/users/${portableName}
        cp ${portableSrc}/identity.json src/users/${portableName}/identity.json
        src=$PWD/src
        # The seat's walk-up records (ADR-0031): empty, so every login below is a first login.
        records=$PWD/records
        mkdir records

        echo "# right password ⇒ accepts"
        printf '%s\n' '${referenceSecret}' \
          | contract-greeter-auth "$src" ${portableName} tier2 /dev/null "$records"

        echo "# wrong password ⇒ rejects"
        if printf '%s\n' 'wrong-password' \
          | contract-greeter-auth "$src" ${portableName} tier2 /dev/null "$records" 2>/dev/null; then
          echo "FAIL: a wrong password was accepted" >&2; exit 1
        fi

        echo "# username mismatch ⇒ rejects (no impersonation)"
        if printf '%s\n' '${referenceSecret}' \
          | contract-greeter-auth "$src" someone-else tier2 /dev/null "$records" 2>/dev/null; then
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
        printf '%s\n' 'correct-horse-battery-staple' \
          | contract-greeter-auth sha512-src sixto tier2 /dev/null "$records"

        echo "# sha512crypt: wrong password ⇒ rejects"
        if printf '%s\n' 'wrong-password' \
          | contract-greeter-auth sha512-src sixto tier2 /dev/null "$records" 2>/dev/null; then
          echo "FAIL: a wrong password was accepted against the sha512crypt fixture" >&2; exit 1
        fi

        # --- Tier 1: the member must be PUBLISHED by a host-trusted key ---
        # A published source: the member's directory with its index, the root flake.nix and
        # flake.lock, and the member's signature over that signed set — made by the producer's own
        # `contract-sign`, and checked by the shared `contract-verify` inside the auth script.
        ssh-keygen -q -t ed25519 -N "" -C trusted -f trusted
        ssh-keygen -q -t ed25519 -N "" -C attacker -f attacker
        mkdir -p signed/users/${portableName}
        cp src/users/${portableName}/identity.json signed/users/${portableName}/identity.json
        cp ${emptyIndex} signed/users/${portableName}/published.json
        echo '{ outputs = _: { }; }' > signed/flake.nix
        echo '{}' > signed/flake.lock
        (cd signed && contract-sign ${portableName} ../trusted)
        printf '* %s\n' "$(cat trusted.pub)" > trusted-signers
        printf '* %s\n' "$(cat attacker.pub)" > attacker-signers
        printf '${portableName} %s\n' "$(cat trusted.pub)" > principal-signers
        printf 'somebody-else %s\n' "$(cat trusted.pub)" > other-principal-signers

        echo "# tier1: a host-trusted signature over the member's signed set ⇒ accepts"
        printf '%s\n' '${referenceSecret}' \
          | contract-greeter-auth signed ${portableName} tier1 trusted-signers "$records"

        echo "# tier1: the key pinned for THIS principal ⇒ accepts"
        printf '%s\n' '${referenceSecret}' \
          | contract-greeter-auth signed ${portableName} tier1 principal-signers "$records"

        echo "# tier1: the same key pinned only for ANOTHER principal ⇒ rejects"
        if printf '%s\n' '${referenceSecret}' \
          | contract-greeter-auth signed ${portableName} tier1 other-principal-signers "$records" 2>/dev/null; then
          echo "FAIL: a key pinned for somebody else published this member" >&2; exit 1
        fi

        echo "# tier1: a signature by an UNTRUSTED key ⇒ rejects"
        if printf '%s\n' '${referenceSecret}' \
          | contract-greeter-auth signed ${portableName} tier1 attacker-signers "$records" 2>/dev/null; then
          echo "FAIL: a signature by an untrusted key was accepted" >&2; exit 1
        fi

        echo "# tier1: no signature at all ⇒ rejects"
        if printf '%s\n' '${referenceSecret}' \
          | contract-greeter-auth "$src" ${portableName} tier1 trusted-signers "$records" 2>/dev/null; then
          echo "FAIL: an unsigned repo was accepted at tier1" >&2; exit 1
        fi

        echo "# tier1: a change to the member after signing ⇒ rejects (pushing is not publishing)"
        echo unsigned > signed/users/${portableName}/later
        if printf '%s\n' '${referenceSecret}' \
          | contract-greeter-auth signed ${portableName} tier1 trusted-signers "$records" 2>/dev/null; then
          echo "FAIL: a member changed after signing was accepted at tier1" >&2; exit 1
        fi

        # --- A seat remembers its walk-ups (ADR-0031) ---
        # Two trees for the same member, OLD then NEW: the new one is the same member republished,
        # so its serial is the larger. Both verify: a signature never expires.
        ssh-keygen -q -t ed25519 -N "" -C pinned -f pinned
        rm signed/users/${portableName}/later
        cp -r signed old
        cp -r signed new
        (cd new && echo republished > users/${portableName}/note && contract-sign ${portableName} ../trusted)
        # The same member, signed by ANOTHER wildcard key: a key the seat trusts for any name, but
        # not the one that first published this name here.
        cp -r signed other
        (cd other && contract-sign ${portableName} ../attacker)
        # Old then new by the key the host pins for this name.
        cp -r signed bypin-old
        (cd bypin-old && contract-sign ${portableName} ../pinned)
        cp -r bypin-old bypin
        (cd bypin && echo republished > users/${portableName}/note && contract-sign ${portableName} ../pinned)
        oldSerial=$(cat old/users/${portableName}/contract.serial)
        newSerial=$(cat new/users/${portableName}/contract.serial)
        [ "$newSerial" -gt "$oldSerial" ] || { echo "FAIL: fixture: the new tree is not newer" >&2; exit 1; }
        # Two wildcard keys on one seat; and a seat that ALSO pins this name to its own key.
        { printf '* %s\n' "$(cat trusted.pub)"; printf '* %s\n' "$(cat attacker.pub)"; } > wildcards
        { cat wildcards; printf '${portableName} %s\n' "$(cat pinned.pub)"; } > pinning
        trustedKey=$(ssh-keygen -lf trusted.pub | cut -d' ' -f2)

        # auth answers on stdout with what the seat must remember: the serial and the signing key.
        login() { # <tree> <signers> <records> [password]
          printf '%s\n' "''${4:-${referenceSecret}}" | contract-greeter-auth "$1" ${portableName} tier1 "$2" "$3" 2>err
        }
        refused() { # <reason> <tree> <signers> <records> [password]
          reason=$1; shift
          if login "$@" >/dev/null; then echo "FAIL: accepted, expected a refusal for: $reason" >&2; exit 1; fi
          grep -q "$reason" err || { echo "FAIL: refused, but not for: $reason" >&2; cat err >&2; exit 1; }
          if grep -q 'password mismatch' err; then echo "FAIL: the password was compared" >&2; exit 1; fi
        }

        echo "# walk-up record: a first login is accepted, and says what to record"
        seat=$PWD/seat; mkdir seat
        ans=$(login new wildcards "$seat")
        [ "$ans" = "$newSerial $trustedKey" ] || { echo "FAIL: auth answered '$ans'" >&2; exit 1; }
        # auth itself remembers nothing: a first login that later fails to provision leaves no record.
        [ -z "$(ls -A seat)" ] || { echo "FAIL: auth wrote seat state" >&2; exit 1; }
        contract-greeter-walk-up record "$seat" ${portableName} $ans

        echo "# walk-up record: the same tree again is accepted"
        login new wildcards "$seat" >/dev/null

        echo "# walk-up record: an OLDER signed tree is refused before the password is compared"
        refused "publish $oldSerial is older than publish $newSerial this seat has seen" old wildcards "$seat" wrong-password
        refused "publish $oldSerial is older than publish $newSerial" old wildcards "$seat"

        echo "# walk-up record: another wildcard key signing for this name is refused the same way"
        refused "signed by a different key than this account was first published with" other wildcards "$seat" wrong-password

        echo "# walk-up record: removing the record lets the next login pin afresh"
        rm "$seat/${portableName}"
        ans=$(login other wildcards "$seat")
        contract-greeter-walk-up record "$seat" ${portableName} $ans
        refused "signed by a different key" new wildcards "$seat"

        echo "# a name the host pins: its pin governs, the seat records no key, the serial still holds"
        pinnedSeat=$PWD/pinned-seat; mkdir pinned-seat
        ans=$(login bypin pinning "$pinnedSeat")
        [ "$ans" = "$(cat bypin/users/${portableName}/contract.serial) -" ] || { echo "FAIL: auth answered '$ans'" >&2; exit 1; }
        contract-greeter-walk-up record "$pinnedSeat" ${portableName} $ans
        # A wildcard key cannot publish a pinned name, record or none.
        if login new pinning "$(mktemp -d)" >/dev/null; then
          echo "FAIL: a wildcard key published a name the host pins" >&2; exit 1
        fi
        refused "is older than publish" bypin-old pinning "$pinnedSeat"
        # The pin may move without the seat's operator: a newer tree by a newly pinned key is accepted.
        { cat wildcards; printf '${portableName} %s\n' "$(cat trusted.pub)"; } > repinned
        (cd new && contract-sign ${portableName} ../trusted)
        login new repinned "$pinnedSeat" >/dev/null

        echo "# a record names its walk-up: a name that is not one is refused before any path is built"
        if contract-greeter-walk-up record "$seat" ../escape 1 - 2>/dev/null; then
          echo "FAIL: a record was written for '../escape'" >&2; exit 1
        fi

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
      name = "greeter: enabling it wires greetd to the contract login UI";
      ok =
        greeterBound.services.greetd.enable
        && lib.hasSuffix "/bin/contract-greeter" greeterBound.services.greetd.settings.default_session.command;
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
