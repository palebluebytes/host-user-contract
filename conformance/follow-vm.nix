# Runtime VM for FOLLOWING (ADR-0011): a bind binds the account from the pin, and the home arrives
# as the source's newest signed tree. Proves, on a booted seat:
#
#   - the account materializes from the pinned identity, before any home exists;
#   - a source that is not there yet keeps the (empty) home, and the boot-time follow FAILS, saying so;
#   - a fetch consults no registry: a name the system registry maps to the source is not followed;
#   - a publish evaluates every published home with IFD off first, and refuses one that needs IFD;
#   - a published (signed) tree is fetched, verified, built by the contract's DEFAULT builder under
#     the pinned posture — a locked input readable only because the lock's scheme is allowed — and
#     activated as the user with a backup extension, with provenance;
#   - following again with nothing new signed activates nothing (edge-triggered on what was signed);
#   - a change pushed without signing is never built — outside the member's directory as well as
#     inside it, since the whole tree is signed: the follow FAILS, and the last home stands;
#   - signing that change publishes it, and the user may follow on demand, unprivileged;
#   - the user's own manager asks for a follow at login;
#   - an OLDER signed tree put back at the source is refused by its serial, and the home stands;
#   - a signed tree that stops publishing the bound mode is a failed follow, and the home stands;
#   - a signed tree whose index is on another compatibility line is a failed follow naming both
#     versions, and the home stands;
#   - a source that has vanished since is a failed follow, never "already following" off the cached
#     clone Nix keeps of a git remote — and the home stands.
#
# A build-time-binding seat (greeter off, CONTEXT.md), so ./seat-vm.nix's `greeter = false` boot base
# and its signer are all it needs; ./follow-seat.nix supplies the pin, the publish and the push.
{
  pkgs,
  contractModule,
  system,
  bindContractUser,
  mkSourceTools,
  mkHomeTools,
  # The live contract version, for the home's manifest (read through `readManifest`).
  contractVersion,
  # The published index's owner (./published.nix): a republished index is rendered through it.
  published,
}:
let
  inherit
    (import ./seat-vm.nix {
      inherit pkgs system contractModule;
    })
    mkSeatVM
    signer
    signerPub
    ;

  # THE HOME, as the source publishes it: a store path the source LOCKS as an input and publishes
  # as its contractPackage, so the default builder's real `nix build` has nothing to build — a
  # nested test VM cannot run a fresh sandboxed build — yet evaluates the source's own flake under
  # the pinned posture to find it. Pre-seeded into the VM. Its activate records the backup extension
  # it was run with; its manifest, read through the contract's `readManifest`, is this user's on
  # this contract's line, frozen to the cli mode.
  home = pkgs.runCommand "follow-vm-home" { } ''
    mkdir $out
    cp ${./fixtures/follow-home/activate} $out/activate
    cp ${
      pkgs.writeText "contract-manifest.json" (
        builtins.toJSON {
          version = contractVersion;
          username = "testuser";
          mode = "cli";
          packages = [ ];
        }
      )
    } $out/contract-manifest.json
  '';

  # A LOCKED INPUT the home's evaluation reads. Restricted evaluation refuses it unless the lock's
  # own scheme (`path:`) is in `allowed-uris`, which is what the follow derives from the lock — so a
  # home that builds at all proves that derivation, and the posture, ran.
  input = "${./fixtures/follow-input}";

  publishedSystems = [
    "x86_64-linux"
    "aarch64-linux"
  ];
  # The member's index as the producer would render it, with this system publishing `here` — so a
  # republish changes what is published without spelling a field of the index.
  indexPublishing =
    here:
    builtins.toJSON (
      published.renderPublished (
        lib.genAttrs publishedSystems (s: {
          modes = [ "cli" ];
          contractPackages = lib.genAttrs (if s == system then here else [ "cli" ]) (_: null);
        })
      )
    );
  noHomeHere = pkgs.writeText "published-no-home.json" (indexPublishing [ ]);
  # A DELIBERATELY foreign index: the rendered one, stamped with a version off every line.
  foreignIndex = pkgs.writeText "published-foreign.json" (
    builtins.toJSON (builtins.fromJSON (indexPublishing [ "cli" ]) // { version = "999.0.0"; })
  );
  # `ifd`: the same source, but the home needs import-from-derivation — what a publish must refuse.
  flakeWith =
    {
      ifd ? false,
    }:
    pkgs.writeText "flake.nix" ''
      {
        inputs.dep = {
          url = "path:${input}";
          flake = false;
        };
        inputs.home = {
          url = "path:${home}";
          flake = false;
        };
        outputs = { self, dep, home }:
          let
            homeOf = system:
              assert builtins.readFile "''${dep}/marker" == "follow-vm locked input\n";
              ${
                if ifd then
                  ''
                    import (derivation {
                      name = "follow-vm-ifd";
                      inherit system;
                      builder = "/bin/false";
                      outputHashMode = "flat";
                      outputHash = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
                    })''
                else
                  ''"''${home}"''
              };
          in
          {
            contractUsers = builtins.listToAttrs (map (system: {
              name = system;
              value.testuser.contractPackages.cli = homeOf system;
            }) [ ${lib.concatMapStringsSep " " (s: ''"${s}"'') publishedSystems} ]);
          };
      }
    '';
  inherit (pkgs) lib;
  lock = import ./path-lock.nix { inherit pkgs; } {
    dep = input;
    inherit home;
  };

  followSeat = import ./follow-seat.nix {
    inherit
      pkgs
      bindContractUser
      mkSourceTools
      signer
      signerPub
      ;
    source = {
      flake = flakeWith { };
      inherit lock;
      seed = [
        home
        input
      ];
    };
  };
  inherit (followSeat) served git push;
  fetch = "${(mkHomeTools pkgs { homeBuilder = null; }).fetch}/bin/contract-fetch-source";
  sign = "${(mkSourceTools pkgs).sign}/bin/contract-sign";
  remote = "/srv/users.git";
in
mkSeatVM {
  name = "contract-follow";
  greeter = false;
  seat = {
    imports = [ followSeat.seat ];
    # A name the SYSTEM registry maps to the source. A follow consults no registry, this one
    # included, so fetching the name must fail while fetching the URL succeeds.
    nix.registry.followalias.to = {
      type = "git";
      url = "file://${remote}";
    };
  };

  testScript = ''
    activations = "wc -l < /home/testuser/.contract-activated"
    unit = "contract-follow-testuser.service"

    def follow_fails(why):
        machine.fail(f"systemctl start {unit}")
        machine.succeed(f"systemctl show -p Result --value {unit} | grep -qx exit-code")
        machine.succeed(f"journalctl -u {unit} -b --no-pager | tail -n 20 | grep -q '{why}'")

    machine.start()
    machine.wait_for_unit("multi-user.target")

    # The account is the pin's, and exists before any home does.
    machine.succeed("getent passwd testuser")
    machine.succeed("getent passwd testuser | cut -d: -f5 | grep -qx 'Test User'")

    # The boot-time follow found no source: it kept the home it had (none) and failed, saying so,
    # after its retries.
    machine.wait_until_succeeds(f"systemctl show -p ActiveState --value {unit} | grep -qx failed")
    machine.succeed(f"journalctl -u {unit} -b --no-pager | grep -q 'cannot reach .* after 6 attempts'")
    machine.fail("test -e /home/testuser/.contract-activated")

    # A publish whose home needs IFD is refused before anything is signed.
    machine.succeed(
        "mkdir -p /tmp/ifd/users && cp -r --no-preserve=mode ${./fixtures/sources/follow-seat}/users/. /tmp/ifd/users/",
        "cp ${flakeWith { ifd = true; }} /tmp/ifd/flake.nix && cp ${lock} /tmp/ifd/flake.lock",
        "install -m600 ${signer}/key /root/ifd-key",
    )
    out = machine.fail("cd /tmp/ifd && ${sign} testuser /root/ifd-key 2>&1")
    # Nix's own refusal, not merely contract-sign's: the home failed for needing IFD and nothing else.
    assert "'allow-import-from-derivation' is disabled" in out, out
    machine.fail("test -e /tmp/ifd/users/testuser/contract.sig")

    # PUBLISH (checked), then follow: fetched, verified, built by the default builder, activated as
    # the user with the backup extension, provenance recorded.
    ${followSeat.publish}
    machine.succeed(f"systemctl start {unit}")
    assert machine.succeed(activations).strip() == "1"
    machine.succeed("stat -c %U /home/testuser/.contract-activated | grep -qx testuser")
    machine.succeed("grep -q 'backup=contract-backup' /home/testuser/.contract-activated")
    machine.succeed("grep -qx 'mode=cli' /var/lib/contract-follow/testuser/provenance")
    # The package is the home the source locked, as its own copy in the store.
    machine.succeed(
        "cmp ${home}/contract-manifest.json "
        + "$(sed -n 's/^package=//p' /var/lib/contract-follow/testuser/provenance)/contract-manifest.json"
    )

    # No registry: the URL is fetched, the name the system registry maps to it is not.
    machine.succeed("${fetch} git+file://${remote} 1")
    machine.fail("${fetch} flake:followalias 1")
    machine.fail("${fetch} followalias 1")

    # Nothing new signed: following again activates nothing.
    machine.succeed(f"systemctl start {unit}")
    assert machine.succeed(activations).strip() == "1"

    # The WHOLE TREE is signed: a change outside the member's directory — a shared module any home
    # might import — pushed unsigned is never built, exactly like one inside it.
    machine.succeed("mkdir -p ${served}/shared && echo '{ }' > ${served}/shared/module.nix && ${push}")
    follow_fails("carries no signature")
    assert machine.succeed(activations).strip() == "1"

    # A change pushed without signing is not a publish: never built, a FAILED follow, the last home
    # stands.
    machine.succeed("echo unsigned > ${served}/users/testuser/unsigned-change && ${push}")
    follow_fails("carries no signature")
    assert machine.succeed(activations).strip() == "1"

    # Signing it is: the USER follows on demand, unprivileged, and the new tree activates.
    ${followSeat.signServed}
    machine.succeed("runuser -u testuser -- contract-follow")
    assert machine.succeed(activations).strip() == "2"

    # LOGIN: the user's own manager asks for a follow when it starts, and does not wait for it.
    older = machine.succeed("${git} rev-parse HEAD").strip()
    machine.succeed("echo again > ${served}/users/testuser/unsigned-change")
    ${followSeat.signServed}
    uid = machine.succeed("id -u testuser").strip()
    machine.succeed(f"systemctl restart user@{uid}.service")
    machine.wait_until_succeeds(activations + " | grep -qx 3")

    # REPLAY: the source rolled back to an OLDER signed tree. Its signature is as good as the day it
    # was made, but its serial is older than the publish the account runs: a failed follow, and the
    # home stands. Put forward again, the newest tree is the one already running.
    machine.succeed(f"${git} push -q -f origin {older}:main")
    follow_fails("older than publish")
    assert machine.succeed(activations).strip() == "3"
    machine.succeed("${git} push -q -f origin HEAD:main")
    machine.succeed(f"systemctl start {unit}")
    assert machine.succeed(activations).strip() == "3"

    # A signed tree that no longer publishes the bound mode here: a failed follow, the home stands.
    machine.succeed("cp ${noHomeHere} ${served}/users/testuser/published.json")
    ${followSeat.signServed}
    follow_fails("publishes no cli home")
    assert machine.succeed(activations).strip() == "3"

    # A signed tree whose index is on ANOTHER compatibility line: it lists the bound mode, but its
    # fields are in a shape this host does not read — the same gate the host puts on its pinned
    # index at eval time. A failed follow naming both versions, and the home stands. Signed
    # `--unchecked`, as a producer on that other line would sign it: this contract's `contract-sign`
    # refuses to list the homes of an index it does not speak, so it cannot check them.
    machine.succeed("cp ${foreignIndex} ${served}/users/testuser/published.json")
    machine.succeed("cd ${served} && ${(mkSourceTools pkgs).sign}/bin/contract-sign --unchecked testuser /root/publish-key && ${push}")
    follow_fails("999.0.0")
    machine.succeed(f"journalctl -u {unit} -b --no-pager | tail -n 20 | grep -F '999.0.0' | grep -qF '${contractVersion}'")
    assert machine.succeed(activations).strip() == "3"
    provenance = machine.succeed("cat /var/lib/contract-follow/testuser/provenance")

    # The remote VANISHES, as a forge that cannot be reached. Nix holds a cached clone of it and
    # would answer from that with exit 0; the follow must not: it fails, and the home stands.
    ${followSeat.vanish}
    follow_fails("cannot reach")
    machine.fail(f"journalctl -u {unit} -b --no-pager | tail -n 20 | grep -q 'already following'")
    assert machine.succeed(activations).strip() == "3"
    assert machine.succeed("cat /var/lib/contract-follow/testuser/provenance") == provenance
  '';
}
