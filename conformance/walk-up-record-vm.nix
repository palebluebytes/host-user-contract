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
# password, with the account's password, keys, groups and home untouched. A first login that fails
# once its account is provisioned still leaves the name held to its key (`broken`, whose home does
# not activate). A name the seat's own config declares is no walk-up: refused before the route
# writes any state for it (`declared`). A published revision renamed by hand to one nobody signed is
# refused before a mode is selected off its index (`forged`). Then the record's
# lifecycle: a walk-up with no record (provisioned before seats kept them) is a first login;
# deleting the account keeps the record, so the name stays pinned — and its own walk-up's next
# login activates a home again, even when the broker's connection drops mid-build: the bind runs to
# completion (ADR-0032). Removing the record is what frees the name.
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
  # The published source's owner (./published.nix), for the fixture repositories.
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
  inherit (seatVM) mkSeatVM;

  username = "dana";
  # An account the seat's own config declares, which a walk-up tree may claim the name of.
  declared = "frank";
  # The name's walk-up record: the home-arrival route's state for it on a greeter seat, apart from
  # any follow's (/var/lib/contract-follow).
  records = "/var/lib/contract-greeter/walk-ups";
  record = "${records}/${username}";

  # The bind socket, spoken as the broker speaks it.
  bindClient = lib.getExe (import ./bind-client.nix { inherit pkgs; });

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
    broken: mode:
    pkgs.runCommand "walk-up-record-home-${mode}${lib.optionalString broken "-broken"}" { } ''
      mkdir $out
      cp ${
        pkgs.writeScript "walk-up-record-activate-${mode}" (
          if broken then
            ''
              #!${pkgs.runtimeShell}
              echo "this home does not activate" >&2
              exit 1
            ''
          else
            ''
              #!${pkgs.runtimeShell}
              echo ${mode} > "$HOME/.walk-up-home"
            ''
        )
      } $out/activate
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
  homes = lib.genAttrs fixtureModes (homeFor false);
  # Homes that build but do not activate: a login on them fails after its account is provisioned.
  brokenHomes = lib.genAttrs fixtureModes (homeFor true);
  flakeOf =
    homeSet:
    pkgs.writeText "flake.nix" ''
      {
        inputs = {
          ${lib.concatMapStrings (m: ''
            home-${m} = {
              url = "path:${homeSet.${m}}";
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
  lockOf =
    homeSet:
    import ./path-lock.nix { inherit pkgs; } (lib.mapAttrs' (m: lib.nameValuePair "home-${m}") homeSet);
  # The root of a tree: its flake and lock, over one set of homes.
  rootOf =
    name: homeSet:
    pkgs.runCommand "walk-up-record-root-${name}" { } ''
      mkdir $out
      cp ${flakeOf homeSet} $out/flake.nix
      cp ${lockOf homeSet} $out/flake.lock
    '';
  fixtureRoot = rootOf "fixture" homes;
  brokenRoot = rootOf "broken" brokenHomes;
  indexOn =
    sys:
    pkgs.writeText "published-${sys}.json" (
      builtins.toJSON {
        version = contractVersion;
        systems.${sys} = {
          modes = fixtureModes;
          homes = fixtureModes;
          excludedModes = [ ];
          modeParams = { };
        };
      }
    );
  publishedIndex = indexOn system;
  # An index that says nothing about this seat's system: selecting over it is refused by name.
  elsewhereIndex = indexOn "elsewhere-linux";

  # The trees, each a repository published in order so `older`'s serial is below `newer`'s
  # (contract-sign only ever grows a serial). Each carries its own password and login key, so the
  # account shows which tree it was last provisioned from. Served from the store as bare
  # repositories (`<tree>.git`), with each one's published serial beside it (`<tree>.serial`).
  repo = import ./published-repo.nix { inherit pkgs mkSourceTools published; };
  trees =
    pkgs.runCommand "walk-up-record-trees"
      {
        nativeBuildInputs = repo.nativeBuildInputs ++ [ pkgs.perl ];
      }
      ''
        ${repo.functions}
        tree() { # <dir> <password> <login key comment> [<user>] [<root>]
          u=''${4:-${username}}
          mkdir -p "$1/users/$u"
          cp "''${5:-${fixtureRoot}}/flake.nix" "''${5:-${fixtureRoot}}/flake.lock" "$1/"
          cp ${publishedIndex} "$1/users/$u/published.json"
          hash=$(perl -e 'print crypt($ARGV[0], $ARGV[1])' "$2" '$6$walkupsalt$')
          printf '{"username":"%s","name":"Dana","email":"dana@example.invalid","hashedPassword":"%s","sshKey":"ssh-ed25519 AAAA%s dana"}\n' \
            "$u" "$hash" "$3" > "$1/users/$u/identity.json"
        }
        sign() { # <dir> <key> [<user>]
          install -m600 ${keys}/$2 "$TMPDIR/key"
          repo_publish "$1" "''${3:-${username}}" "$TMPDIR/key"
        }
        w=$TMPDIR/work
        tree $w/older older-pw older
        sign $w/older a
        tree $w/broken broken-pw broken ${username} ${brokenRoot}
        cp $w/older/users/${username}/contract.serial $w/broken/users/${username}/
        sign $w/broken a
        tree $w/newer newer-pw newer
        cp $w/broken/users/${username}/contract.serial $w/newer/users/${username}/
        sign $w/newer a
        # `newer`, with a commit on top that swaps its index for one about another system, and what
        # names its published revision renamed to that commit by hand: nobody signed the revision it
        # now names.
        cp -r $w/newer $w/forged
        install -m644 ${elsewhereIndex} $w/forged/users/${username}/published.json
        repo_commit $w/forged "another index"
        read -r _ content < $w/forged/users/${username}/contract.revision
        echo "$(git -C $w/forged rev-parse HEAD) $content" > $w/forged/users/${username}/contract.revision
        repo_commit $w/forged "rename the published revision"
        tree $w/declared declared-pw declared ${declared}
        sign $w/declared a ${declared}
        tree $w/other other-pw other
        cp $w/newer/users/${username}/contract.serial $w/other/users/${username}/
        sign $w/other b
        mkdir $out
        for t in older broken newer forged declared other; do
          repo_serve $w/$t $out/$t.git
          cp $w/$t/users/${username}/contract.serial $out/$t.serial 2>/dev/null || true
        done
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
      # A name this seat's own config declares: a walk-up tree may claim it, and must get nowhere.
      users.users.${declared} = {
        isNormalUser = true;
        password = "host-pw";
      };
      virtualisation.additionalPaths = [
        homes.cli
        homes.gui
        brokenHomes.cli
        brokenHomes.gui
        trees
      ];
    };

  testScript = ''
    def login(tree, password, user="${username}"):
        """One walk-up login through the root bind helper, as the socket hands it over."""
        return machine.execute(
            f"printf 'git+file://${trees}/{tree}.git\\n{user}\\n{password}\\n' | contract-greeter-bind 2>&1"
        )

    def serial(tree):
        return int(machine.succeed(f"cat ${trees}/{tree}.serial"))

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

    # A name the seat's own config declares is no walk-up, whatever key published a tree for it:
    # refused before its password is compared, and before the route writes any state for the name —
    # no record, no GC root, no provenance, here or in a follow's state.
    status, out = login("declared", "declared-pw", "${declared}")
    assert status != 0 and "ok " not in out, out
    assert "'${declared}' is an account this seat did not provision" in out, out
    assert "authenticated" not in out, out
    machine.fail("test -e ${records}/${declared}")
    machine.fail("test -e /var/lib/contract-follow/${declared}")

    # A published revision renamed by hand to one nobody signed — one carrying another index — is
    # refused as unsigned: no mode is selected off an index nobody published.
    status, out = login("forged", "newer-pw")
    assert status != 0 and "ok " not in out, out
    assert "carries no signature" in out and "says nothing about" not in out, out
    machine.fail("getent passwd ${username}")

    # A FIRST LOGIN THAT FAILS once its account is provisioned: its home does not activate. The
    # account changed, so the name is held already, to the serial and the wildcard key that signed it.
    status, out = login("broken", "broken-pw")
    assert status != 0 and "ok " not in out and "activation" in out, out
    machine.succeed("getent passwd ${username}")
    assert record() == {"serial": serial("broken"), "key": "${fpOf "a"}"}, record()
    machine.succeed("stat -c '%U' ${record} | grep -qx root")
    # …so another wildcard key cannot take the name it left behind.
    refused("other", "other-pw", "signed by a different key than ${username} was first published with")

    # The walk-up's next login: accepted, and recorded.
    status, out = login("newer", "newer-pw")
    assert status == 0 and "ok " in out, out
    assert record() == {"serial": serial("newer"), "key": "${fpOf "a"}"}, record()
    # The record is the seat's, apart from any follow's state.
    machine.fail("test -e /var/lib/contract-follow/${username}")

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
    # the record says was activated for the name before. And it comes back even though the broker
    # hangs up mid-build — the front end crashed, say: the bind runs to completion, its account
    # provisioned and its home activated, and no session starts.
    since = machine.succeed("date +%s").strip()
    status, out = machine.execute(
        "runuser -u greeter -- ${bindClient} --drop-after building "
        + "'git+file://${trees}/newer.git' ${username} newer-pw"
    )
    assert status == 3 and out.endswith("progress building\n"), (status, out)
    machine.wait_until_succeeds(
        f"journalctl -u 'contract-greeter-bind@*' --since @{since} --no-pager | grep -q 'activated '",
        timeout=300,
    )
    machine.succeed(f"journalctl -u 'contract-greeter-bind@*' --since @{since} --no-pager | grep -q 'connection dropped'")
    machine.succeed("getent passwd ${username}")
    machine.succeed("grep -qx gui /home/${username}/.walk-up-home")
    machine.fail("loginctl list-sessions --no-legend | grep -qw ${username}")

    # Removing the record is what frees the name: the next login pins afresh.
    machine.succeed("rm -r ${record}")
    status, out = login("other", "other-pw")
    assert status == 0 and "ok " in out, out
    assert record() == {"serial": serial("other"), "key": "${fpOf "b"}"}, record()
  '';
}
