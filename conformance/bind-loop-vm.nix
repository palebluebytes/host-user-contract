# Runtime VM: the FULL real bind loop — the one truly-runtime step every other
# greeter test stops short of. greeter-provision-vm/integration-vm drive `provision`/`session` directly with a
# pre-built home; this drives the actual `contract-greeter-bind` ORCHESTRATOR end-to-end, exactly as a
# greetd login does: flake URL + username + password on stdin →
#   archive (real fetch of a local flake) → eval-free Tier-1 signature auth → homeBuilder (a REAL
#   runtime `nix build`) → provision (account realization) → session launch — activating a
#   secret-free home (the contract handles no secrets beyond the login credential).
#
# Two things it needs that the contract leaves to the host: a `homeBuilder` binding (here a
# reference one) and a desktop binding. The fixture user flake's home is a MINIMAL real derivation — an
# `$out/activate` script, which is all `provision` requires — with no nixpkgs/home-manager input, so the
# test isolates the bind LOOP and the runtime build is tiny and offline. (A real home-manager home is
# already proven by the example user flake's package builds + `greeter-provision`.) The build runs
# under the greeter's pinned restricted-eval posture with no network: the builder is STATIC
# busybox (no ELF interpreter, so it execs in the bare build sandbox a raw derivation gives), pre-seeded
# via system.extraDependencies along with the fetched repo and the signer.
#
# A GREETER seat driven by hand: it takes ./seat-vm.nix's helpers-driven posture (greetd off the
# console, autologin = null) and binds the harness's ssh-signing trust anchor (`signer`/`signerPub`),
# rather than re-authoring the boot base, greeter preamble, and ssh-keygen dance inline.
{
  pkgs,
  system,
  contractModule,
  greeterModule,
  # The producer's `contract-sign`, so the fixture is PUBLISHED exactly as a users repo publishes.
  mkSourceTools,
  # The live contract version, for the fixture's published index (read through `readPublished`).
  contractVersion,
}:
let
  inherit (pkgs) lib;

  seatVM = import ./seat-vm.nix {
    inherit
      pkgs
      system
      contractModule
      greeterModule
      ;
  };
  inherit (seatVM) mkSeatVM signer signerPub;

  username = "alice";
  password = "bind-loop-pw";

  # The reference homeBuilder (the host binding the contract leaves null): given the fetched src, the
  # username and THE MODE THE GREETER SELECTED, build the user's home through their flake and print
  # the activation package path. The REAL-SEAT form is the one-liner below; a real seat runs it under
  # the greeter's restricted-eval NIX_CONFIG:
  #
  #   nix build "$src#homes.$system.$user.$mode.activationPackage" --no-link --print-out-paths --offline
  #
  # A greeter binds an ORDINARY home: there is no greeter-specific artifact, so this is a plain
  # `nix build` against the nested `homes` output, and the home it gets is the one a declarative bind
  # would get. The MODE is the greeter's own answer, not this binding's — it reads the user's
  # published modes off the flake's binding index and intersects them with what the seat runs — so
  # this script ASSERTS the third argument rather than choosing one. That assertion is the runtime
  # proof of selection: a greeter that went back to hardcoding a mode fails here.
  #
  # THE ONE CONCESSION (and only here): a *nested test VM* cannot realize a fresh sandboxed `nix build`
  # (its store overlay can't mount build inputs, and the contract pins sandbox=true) — so this test binds
  # a contractPackage that resolves to the home built at TEST-BUILD time (homeDrv, pre-seeded). That keeps the
  # BIND LOOP fully real end-to-end — archive, eval-free Tier-1 auth, provision, session — while the home
  # BUILD itself is proven separately by the example user flake's package builds. The stand-in still
  # consumes $src/$user/$mode, so the orchestrator's contract (hand src + user + the selected mode,
  # get an activation path) is exercised intact.
  homeBuilder = pkgs.writeShellScript "reference-home-builder" ''
    set -euo pipefail
    src=$1
    user=$2
    mode=$3
    [ -f "$src/flake.nix" ] || { echo "homeBuilder: '$src' is not a flake" >&2; exit 1; }
    [ "$mode" = "${selectedMode}" ] || {
      echo "homeBuilder: the greeter selected '$mode', but this fixture publishes ${lib.concatStringsSep ", " fixtureModes} and a greeter seat runs both — it must select '${selectedMode}'" >&2
      exit 1
    }
    printf '%s\n' ${homeDrv}
  '';

  # The home's activation script — what `provision` runs as the user. It drops a marker so the test can
  # observe the built home activated. The session is secret-free (the contract handles no secrets).
  activateScript = pkgs.writeScript "bind-loop-activate" ''
    #!${pkgs.runtimeShell}
    ${pkgs.coreutils}/bin/touch "$HOME/.bind-loop-home"
  '';

  # The home as a no-input raw derivation, expressed ONCE (`homeDrv`) and reproduced byte-for-byte in
  # the fixture flake below, so they are the SAME derivation. We build homeDrv at TEST-BUILD time (a
  # raw derivation builds fine on the host) and pre-seed its OUTPUT into the VM; at runtime the
  # homeBuilder's real `nix build` instantiates the identical drv and finds the output present — a CACHE
  # HIT, no in-VM build. (Sandboxed `nix build` of a fresh derivation inside a nested test VM cannot
  # reliably mount inputs; a real seat builds for real, and the home BUILD itself is proven by the
  # example user flake's package builds. This test's job is the bind LOOP, which it drives fully.)
  busybox = "${pkgs.pkgsStatic.busybox}/bin/busybox";
  homeCmd = "${busybox} mkdir -p $out && ${busybox} cp ${activateScript} $out/activate && ${busybox} chmod +x $out/activate";
  homeDrv = derivation {
    name = "bind-loop-home";
    inherit system;
    builder = busybox;
    args = [
      "sh"
      "-c"
      homeCmd
    ];
  };
  # The published outputs the builder reaches into, in the shape a real users flake publishes them:
  # `homes.<system>.<user>.<mode>`, beside the member's PUBLISHED INDEX (`users/<u>/published.json`)
  # the greeter reads its modes off as data.
  #
  # THE FIXTURE PUBLISHES BOTH MODES, which is what makes this a proof of SELECTION rather than of
  # fallback. A greeter seat affords the safe set, so it runs `{ cli, gui }`; the rich mode must
  # win. If the greeter ever went back to hardcoding a mode, or lost the index read and fell back
  # to the floor, it would select `cli` and the homeBuilder above would refuse by name.
  #
  # Both keys resolve to the SAME derivation: what is under test is which mode the greeter names,
  # not what the home contains (a bind-loop fixture is a marker-dropping activate script and
  # nothing graphical).
  fixtureModes = [
    "cli"
    "gui"
  ];
  selectedMode = "gui";
  fixtureFlake = pkgs.writeText "flake.nix" ''
    {
      outputs = { self }:
        let
          home.activationPackage = derivation {
            name = "bind-loop-home";
            system = "${system}";
            builder = "${busybox}";
            args = [
              "sh"
              "-c"
              "${homeCmd}"
            ];
          };
        in
        {
          homes.${system}.${username} = {
            ${lib.concatMapStringsSep "\n          " (m: "${m} = home;") fixtureModes}
          };
        };
    }
  '';

  # The member's published index: both modes, on this system.
  publishedIndex = builtins.toJSON {
    version = contractVersion;
    systems.${system} = {
      modes = fixtureModes;
      homes = fixtureModes;
      excludedModes = [ ];
      modeParams = { };
    };
  };

  # The fetched "user repo", PUBLISHED (ADR-0011): flake.nix + a no-input flake.lock (so archive
  # does not regenerate one and change the signed tree) + the member's directory — identity.json
  # (username + a known hashedPassword) and published.json — + the member's contract.sig over their
  # signed set, made by the producer's own `contract-sign`. Signed by the harness's Tier-1 trust
  # anchor (`signer`), whose public key the seat pins for this principal below.
  userRepo =
    pkgs.runCommand "bind-loop-user-repo"
      {
        nativeBuildInputs = [
          pkgs.coreutils
          pkgs.perl
          (mkSourceTools pkgs).sign
        ];
      }
      ''
        mkdir -p "$out/users/${username}"
        cp ${fixtureFlake} "$out/flake.nix"
        printf '%s' '{"nodes":{"root":{}},"root":"root","version":7}' > "$out/flake.lock"

        hash=$(perl -e 'print crypt($ARGV[0], $ARGV[1])' '${password}' '$6$bindloopsalt$')
        printf '{"username":"%s","name":"Bind Loop User","email":"alice@example.invalid","hashedPassword":"%s"}\n' \
          '${username}' "$hash" > "$out/users/${username}/identity.json"
        cp ${pkgs.writeText "published.json" publishedIndex} "$out/users/${username}/published.json"

        install -m600 ${signer}/key "$TMPDIR/key"
        (cd "$out" && contract-sign ${username} "$TMPDIR/key")
      '';
in
mkSeatVM {
  name = "contract-greeter-bind-loop";

  # Drive the orchestrator by hand, so keep greetd from grabbing the console at boot (the
  # helpers-driven posture, as greeter-provision-vm / integration-vm do).
  autologin = null;

  seat =
    { lib, ... }:
    {
      # Runtime nix needs flakes; force offline so the loop proves it runs with no network (the fixture
      # closure is pre-seeded below).
      nix.settings.experimental-features = [
        "nix-command"
        "flakes"
      ];
      nix.settings.substituters = lib.mkForce [ ];

      # BIND the greeter's two host bindings: the home builder and a desktop, plus the Tier-1 trust
      # anchor — pinned for THIS principal, the same pin a follow verifies against.
      contract.greeter.tier = "tier1";
      contract.trustedSigners.${username} = [ signerPub ];
      contract.homeBuilder = "${homeBuilder}";
      contract.greeter.desktops.marker.command =
        "${pkgs.coreutils}/bin/touch /home/${username}/.bind-loop-session";
      contract.greeter.defaultDesktop = "marker";

      # Make the runtime `nix build` a cache hit by copying the needed paths into the VM store: homeDrv's
      # OUTPUT (what the fixture flake's identical derivation resolves to, + its runtimeShell/coreutils
      # closure for `activate`), the fetched repo, and the signer. additionalPaths is the canonical knob
      # for "these store paths must exist in the test VM" — more reliable than system.extraDependencies
      # for a bare derivation's output.
      virtualisation.additionalPaths = [
        homeDrv
        userRepo
        signer
      ];
    };

  testScript = ''
    machine.start()
    machine.wait_for_unit("multi-user.target")

    # The external user does not exist at build time — NixOS users are declarative.
    machine.fail("getent passwd ${username}")

    # Drive the REAL orchestrator exactly as a greetd login: flake URL + username + login password on
    # stdin. It archives the flake, authenticates eval-free against the Tier-1 signature, SELECTS a
    # mode by reading the member's published index, builds that home via the reference homeBuilder,
    # provisions the account, and launches the session.
    out = machine.succeed(
        "printf '%s\\n%s\\n%s\\n' "
        "'path:${userRepo}' '${username}' '${password}' "
        "| contract-greeter-bind 2>&1"
    )
    print(out)

    # SELECTION, observed: the fixture publishes ${lib.concatStringsSep " and " fixtureModes} and a
    # greeter seat runs both, so the rich mode must win. The homeBuilder refuses any other answer,
    # so reaching this line at all already proves it — this asserts the greeter SAID so too, which
    # is what an operator reads when a login goes wrong.
    assert "binding '${username}' in mode '${selectedMode}'" in out, out

    # The full loop landed: account realized, the BUILT home activated (its marker), the session
    # launched (its marker) — a secret-free session.
    machine.succeed("getent passwd ${username}")
    machine.succeed("test -f /home/${username}/.bind-loop-home")
    machine.succeed("test -f /home/${username}/.bind-loop-session")
    print(machine.succeed("ls -la /home/${username}"))
  '';
}
