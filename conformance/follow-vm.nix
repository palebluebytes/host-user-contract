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
#   - following again with nothing new signed activates nothing (edge-triggered on the signed set),
#     and neither does a commit outside the signed set;
#   - a change pushed without signing is never built: the follow FAILS, and the last home stands;
#   - signing that change publishes it, and the user may follow on demand, unprivileged;
#   - the user's own manager asks for a follow at login;
#   - a signed tree that stops publishing the bound mode is a failed follow, and the home stands;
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

  # THE HOME, as the source publishes it: a fixed-output derivation over ./fixtures/follow-home, so
  # the derivation the source's flake declares and the one built here resolve to ONE store path —
  # a fixed output's path is its name and hash, whatever builds it. Pre-seeded into the VM, it is what
  # the default builder's real `nix build` finds already there. Its activate records the backup
  # extension it was run with; its manifest freezes the cli mode.
  homeName = "follow-vm-home";
  homeHash = "sha256-QRonsVQY/gbTA+uAFw5AB/OYf0prUQq/66ZTgY6aG8w=";
  home = pkgs.runCommand homeName {
    outputHashMode = "recursive";
    outputHash = homeHash;
  } "cp -r ${./fixtures/follow-home} $out";

  # A LOCKED INPUT the home's evaluation reads. Restricted evaluation refuses it unless the lock's
  # own scheme (`path:`) is in `allowed-uris`, which is what the follow derives from the lock — so a
  # home that builds at all proves that derivation, and the posture, ran.
  input = "${./fixtures/follow-input}";
  inputHash = "sha256-3tOQJhTwgK11h4NkAdiSzMdwZQxT4Oy5n/2/YuQlt7c=";

  publishedSystems = [
    "x86_64-linux"
    "aarch64-linux"
  ];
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
        outputs = { self, dep }:
          let
            home = system:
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
                  ''
                    derivation {
                      name = "${homeName}";
                      inherit system;
                      builder = "/bin/false";
                      outputHashMode = "recursive";
                      outputHash = "${homeHash}";
                    }''
              };
          in
          {
            contractUsers = builtins.listToAttrs (map (system: {
              name = system;
              value.testuser.contractPackages.cli = home system;
            }) [ ${lib.concatMapStringsSep " " (s: ''"${s}"'') publishedSystems} ]);
          };
      }
    '';
  inherit (pkgs) lib;
  lock = pkgs.writeText "flake.lock" (
    builtins.toJSON {
      nodes = {
        dep = {
          flake = false;
          locked = {
            type = "path";
            path = input;
            narHash = inputHash;
          };
          original = {
            type = "path";
            path = input;
          };
        };
        root.inputs.dep = "dep";
      };
      root = "root";
      version = 7;
    }
  );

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
  inherit (followSeat) served push;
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
    machine.succeed("grep -qx 'package=${home}' /var/lib/contract-follow/testuser/provenance")

    # No registry: the URL is fetched, the name the system registry maps to it is not.
    machine.succeed("${fetch} git+file://${remote} 1")
    machine.fail("${fetch} flake:followalias 1")
    machine.fail("${fetch} followalias 1")

    # Nothing new signed: following again activates nothing.
    machine.succeed(f"systemctl start {unit}")
    assert machine.succeed(activations).strip() == "1"

    # A commit OUTSIDE the signed set changes nothing either: still following, nothing activated.
    machine.succeed("echo elsewhere > ${served}/README && ${push}")
    machine.succeed(f"systemctl start {unit}")
    assert machine.succeed(activations).strip() == "1"
    machine.succeed(f"journalctl -u {unit} -b --no-pager | tail -n 5 | grep -q 'already following'")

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
    machine.succeed("echo again > ${served}/users/testuser/unsigned-change")
    ${followSeat.signServed}
    uid = machine.succeed("id -u testuser").strip()
    machine.succeed(f"systemctl restart user@{uid}.service")
    machine.wait_until_succeeds(activations + " | grep -qx 3")

    # A signed tree that no longer publishes the bound mode here: a failed follow, the home stands.
    machine.succeed(
        "cd ${served}/users/testuser && "
        + "${pkgs.jq}/bin/jq '.systems[\"${system}\"].homes = []' published.json > p && mv p published.json"
    )
    ${followSeat.signServed}
    follow_fails("publishes no cli home")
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
