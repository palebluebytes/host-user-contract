# Runtime VM for package policy and daemon restriction (ADR-0016, issue #17), on a FOLLOWED home
# (ADR-0011). A daemon-restricted user (nix-daemon denied) whose contractPackage declares hello +
# curl, with allowedPrograms = ["hello"], ends up with:
#   - hello available in PATH (approved + declared)
#   - curl absent from PATH (declared but not approved)
#   - nix daemon unreachable (no daemon access)
#   - home config deployed (activate ran)
#
# The system fetches, verifies and builds, so the user receives their home without daemon access;
# program scope is applied after the activation, from the host's own packages.
#
# A build-time-binding seat (greeter off, CONTEXT.md); ./follow-seat.nix supplies the pin, the
# publish and the builder.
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

  # Synthetic contractPackage: activate writes a marker; manifest declares hello + curl.
  contractPackage = pkgs.runCommand "daemon-restricted-vm-contract-package" { } ''
    mkdir -p $out
    cat > $out/activate <<'SH'
    #!/bin/sh
    mkdir -p "$HOME"
    echo "daemon-restricted home activated for $USER" > "$HOME/.contract-activated"
    SH
    chmod +x $out/activate
    cat > $out/contract-manifest.json <<'JSON'
    {
      "version": "${contractVersion}",
      "username": "testuser",
      "mode": "cli",
      "packages": ["hello", "curl"]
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
  name = "contract-daemon-restricted";
  greeter = false;
  # A host affording nothing runs the floor and only the floor.
  modes = [ ];

  seat = {
    imports = [ followSeat.seat ];

    # Package policy: only hello is approved.
    contract.packagePolicy.allowedPrograms = [ "hello" ];

    # Restrict the Nix daemon to nix-users only (testuser is NOT in nix-users). The follow runs as
    # the system, so the home still arrives.
    nix.settings.allowed-users = [
      "root"
      "@nix-users"
    ];
    users.groups.nix-users = { };
  };

  testScript = ''
    machine.start()
    machine.wait_for_unit("multi-user.target")
    machine.succeed("getent passwd testuser")

    ${followSeat.publish}
    machine.succeed("systemctl start contract-follow-testuser.service")

    # Activation ran: marker from contractPackage/activate
    machine.succeed("test -f /home/testuser/.contract-activated")

    # hello is approved and declared → in the host-built profile
    machine.succeed("test -x /home/testuser/.nix-profile/bin/hello")

    # curl is declared but NOT approved → absent from the user's profile
    # (Package policy governs ~/.nix-profile, not system-wide availability.)
    machine.fail("test -x /home/testuser/.nix-profile/bin/curl")

    # testuser is not in nix-users → daemon unreachable. Asked about a REAL store path, with root
    # asking the same as the control, so the refusal can only be the daemon's.
    query = "nix-store --query --hash $(readlink -f /run/current-system)"
    machine.succeed(query)
    machine.fail(f"su -s /bin/sh -c '{query}' testuser")

    # ~/.nix-profile points to the host-built profile (symlink exists)
    machine.succeed("test -L /home/testuser/.nix-profile")

    print(machine.succeed("id testuser"))
    print(machine.succeed("ls -la /home/testuser/.nix-profile/bin/ || true"))
  '';
}
