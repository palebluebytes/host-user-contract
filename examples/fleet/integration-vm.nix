# Greeter path END-TO-END with a REAL home (ADR-0018, issue #2), fleet edition — the runtime half
# of the uniform flake-output consumption convention. The declarative binds (hosts/*.nix) consume
# each user's `<u>-contractPackage` at EVAL; here a booted seat consumes the SAME user's ordinary
# published home (`homes.<system>.ada.gui`) at RUNTIME through the greeter, and observes it
# activate. Same user fleet, sibling outputs, two paths — and, since ADR-0007, the same home: a
# greeter binds what a declarative host binds, because no grant can make a home differ.
#
# It lives here, in the fleet flake that legitimately has home-manager (via the users input), for
# the reason the contract's own suite cannot host it: building a real home needs home-manager, and
# the contract depends only on nixpkgs `lib` (ADR-0002). It is a FOCUSED seat node (like the
# contract's greeter-provision-vm), not the full desk host config — so the runtime-provisioned account
# never collides with a declarative one, and the boot stays lean.
#
# It runs on the contract's own mkSeatVM harness (passed in from ./flake.nix, which reaches it
# through the contract's named `testing` surface): the helpers-driven posture (greetd off the
# console, we drive `provision` by hand), so this file declares only what it VARIES — the real home's
# closure pinned onto the seat and the runtime provisioning assertion.
{
  mkSeatVM,
  homeActivation,
  identityJson,
  username,
  mode,
}:
mkSeatVM {
  name = "reference-fleet-integration";

  # Drive the provisioning helper by hand, so keep greetd off the console at boot (the same
  # helpers-driven posture the contract's greeter tests take).
  autologin = null;

  seat = {
    # The real home's closure must be on the VM. It is referenced from the testScript (an
    # interpolated store path), which the driver copies in, but pull it into the system closure
    # explicitly so the build dependency is unambiguous.
    environment.etc."reference-fleet-home".source = homeActivation;
  };

  testScript = ''
    machine.start()
    machine.wait_for_unit("multi-user.target")

    # The roaming user does not exist at build time — this seat never declared ${username}.
    machine.fail("getent passwd ${username}")

    # Runtime provision: fully realize the account from identity.json (shell-side realization,
    # ADR-0020). The MODE rides along because the account plan folds the selected mode's groups
    # in — and it is the SAME mode `homeActivation` was built for, named once by the caller, so the
    # two cannot drift apart (ADR-0012).
    machine.succeed("contract-greeter-provision ${username} ${identityJson} ${mode}")
    machine.succeed("getent passwd ${username}")

    # Then activate the REAL home from ada's published `homes` output as that user, the way the
    # home-arrival route activates one once provision returns: in a login session, with the
    # route's backup extension. (The route itself needs a signed source to fetch; the contract's
    # bind-loop VM drives it end to end.)
    machine.succeed("runuser -l ${username} -c 'HOME_MANAGER_BACKUP_EXT=contract-backup ${homeActivation}/activate'")

    # The account is realized from the real identity (GECOS), not a stub.
    machine.succeed("getent passwd ${username} | cut -d: -f5 | grep -qi reference")

    # The real home-manager home actually activated: its profile is installed.
    machine.succeed("test -e /home/${username}/.nix-profile")

    # …and the home carries NOTHING the contract composed. The gui mode's own `desktop` parameter
    # used to land here as ~/.contract-desktop; it is published in the binding index now, where a
    # seat reads it without opening a home at all (ADR-0021) — proven as data, at eval, in
    # ./checks.nix. So what activated is ada's home and the contract's baseline, and nothing this
    # repo would have to set aside before judging either (ADR-0027).
    machine.fail("test -e /home/${username}/.contract-desktop")

    print(machine.succeed("ls -la /home/${username}"))
  '';
}
