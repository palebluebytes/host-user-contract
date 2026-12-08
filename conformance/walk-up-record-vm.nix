# Runtime VM: A SEAT REMEMBERS ITS WALK-UPS (ADR-0031). A walk-up's account persists on the seat and
# every login re-provisions it from the tree it fetched, so without memory any tree that verifies
# would do. This boots a seat whose greeter trusts TWO keys for any name and drives the root bind
# helper, end to end, with three signed trees for one walk-up:
#
#   newer  the walk-up's current publish (signed by key A, password `newer-pw`);
#   older  a publish they have since superseded (key A, their OLD password `older-pw`) — a replay;
#   other  a tree for their name by key B, a key the seat also trusts for any name — a takeover.
#
# Both attacks verify; both must be refused on the home-arrival route, before its gate compares the
# password, with the account's password, keys, groups and home untouched. Then the record's
# lifecycle: a walk-up with no record (provisioned before seats kept them) is a first login;
# deleting the account keeps the record, so the name stays pinned — and its own walk-up's next
# login activates a home again; removing the record is what frees it.
#
# The homes are the bind-loop VM's minimal ones, built by the contract's default builder from the
# fixture's own flake (offline, pre-seeded): this VM is about what the seat accepts, not what it builds.
{
  pkgs,
  system,
  contractModule,
  greeterModule,
  # The producer's `contract-sign`, so every tree is PUBLISHED exactly as a users repo publishes.
  mkSourceTools,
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
  inherit (seatVM) mkSeatVM;

  username = "dana";
  # The name's walk-up record is the home-arrival route's state for it: one owner for the serial.
  record = "/var/lib/contract-follow/${username}";

  # Two keys the seat trusts for ANY name (`contract.greeter.trustedSigners`).
  keys = pkgs.runCommand "walk-up-record-keys" { nativeBuildInputs = [ pkgs.openssh ]; } ''
    mkdir -p $out
    ssh-keygen -q -t ed25519 -N "" -C key-a -f $out/a
    ssh-keygen -q -t ed25519 -N "" -C key-b -f $out/b
    ssh-keygen -lf $out/a.pub | cut -d' ' -f2 > $out/a.fp
    ssh-keygen -lf $out/b.pub | cut -d' ' -f2 > $out/b.fp
  '';
  pubOf = k: lib.removeSuffix "\n" (builtins.readFile "${keys}/${k}.pub");
  fpOf = k: lib.removeSuffix "\n" (builtins.readFile "${keys}/${k}.fp");

  fixtureModes = [
    "cli"
    "gui"
  ];
  homeFor =
    mode:
    pkgs.runCommand "walk-up-record-home-${mode}" { } ''
      mkdir $out
      cp ${pkgs.writeScript "walk-up-record-activate-${mode}" ''
        #!${pkgs.runtimeShell}
        echo ${mode} > "$HOME/.walk-up-home"
      ''} $out/activate
      cp ${
        pkgs.writeText "contract-manifest.json" (
          builtins.toJSON {
            version = contractVersion;
            inherit username mode;
            packages = [ ];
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
  publishedIndex = pkgs.writeText "published.json" (
    builtins.toJSON {
      version = contractVersion;
      systems.${system} = {
        modes = fixtureModes;
        homes = fixtureModes;
        excludedModes = [ ];
        modeParams = { };
      };
    }
  );

  # The three trees, signed in order so `older`'s serial is below `newer`'s (contract-sign only ever
  # grows a serial). Each carries its own password and login key, so the account shows which tree it
  # was last provisioned from.
  trees =
    pkgs.runCommand "walk-up-record-trees"
      {
        nativeBuildInputs = [
          pkgs.coreutils
          pkgs.perl
          (mkSourceTools pkgs).sign
        ];
      }
      ''
        tree() { # <dir> <password> <login key comment>
          mkdir -p "$1/users/${username}"
          cp ${fixtureFlake} "$1/flake.nix"
          cp ${fixtureLock} "$1/flake.lock"
          cp ${publishedIndex} "$1/users/${username}/published.json"
          hash=$(perl -e 'print crypt($ARGV[0], $ARGV[1])' "$2" '$6$walkupsalt$')
          printf '{"username":"%s","name":"Dana","email":"dana@example.invalid","hashedPassword":"%s","sshKey":"ssh-ed25519 AAAA%s dana"}\n' \
            '${username}' "$hash" "$3" > "$1/users/${username}/identity.json"
        }
        sign() { # <dir> <key>
          install -m600 ${keys}/$2 "$TMPDIR/key"
          (cd "$1" && contract-sign --unchecked ${username} "$TMPDIR/key")
        }
        mkdir $out
        tree $out/older older-pw older
        sign $out/older a
        tree $out/newer newer-pw newer
        cp $out/older/users/${username}/contract.serial $out/newer/users/${username}/
        sign $out/newer a
        tree $out/other other-pw other
        cp $out/newer/users/${username}/contract.serial $out/other/users/${username}/
        sign $out/other b
      '';
in
mkSeatVM {
  name = "contract-greeter-walk-up-record";

  seat =
    { lib, ... }:
    {
      nix.settings.experimental-features = [
        "nix-command"
        "flakes"
      ];
      nix.settings.substituters = lib.mkForce [ ];
      contract.greeter.tier = "tier1";
      contract.greeter.trustedSigners = [
        (pubOf "a")
        (pubOf "b")
      ];
      virtualisation.additionalPaths = [
        homes.cli
        homes.gui
        trees
      ];
    };

  testScript = ''
    def login(tree, password):
        """One walk-up login through the root bind helper, as the socket hands it over."""
        return machine.execute(
            f"printf 'path:${trees}/{tree}\\n${username}\\n{password}\\n' | contract-greeter-bind 2>&1"
        )

    def serial(tree):
        return int(machine.succeed(f"cat ${trees}/{tree}/users/${username}/contract.serial"))

    def record():
        """The name's walk-up record: the route's own state for it."""
        return {
            "serial": int(machine.succeed("cat ${record}/serial")),
            "key": machine.succeed("cat ${record}/key").strip(),
        }

    def account():
        """Everything a provision writes: password, keys, groups."""
        return machine.succeed(
            "getent shadow ${username} | cut -d: -f2; id -nG ${username}; cat /home/${username}/.ssh/authorized_keys"
        )

    def refused(tree, password, reason):
        before = account()
        machine.succeed("rm -f /home/${username}/.walk-up-home")
        status, out = login(tree, password)
        assert status != 0 and "ok " not in out, out
        assert reason in out, out
        # Refused on the route, before its gate asked for the password at all.
        assert "before admitting them" in out and "authenticated" not in out, out
        assert account() == before, "the account changed"
        machine.fail("test -e /home/${username}/.walk-up-home")

    machine.start()
    machine.wait_for_unit("multi-user.target")
    assert serial("older") < serial("newer"), "fixture: older is not older"

    # A FIRST LOGIN: accepted, and recorded — the serial and the wildcard key that signed it.
    status, out = login("newer", "newer-pw")
    assert status == 0 and "ok " in out, out
    assert record() == {"serial": serial("newer"), "key": "${fpOf "a"}"}, record()
    machine.succeed("stat -c '%U' ${record} | grep -qx root")

    # The same tree again: the home already runs it, and the login still authenticates.
    status, out = login("newer", "wrong-pw")
    assert status != 0 and "password mismatch" in out, out
    status, out = login("newer", "newer-pw")
    assert status == 0 and "ok " in out and "already following" in out, out

    # REPLAY: an older signed tree, with the password it carried, is refused before that password is
    # compared — it would otherwise reset the account to it.
    refused("older", "older-pw", f"is publish {serial('older')}, older than publish {serial('newer')} that ${username} runs")

    # TAKEOVER: a tree for this name by another key the seat trusts for any name.
    refused("other", "other-pw", "signed by a different key than ${username} was first published with")

    # A walk-up provisioned before seats kept records: its next login is a first login.
    machine.succeed("rm -r ${record}")
    status, out = login("newer", "newer-pw")
    assert status == 0 and "ok " in out, out
    assert record()["key"] == "${fpOf "a"}", record()

    # Deleting the account leaves the record: the name stays pinned against a stranger.
    # (An operator deletes the user group too: this seat's userdel leaves it behind.)
    machine.succeed("userdel -r ${username}")
    machine.execute("groupdel ${username}")
    machine.succeed("test -f ${record}/key")
    status, out = login("other", "other-pw")
    assert status != 0 and "signed by a different key" in out, out
    machine.fail("getent passwd ${username}")

    # …while its own walk-up comes back to a home: the account that was deleted ran none, whatever
    # the record says was activated for the name before.
    status, out = login("newer", "newer-pw")
    assert status == 0 and "ok " in out, out
    machine.succeed("grep -qx gui /home/${username}/.walk-up-home")

    # Removing the record is what frees the name: the next login pins afresh.
    machine.succeed("rm -r ${record}")
    status, out = login("other", "other-pw")
    assert status == 0 and "ok " in out, out
    assert record() == {"serial": serial("other"), "key": "${fpOf "b"}"}, record()
  '';
}
