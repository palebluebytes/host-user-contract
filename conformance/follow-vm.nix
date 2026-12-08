# Runtime VM for FOLLOWING (ADR-0011): a bind binds the account from the pin, and the home arrives
# as the source's newest signed tree. Proves, on a booted seat:
#
#   - the account materializes from the pinned identity, before any home exists;
#   - a source that is not there yet keeps the (empty) home, and the boot-time follow FAILS, saying so;
#   - a published (signed) tree is fetched, verified and activated as the user, with provenance;
#   - following again with nothing new signed activates nothing (edge-triggered on the signed set);
#   - a change pushed without signing is never built: the last home stands;
#   - signing that change publishes it, and the user may follow on demand, unprivileged;
#   - a source that has vanished since is a failed follow, never "already following" off the cached
#     clone Nix keeps of a git remote — and the home stands.
#
# A build-time-binding seat (greeter off, CONTEXT.md), so ./seat-vm.nix's `greeter = false` boot base
# and its signer are all it needs; ./follow-seat.nix supplies the pin, the publish and the builder.
{
  pkgs,
  contractModule,
  system,
  bindContractUser,
  mkSourceTools,
  # The live contract version, interpolated rather than written out: this synthetic package stands
  # in for one THIS contract built.
  contractVersion,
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

  # A synthetic contractPackage: activate appends to a marker, so the test can count activations;
  # its manifest freezes the cli mode.
  contractPackage = pkgs.runCommand "follow-vm-contract-package" { } ''
    mkdir -p $out
    cat > $out/activate <<'SH'
    #!/bin/sh
    mkdir -p "$HOME"
    echo "followed home activated for $USER" >> "$HOME/.contract-activated"
    SH
    chmod +x $out/activate
    cat > $out/contract-manifest.json <<'JSON'
    {
      "version": "${contractVersion}",
      "username": "testuser",
      "mode": "cli",
      "packages": []
    }
    JSON
  '';

  followSeat = import ./follow-seat.nix {
    inherit
      pkgs
      bindContractUser
      mkSourceTools
      signer
      signerPub
      contractPackage
      ;
  };
in
mkSeatVM {
  name = "contract-follow";
  greeter = false;
  inherit (followSeat) seat;

  testScript = ''
    activations = "wc -l < /home/testuser/.contract-activated"

    machine.start()
    machine.wait_for_unit("multi-user.target")

    # The account is the pin's, and exists before any home does.
    machine.succeed("getent passwd testuser")
    machine.succeed("getent passwd testuser | cut -d: -f5 | grep -qx 'Test User'")

    # The boot-time follow found no source: it kept the home it had (none) and failed, saying so,
    # after its retries.
    machine.wait_until_succeeds("systemctl show -p ActiveState --value contract-follow-testuser.service | grep -qx failed")
    machine.succeed("journalctl -u contract-follow-testuser.service -b --no-pager | grep -q 'cannot reach .* after 6 attempts'")
    machine.fail("test -e /home/testuser/.contract-activated")

    # PUBLISH, then follow: fetched, verified, activated as the user, provenance recorded.
    ${followSeat.publish}
    machine.succeed("systemctl start contract-follow-testuser.service")
    assert machine.succeed(activations).strip() == "1"
    machine.succeed("stat -c %U /home/testuser/.contract-activated | grep -qx testuser")
    machine.succeed("grep -qx 'mode=cli' /var/lib/contract-follow/testuser/provenance")

    # Nothing new signed: following again activates nothing.
    machine.succeed("systemctl start contract-follow-testuser.service")
    assert machine.succeed(activations).strip() == "1"

    # A change pushed without signing is not a publish: never built, the last home stands.
    ${followSeat.touch}
    machine.succeed("systemctl start contract-follow-testuser.service")
    assert machine.succeed(activations).strip() == "1"
    machine.succeed("journalctl -u contract-follow-testuser.service -b --no-pager | grep -q 'carries no signature'")

    # Signing it is: the USER follows on demand, unprivileged, and the new tree activates.
    ${followSeat.signServed}
    machine.succeed("runuser -u testuser -- contract-follow")
    assert machine.succeed(activations).strip() == "2"
    provenance = machine.succeed("cat /var/lib/contract-follow/testuser/provenance")

    # The remote VANISHES, as a forge that cannot be reached. Nix holds a cached clone of it and
    # would answer from that with exit 0; the follow must not: it fails, and the home stands.
    ${followSeat.vanish}
    machine.fail("systemctl start contract-follow-testuser.service")
    machine.succeed("systemctl show -p Result --value contract-follow-testuser.service | grep -qx exit-code")
    machine.succeed("journalctl -u contract-follow-testuser.service -b --no-pager | tail -n 20 | grep -q 'cannot reach'")
    machine.fail("journalctl -u contract-follow-testuser.service -b --no-pager | tail -n 20 | grep -q 'already following'")
    assert machine.succeed(activations).strip() == "2"
    assert machine.succeed("cat /var/lib/contract-follow/testuser/provenance") == provenance
  '';
}
