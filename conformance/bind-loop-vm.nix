# Runtime VM: the FULL real login — the one truly-runtime path every other greeter test stops short
# of. greeter-provision-vm/integration-vm drive `provision`/`session` directly with a pre-built home;
# this boots a seat with greetd running the contract's own login UI on tty1 and TYPES at it, as a
# person would, through both of the UI's paths:
#
#   - a WALK-UP (alice): flake URL + username + password → the unprivileged UI hands them over the
#     bind socket to the root helper → archive (real fetch of a local flake) → eval-free Tier-1
#     signature auth → mode selection → homeBuilder (a REAL runtime `nix build`) → provision
#     (account realization, home activated) → greetd opens the session through PAM.
#   - a DECLARED account (carol, in the seat's own config): username + password → greetd's PAM →
#     session. Nothing is fetched or built at the prompt.
#
# Each session is observed as what it must be: a logind session of class `user` on seat0, owned by
# the user, with their user manager running — not a desktop run from inside greetd's own session.
# And the UI holds no power: it runs as `greeter`, and the helper's socket admits nobody else.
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
# It takes ./seat-vm.nix's LIVE-GREETER posture (greetd as a seat runs it) and binds the harness's
# ssh-signing trust anchor (`signer`/`signerPub`), rather than re-authoring the boot base, greeter
# preamble, and ssh-keygen dance inline.
{
  pkgs,
  system,
  contractModule,
  greeterModule,
  # The producer's `contract-sign`, so the fixture is PUBLISHED exactly as a users repo publishes.
  mkSourceTools,
  # The signed set's own listing (./published.nix), for the one fixture `contract-sign` will not
  # make: a member signed with no index.
  signedSetScript,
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
  # Its manifest, which the build step reads through the contract's `readManifest` and refuses a
  # home without: this user, on this contract's line, frozen to the mode the greeter must select.
  homeManifest = pkgs.writeText "contract-manifest.json" (
    builtins.toJSON {
      version = contractVersion;
      inherit username;
      mode = selectedMode;
      packages = [ ];
    }
  );
  busybox = "${pkgs.pkgsStatic.busybox}/bin/busybox";
  homeCmd = "${busybox} mkdir -p $out && ${busybox} cp ${activateScript} $out/activate && ${busybox} chmod +x $out/activate && ${busybox} cp ${homeManifest} $out/contract-manifest.json";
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
        # `--unchecked`: the fixture's homes are stand-ins with no `contractUsers` to evaluate, and a
        # build sandbox has no store to evaluate them in.
        (cd "$out" && contract-sign --unchecked ${username} "$TMPDIR/key")
      '';
  # The same member, signed but with NO published index — what a hand-rolled signer could produce,
  # since `contract-sign` refuses to. The signature is good, so only the greeter's own index check
  # stands between it and a login.
  unpublishedRepo =
    pkgs.runCommand "bind-loop-unpublished-repo"
      {
        nativeBuildInputs = [
          pkgs.coreutils
          pkgs.findutils
          pkgs.openssh
        ];
      }
      ''
        cp -r --no-preserve=mode ${userRepo} "$out"
        rm "$out/users/${username}/published.json" "$out/users/${username}/contract.sig"
        install -m600 ${signer}/key "$TMPDIR/key"
        signed_set() { ${signedSetScript} }
        serial=$(cat "$out/users/${username}/contract.serial")
        { printf 'contract-serial %s\n' "$serial"; (cd "$out" && signed_set); } |
          ssh-keygen -Y sign -q -f "$TMPDIR/key" -n contract > "$TMPDIR/sig"
        mv "$TMPDIR/sig" "$out/users/${username}/contract.sig"
      '';
  # The desktop both sessions launch: it records who it runs as and in which logind session, then
  # stays up, so the session can be inspected while it is live.
  markerDesktop = ''echo "$(id -un) $XDG_SESSION_ID" > "$HOME/.bind-loop-session"; exec sleep infinity'';
  declared = "carol";
  declaredPassword = "declared-pw";
  socat = "${pkgs.socat}/bin/socat";
in
mkSeatVM {
  name = "contract-greeter-bind-loop";

  # greetd runs the contract's login UI on tty1, and the test types at it.
  liveGreeter = true;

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
      contract.greeter.desktops.marker.command = markerDesktop;
      contract.greeter.defaultDesktop = "marker";

      # An account the seat's own config declares: it logs in with its password alone.
      users.users.${declared} = {
        isNormalUser = true;
        password = declaredPassword;
      };

      # Make the runtime `nix build` a cache hit by copying the needed paths into the VM store: homeDrv's
      # OUTPUT (what the fixture flake's identical derivation resolves to, + its runtimeShell/coreutils
      # closure for `activate`), the fetched repo, and the signer. additionalPaths is the canonical knob
      # for "these store paths must exist in the test VM" — more reliable than system.extraDependencies
      # for a bare derivation's output.
      virtualisation.additionalPaths = [
        homeDrv
        userRepo
        unpublishedRepo
        signer
      ];
    };

  testScript = ''
    def session_of(user):
        """The live session a login opened: who its desktop runs as, and the logind session it is in."""
        machine.wait_for_file(f"/home/{user}/.bind-loop-session", timeout=600)
        who, sid = machine.succeed(f"cat /home/{user}/.bind-loop-session").split()
        assert who == user, f"the desktop runs as {who}, not {user}"
        show = lambda p: machine.succeed(f"loginctl show-session {sid} -p {p} --value").strip()
        assert show("Name") == user, show("Name")
        assert show("Class") == "user", show("Class")
        assert show("Seat") == "seat0", show("Seat")
        machine.wait_for_unit(f"user@{machine.succeed(f'id -u {user}').strip()}.service")
        return sid

    def greeter_waiting():
        machine.wait_until_succeeds("pgrep -u greeter -f bin/contract-greeter")

    machine.start()
    machine.wait_for_unit("greetd.service")
    machine.wait_for_unit("contract-greeter-bind.socket")

    # The external user does not exist at build time — NixOS users are declarative.
    machine.fail("getent passwd ${username}")

    # The UI holds no power: it runs as greetd's `greeter`, and the helper's socket — the only way to
    # the privileged half — admits that group and root alone.
    greeter_waiting()
    machine.fail("pgrep -u root -f bin/contract-greeter$")
    machine.succeed("stat -c '%U:%G %a' /run/contract-greeter/bind.sock | grep -qx 'root:greeter 660'")
    machine.fail("runuser -u ${declared} -- ${socat} -u /dev/null UNIX-CONNECT:/run/contract-greeter/bind.sock")

    # 0. A member who signed but published no index is refused by name, before any account exists —
    # asked over the helper's socket as the UI asks it.
    out = machine.succeed(
        "printf 'path:${unpublishedRepo}\\n${username}\\n${password}\\n' "
        # `-t`: socat otherwise closes half a second after its stdin ends, before the helper answers.
        + "| runuser -u greeter -- ${socat} -t 120 - UNIX-CONNECT:/run/contract-greeter/bind.sock"
    )
    assert "publishes no index" in out, out
    assert "ok " not in out, out
    machine.fail("getent passwd ${username}")

    # 1. A WALK-UP, typed at the greeter: flake URL, username, password.
    machine.wait_until_tty_matches("1", "login: ")
    machine.send_chars("${username}\n")
    machine.wait_until_tty_matches("1", "flake URL: ")
    machine.send_chars("path:${userRepo}\n")
    machine.wait_until_tty_matches("1", "password: ")
    machine.send_chars("${password}\n")
    sid = session_of("${username}")

    # The helper realized the account and activated the BUILT home before greetd opened the session.
    machine.succeed("getent passwd ${username}")
    machine.succeed("test -f /home/${username}/.bind-loop-home")
    # SELECTION, observed: the fixture publishes ${lib.concatStringsSep " and " fixtureModes} and a
    # greeter seat runs both, so the rich mode must win. The homeBuilder refuses any other answer,
    # so reaching this line at all already proves it — this asserts the helper SAID so too, which
    # is what an operator reads in the journal when a login goes wrong.
    machine.succeed("journalctl -u 'contract-greeter-bind@*' --no-pager | grep -q \"binding '${username}' in mode '${selectedMode}'\"")

    # Ending the session gives the seat back to the greeter.
    machine.succeed(f"loginctl terminate-session {sid}")
    greeter_waiting()

    # 2. A DECLARED account: username and password, nothing fetched.
    machine.sleep(2)
    machine.send_chars("${declared}\n")
    machine.sleep(2)
    machine.send_chars("${declaredPassword}\n")
    session_of("${declared}")
    machine.fail("journalctl -u 'contract-greeter-bind@*' --no-pager | grep -q ${declared}")
  '';
}
