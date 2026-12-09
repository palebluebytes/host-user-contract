# Runtime VM: the FULL real login — the one truly-runtime path every other greeter test stops short
# of. greeter-provision-vm/integration-vm drive `provision`/`session` directly with a pre-built home;
# this boots a seat with greetd running the contract's own login UI on tty1 and TYPES at it, as a
# person would, through both of the UI's paths:
#
#   - a WALK-UP (alice): flake URL + username + password → the unprivileged UI hands them over the
#     bind socket to the root helper → fetch (real fetch of a local flake) → mode selection → the
#     home-arrival route: Tier-1 signature verification → eval-free password auth → the default
#     builder (a REAL runtime `nix build`) → GC root → provision (account realization) → activation
#     → program scope → provenance → greetd opens the session through PAM.
#   - a DECLARED account (carol, in the seat's own config): username + password → greetd's PAM →
#     session. Nothing is fetched or built at the prompt.
#
# Each session is observed as what it must be: a logind session of class `user` on seat0, owned by
# the user, with their user manager running — not a desktop run from inside greetd's own session.
# And the UI holds no power: it runs as `greeter`, and the helper's socket admits nobody else.
#
# One thing it needs that the contract leaves to the host: a desktop binding. The home is built by
# the contract's own default builder, from the fixture source's flake: a MINIMAL home — an
# `$out/activate` and its manifest — with no nixpkgs/home-manager input, so the test isolates the
# bind LOOP and the runtime build is offline. (A real home-manager home is already proven by the
# example user flake's package builds + `greeter-provision`.)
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
  # The live contract version, for the homes' manifests (read through `readManifest`).
  contractVersion,
  # The published index's owner (./published.nix): the fixture's index is rendered through it.
  published,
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

  # THE HOMES, one per published mode: each a store path the source LOCKS as an input and publishes
  # as its contractPackage, built by the contract's DEFAULT builder — a real `nix build` of the
  # source's own flake under the greeter's pinned posture, with only the lock's own scheme allowed.
  # Nothing is left to build (a nested test VM cannot run a fresh sandboxed build), so the homes are
  # pre-seeded below. Each activate writes its own mode into the home, so the test sees WHICH home
  # the greeter built, and each manifest — read through the contract's `readManifest` — is this
  # user's, on this contract's line, frozen to that mode.
  #
  # THE FIXTURE PUBLISHES BOTH MODES, which is what makes this a proof of SELECTION rather than of
  # fallback. A greeter seat affords the safe set, so it runs `{ cli, gui }`; the rich mode must
  # win. A greeter that went back to hardcoding a mode, or lost the index read and fell back to the
  # floor, would build and activate the `cli` home, and the test would read `cli` in it.
  fixtureModes = [
    "cli"
    "gui"
  ];
  selectedMode = "gui";
  homeFor =
    mode:
    pkgs.runCommand "bind-loop-home-${mode}" { } ''
      mkdir $out
      cp ${pkgs.writeScript "bind-loop-activate-${mode}" ''
        #!${pkgs.runtimeShell}
        echo ${mode} > "$HOME/.bind-loop-home"
      ''} $out/activate
      cp ${
        pkgs.writeText "contract-manifest.json" (
          builtins.toJSON {
            version = contractVersion;
            inherit username mode;
            # What program scope intersects with the seat's policy (ADR-0016): one program the
            # seat allows, one it does not.
            packages = [
              "hello"
              "curl"
            ];
          }
        )
      } $out/contract-manifest.json
    '';
  homes = lib.genAttrs fixtureModes homeFor;
  fixtureFlake = pkgs.writeText "flake.nix" ''
    {
      inputs = {
        ${lib.concatMapStrings (m: ''
          home-${m} = {
            url = "path:${homes.${m}}";
            flake = false;
          };
        '') fixtureModes}
      };
      outputs = inputs: {
        contractUsers.${system}.${username}.contractPackages = {
          ${lib.concatMapStrings (m: ''
            ${m} = "''${inputs.home-${m}}";
          '') fixtureModes}
        };
      };
    }
  '';
  fixtureLock = import ./path-lock.nix { inherit pkgs; } (
    lib.mapAttrs' (m: lib.nameValuePair "home-${m}") homes
  );

  # The member's published index: both modes, on this system.
  publishedIndex = builtins.toJSON (
    published.renderPublished {
      ${system} = {
        modes = fixtureModes;
        contractPackages = homes;
      };
    }
  );

  # The fetched "user repo", PUBLISHED (ADR-0011): flake.nix + its lock (so archive does not
  # regenerate one and change the signed tree) + the member's directory — identity.json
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
        cp ${fixtureLock} "$out/flake.lock"

        hash=$(perl -e 'print crypt($ARGV[0], $ARGV[1])' '${password}' '$6$bindloopsalt$')
        printf '{"username":"%s","name":"Bind Loop User","email":"alice@example.invalid","hashedPassword":"%s"}\n' \
          '${username}' "$hash" > "$out/users/${username}/identity.json"
        cp ${pkgs.writeText "published.json" publishedIndex} "$out/users/${username}/published.json"

        install -m600 ${signer}/key "$TMPDIR/key"
        # `--unchecked`: a build sandbox has no store to evaluate the published homes in; the homes
        # are plain store paths, with nothing that could need import-from-derivation.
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

      # BIND the greeter's host binding — a desktop — plus the Tier-1 trust
      # anchor — pinned for THIS principal, the same pin a follow verifies against.
      contract.greeter.tier = "tier1";
      contract.trustedSigners.${username} = [ signerPub ];
      contract.greeter.desktops.marker.command = markerDesktop;
      contract.greeter.defaultDesktop = "marker";
      # Program scope applies to a walk-up as to a follow (ADR-0016): hello and jq are allowed, and
      # the home declares hello and curl, so its profile is hello alone.
      contract.packagePolicy.allowedPrograms = [
        "hello"
        "jq"
      ];

      # An account the seat's own config declares: it logs in with its password alone.
      users.users.${declared} = {
        isNormalUser = true;
        password = declaredPassword;
      };

      # What the runtime build resolves to, so nothing is fetched or built: the homes the source locks
      # (with the shell their activate runs), the fetched repos, and the signer.
      virtualisation.additionalPaths = [
        homes.cli
        homes.gui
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
    # SELECTION, observed: the fixture publishes ${lib.concatStringsSep " and " fixtureModes} and a
    # greeter seat runs both, so the rich mode must win — and its home is the one that was built and
    # activated. The helper SAYS so too, which is what an operator reads in the journal when a login
    # goes wrong.
    machine.succeed("grep -qx ${selectedMode} /home/${username}/.bind-loop-home")
    machine.succeed("journalctl -u 'contract-greeter-bind@*' --no-pager | grep -q \"binding '${username}' in mode '${selectedMode}'\"")

    # The home arrived through the home-arrival route, as a followed home does: rooted against
    # garbage collection, with its provenance recorded in the name's walk-up record…
    state = "/var/lib/contract-greeter/walk-ups/${username}"
    package = machine.succeed(f"sed -n 's/^package=//p' {state}/provenance").strip()
    machine.succeed(f"grep -qx 'mode=${selectedMode}' {state}/provenance")
    assert machine.succeed(f"readlink {state}/home").strip() == package, package
    roots = machine.succeed("nix-store --gc --print-roots")
    assert f'"{state}/home" -> {package}\n' in roots, roots
    # …and under the seat's program scope: the profile is the seat's OWN packages for what the home
    # declares AND the seat allows — hello alone: not curl (declared, not allowed), not jq (allowed,
    # not declared).
    assert machine.succeed("readlink /home/${username}/.nix-profile").strip() == f"{state}/profile"
    assert machine.succeed("ls /home/${username}/.nix-profile/bin").split() == ["hello"]
    hello = machine.succeed("readlink -f /home/${username}/.nix-profile/bin/hello").strip()
    assert hello == "${pkgs.hello}/bin/hello", hello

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
