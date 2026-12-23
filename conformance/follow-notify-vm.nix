# Runtime VM: a graphical account is TOLD what is happening to its home (ADR-0011) — by a user service
# that starts with its graphical session, in one notification replaced in place. There is no desktop
# here, only the two things one brings: a user target that reaches graphical-session.target, and a
# notification server, a stand-in that writes down each notification it is sent.
#
# What it proves:
#   - a session with NO notification server starts, and stays, all the same — and one that turns up
#     late is told what is going on then;
#   - a build, the home it stages, a failure and a retry are each told once, all under one id;
#   - a follow with nothing new tells nothing, and between changes the service takes no CPU time;
#   - it stops with the session.
#
# The home comes from a stand-in builder that the test holds, breaks and points at a home, so each
# state stays up for as long as the test looks at it. What each says is ./follow-status.nix's to
# prove; who has the service, and the option that turns it off, is ./turnkey-bind.nix's.
{
  pkgs,
  system,
  contractModule,
  bindContractUser,
  mkSourceTools,
  contractVersion,
  # The published index's owner (./published.nix), for an account that publishes a `gui` home.
  published,
}:
let
  inherit (pkgs) lib;
  inherit
    (import ./seat-vm.nix {
      inherit pkgs system contractModule;
    })
    mkSeatVM
    signer
    signerPub
    ;

  homeOf =
    generation:
    pkgs.runCommand "follow-notify-home-${toString generation}" { } ''
      mkdir $out
      cp ${pkgs.writeScript "follow-notify-activate-${toString generation}" ''
        #!${pkgs.runtimeShell}
        echo ${toString generation} > "$HOME/.generation"
      ''} $out/activate
      cp ${
        pkgs.writeText "contract-manifest.json" (
          builtins.toJSON {
            version = contractVersion;
            username = "testuser";
            mode = "gui";
            packages = [ ];
          }
        )
      } $out/contract-manifest.json
    '';
  homes = map homeOf [
    1
    2
    3
  ];

  # The pin, with the account's index as a producer of a `gui` home renders it.
  pinned = pkgs.runCommand "follow-notify-pin" { } ''
    mkdir -p $out/users/testuser
    cp ${./fixtures/sources/follow-seat/users/testuser/identity.json} $out/users/testuser/identity.json
    cp ${
      pkgs.writeText "published.json" (
        builtins.toJSON (
          published.renderPublished {
            ${system} = {
              modes = [
                "cli"
                "gui"
              ];
              contractPackages = lib.genAttrs [ "cli" "gui" ] (_: null);
            };
          }
        )
      )
    } $out/users/testuser/published.json
  '';
  followSeat = import ./follow-seat.nix {
    inherit
      pkgs
      bindContractUser
      mkSourceTools
      signer
      signerPub
      pinned
      ;
    contractPackage = builtins.head homes;
  };
  inherit (followSeat) served;

  # The notification server: org.freedesktop.Notifications, one line of JSON per notification.
  server =
    pkgs.writers.writePython3Bin "fake-notifications"
      {
        libraries = [ pkgs.python3Packages.dbus-next ];
        doCheck = false;
      }
      ''
        import asyncio
        import json
        import os

        from dbus_next.aio import MessageBus
        from dbus_next.service import ServiceInterface, method


        class Notifications(ServiceInterface):
            last = 0

            def __init__(self):
                super().__init__("org.freedesktop.Notifications")

            @method()
            def Notify(self, app: "s", replaces: "u", icon: "s", summary: "s", body: "s",
                       actions: "as", hints: "a{sv}", timeout: "i") -> "u":
                if not replaces:
                    self.last += 1
                    replaces = self.last
                with open(os.path.expanduser("~/told"), "a") as f:
                    f.write(json.dumps([replaces, summary, body]) + "\n")
                return replaces

            @method()
            def GetCapabilities(self) -> "as":
                return ["body"]

            @method()
            def GetServerInformation(self) -> "ssss":
                return ["fake", "contract", "1", "1.2"]

            @method()
            def CloseNotification(self, id: "u"):
                pass


        async def main():
            bus = await MessageBus().connect()
            bus.export("/org/freedesktop/Notifications", Notifications())
            await bus.request_name("org.freedesktop.Notifications")
            await bus.wait_for_disconnect()


        asyncio.run(main())
      '';

  loginKey = pkgs.runCommand "follow-notify-login-key" { nativeBuildInputs = [ pkgs.openssh ]; } ''
    mkdir -p $out
    ssh-keygen -q -t ed25519 -N "" -C follow-notify-login -f $out/key
  '';
in
mkSeatVM {
  name = "contract-follow-notify";
  greeter = false;
  seat = {
    imports = [ followSeat.seat ];
    # A builder the test drives: it waits while held, fails while broken, and answers with the home
    # it is pointed at.
    contract.homeBuilder = lib.mkForce (
      pkgs.writeShellScript "follow-notify-builder" ''
        while [ -e /srv/hold ]; do ${pkgs.coreutils}/bin/sleep 0.5; done
        [ ! -e /srv/broken ] || exit 1
        exec ${pkgs.coreutils}/bin/cat /srv/home
      ''
    );
    virtualisation.additionalPaths = homes;
    services.openssh.enable = true;
    users.users.testuser.openssh.authorizedKeys.keyFiles = [ "${loginKey}/key.pub" ];
    # The two halves of a desktop: a session target, and somebody to show notifications.
    systemd.user.targets.fake-desktop = {
      bindsTo = [ "graphical-session.target" ];
      before = [ "graphical-session.target" ];
    };
    systemd.user.services.fake-notifications.serviceConfig.ExecStart = lib.getExe server;
  };

  testScript = ''
    import json

    unit = "contract-follow-testuser.service"
    notifier = "contract-follow-notify-testuser.service"
    # Not `-M testuser@`: that logs the user in, and a login asks for a follow.
    user = "runuser -u testuser -- env XDG_RUNTIME_DIR=/run/user/$(id -u testuser) systemctl --user"

    def told():
        """Every notification the account's desktop was sent: its id, summary and body."""
        out = machine.succeed("cat /home/testuser/told 2>/dev/null || true")
        return [json.loads(l) for l in out.splitlines()]

    def tells(count, summary, body):
        """The desktop has been told `count` things, this one last, in the one notification."""
        retry(lambda _: len(told()) >= count, 30)
        all = told()
        assert len(all) == count and all[-1] == [1, summary, body], all

    def idle():
        """Wait out any follow that began before what the test does next."""
        machine.wait_until_succeeds(f"systemctl show -P ActiveState {unit} | grep -qx -e inactive -e failed")

    def publish(change, home):
        idle()
        machine.succeed(f"echo {change} > ${served}/users/testuser/change", f"echo {home} > /srv/home")
        ${lib.replaceStrings [ "\n" ] [ "" ] followSeat.signServed}

    homes = ${builtins.toJSON (map toString homes)}

    machine.start()
    machine.wait_for_unit("multi-user.target")
    machine.succeed(f"mkdir -p /srv && echo {homes[0]} > /srv/home")
    ${followSeat.publish}
    machine.succeed(f"systemctl start {unit}")
    machine.succeed("grep -qx 1 /home/testuser/.generation")

    # The user is logged in, and their desktop comes up with nobody to show a notification.
    machine.succeed("install -m600 ${loginKey}/key /root/login-key")
    machine.wait_for_unit("sshd.service")
    machine.succeed(
        "ssh -n -i /root/login-key -o BatchMode=yes -o StrictHostKeyChecking=no "
        + "-o UserKnownHostsFile=/dev/null testuser@localhost 'exec sleep infinity' >/dev/null 2>&1 &"
    )
    machine.wait_until_succeeds("pgrep -u testuser -x sleep")
    # The login's own follow has nothing to do.
    idle()
    machine.fail(f"{user} is-active {notifier}")
    machine.succeed(f"{user} start fake-desktop.target")
    machine.succeed(f"{user} is-active graphical-session.target {notifier}")

    # A BUILD starts, and nobody can be told yet; the session and the service stand…
    machine.succeed("touch /srv/hold")
    publish("two", homes[1])
    machine.succeed(f"systemctl start --no-block {unit}")
    machine.wait_until_succeeds("runuser -u testuser -- contract-follow --status | grep -qx 'building your home'")
    machine.sleep(5)
    machine.succeed(f"{user} is-active graphical-session.target {notifier}")
    # …and a server that turns up is told.
    machine.succeed(f"{user} start fake-notifications.service")
    tells(1, "Your new home is being built", "You can go on working.")

    # The home is STAGED: the same notification now says so, and how to apply it.
    machine.succeed("rm /srv/hold")
    ready = ("Your new home is ready", "It applies when you log out, or run `contract-follow` to apply it now.")
    tells(2, *ready)
    machine.succeed("grep -qx 1 /home/testuser/.generation")

    # A follow with NOTHING NEW tells nothing, and the service sleeps between changes.
    idle()
    machine.succeed(f"systemctl start {unit}")
    machine.sleep(5)
    tells(2, *ready)
    cpu = f"{user} show -P CPUUsageNSec {notifier}"
    before = machine.succeed(cpu)
    machine.sleep(10)
    assert machine.succeed(cpu) == before and before.strip().isdigit(), before

    # APPLIED, as it said: that is told too, since the notification up says otherwise.
    machine.succeed("runuser -u testuser -- contract-follow")
    machine.succeed("grep -qx 2 /home/testuser/.generation")
    retry(lambda _: told()[-1] == [1, "Your home is up to date", ""], 30)

    # A follow that FAILS says why, in our words…
    machine.succeed("touch /srv/broken")
    publish("three", homes[2])
    machine.fail(f"systemctl start {unit}")
    retry(lambda _: told()[-1] == [1, "Your home could not be updated", "Your home could not be built."], 30)
    machine.succeed("rm /srv/broken")

    # …and so does one that is tried again.
    ${followSeat.vanish}
    machine.execute(f"systemctl start {unit}")
    retry(
        lambda _: told()[-1]
        == [1, "Your home could not be updated", "Can't reach your source. It is tried again on its own."],
        60,
    )
    assert {t[0] for t in told()} == {1}, told()

    # It goes with the session, and has never failed.
    machine.succeed(f"{user} stop fake-desktop.target graphical-session.target")
    machine.wait_until_fails(f"{user} is-active {notifier}")
    machine.fail(f"{user} is-failed {notifier}")
  '';
}
