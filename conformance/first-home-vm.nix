# Runtime VM: a DECLARED account's FIRST HOME, waited for at the login prompt (ADR-0032, ADR-0011). It
# boots a seat with greetd running the contract's broker behind agreety, as ./bind-loop-vm.nix does,
# and binds two followed accounts whose homes nobody has published yet — a machine set up before its
# users' source could be reached. It types at the prompt, as those users would:
#
#   - with the SOURCE DOWN, a wrong password is refused and nobody asks about a home; the right one
#     shows the fetch being tried once more, says why there is no home, and opens the session;
#   - with the wait's helper GONE, the login says there is no home and opens the session: whatever
#     breaks, nobody is locked out;
#   - with the source up, a first login shows the home being built and opens a session that has it from
#     the start, and the next login of that account waits for nothing;
#   - a home that takes longer than the LIMIT (shortened here) leaves the login to a session without
#     one, and is activated in that session when it is ready.
#
# And the socket behind it admits the greeter alone, and answers nothing about an account the seat
# does not follow.
{
  pkgs,
  system,
  contractModule,
  greeterModule,
  bindContractUser,
  mkSourceTools,
  # The live contract version, for the homes' manifests (read through `readManifest`).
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
  atTheGreeter = import ./at-the-greeter.nix;

  # How long each account's home takes to build, in seconds: one a login waits for, showing a few
  # updates (`contract.greeter.progressInterval`), and one that outlasts the limit.
  limit = 60;
  buildSeconds = {
    otto = 14;
    testuser = limit + 40;
  };
  members = lib.attrNames buildSeconds;
  password = "first-home-pw";

  # Where the contract marks the home an account runs (CONTEXT.md, active home).
  activeMark = ".local/state/contract/home";

  # The homes: store paths the source locks as inputs, each COPIED BY A BUILD that takes its time, so
  # the default builder really builds, offline, from what the seat has (./bind-loop-vm.nix's way).
  homes = lib.genAttrs members (
    username:
    pkgs.runCommand "first-home-${username}" { } ''
      mkdir $out
      cp ${pkgs.writeScript "first-home-activate" ''
        #!${pkgs.runtimeShell}
        echo arrived > "$HOME/.first-home"
      ''} $out/activate
      cp ${
        pkgs.writeText "contract-manifest.json" (
          builtins.toJSON {
            version = contractVersion;
            inherit username;
            mode = "cli";
            packages = [ ];
          }
        )
      } $out/contract-manifest.json
    ''
  );
  flake = pkgs.writeText "flake.nix" ''
    {
      inputs = {
        ${lib.concatMapStrings (u: ''
          home-${u} = {
            url = "path:${homes.${u}}";
            flake = false;
          };
        '') members}
      };
      outputs = inputs:
      let
        tool = path: builtins.appendContext path { ''${path}.path = true; };
        # The shell ends the build itself, as in ./bind-loop-vm.nix.
        slowly = system: seconds: home: derivation {
          name = "first-home-slow";
          inherit system;
          builder = "''${tool "${pkgs.bash}"}/bin/bash";
          PATH = "''${tool "${pkgs.coreutils}"}/bin";
          args = [ "-c" "sleep ''${toString seconds}; cp -r ''${home} $out; exit" ];
        };
        homesOn = system: {
          ${lib.concatMapStrings (u: ''
            ${u}.contractPackages.cli = slowly system ${toString buildSeconds.${u}} "''${inputs.home-${u}}";
          '') members}
        };
      in
      {
        contractUsers.x86_64-linux = homesOn "x86_64-linux";
        contractUsers.aarch64-linux = homesOn "aarch64-linux";
      };
    }
  '';

  followSeat = import ./follow-seat.nix {
    inherit
      pkgs
      bindContractUser
      mkSourceTools
      signer
      signerPub
      members
      ;
    source = {
      inherit flake;
      lock = import ./path-lock.nix { inherit pkgs; } (
        lib.mapAttrs' (u: lib.nameValuePair "home-${u}") homes
      );
      seed = lib.attrValues homes ++ [
        pkgs.bash
        pkgs.coreutils
      ];
    };
  };

  python = lib.getExe pkgs.python3;
  # One question over the first-home socket, framed as the broker frames it; prints the answer.
  askFirstHome = pkgs.writeText "ask-first-home.py" ''
    import json, socket, struct, sys

    s = socket.socket(socket.AF_UNIX)
    s.connect("/run/contract-greeter/first-home.sock")
    body = json.dumps({"type": "first-home", "username": sys.argv[1]}).encode()
    s.sendall(struct.pack("=I", len(body)) + body)
    size = struct.unpack("=I", s.recv(4, socket.MSG_WAITALL))[0]
    print(s.recv(size, socket.MSG_WAITALL).decode())
  '';
in
mkSeatVM {
  name = "contract-greeter-first-home";
  liveGreeter = true;
  seat =
    { lib, ... }:
    {
      imports = [ followSeat.seat ];
      nix.settings.substituters = lib.mkForce [ ];
      # The accounts log in with a password the test types.
      users.users = lib.genAttrs members (_: {
        password = lib.mkForce password;
      });
      contract.greeter = {
        firstHomeLimit = limit;
        # The desktop says whether the home was there when it started.
        desktops.marker.command = atTheGreeter.sessionMarker ''$([ -e "$HOME/${activeMark}" ] && echo with-home || echo without-home)'';
        defaultDesktop = "marker";
      };
    };

  testScript = ''
    ${atTheGreeter.script}

    def log_in(user, password="${password}"):
        tty_at("login:")
        machine.send_chars(f"{user}\n")
        tty_at("Password:")
        machine.send_chars(f"{password}\n")

    def shown_at_login(user):
        """Log in, and everything the person was shown until the session's desktop ran."""
        log_in(user)
        return shown_until(lambda: machine.execute(f"test -e /home/{user}/{session_file}")[0] == 0)

    def waits():
        """How many logins have waited for a first home."""
        return int(machine.succeed(
            "journalctl -b -u 'contract-greeter-first-home@*' --no-pager | grep -c 'waiting for the first one' || true"
        ))

    def quiet():
        """Stop the follows' own retries, so only a login asks for a home."""
        for user in ["testuser", "otto"]:
            machine.succeed(f"systemctl stop contract-follow-{user}.service contract-follow-logout-{user}.service")

    without = "info:couldn'tgetyourhome,startingwithoutit"

    machine.start()
    machine.wait_for_unit("greetd.service")
    machine.wait_for_unit("contract-greeter-first-home.socket")
    greeter_waiting()

    # The socket is the greeter's alone, and tells nothing of an account this seat does not follow.
    machine.succeed("stat -c '%U:%G %a' /run/contract-greeter/first-home.sock | grep -qx 'root:greeter 660'")
    machine.fail("runuser -u otto -- ${python} ${askFirstHome} testuser")
    for name in ["root", "nobody-here"]:
        out = machine.succeed(f"runuser -u greeter -- ${python} ${askFirstHome} {name}")
        assert "refused" in out and "starting without it\"" in out, out

    # A WRONG PASSWORD never asks about the home.
    log_in("testuser", "not-the-password")
    tty_at("login:")
    assert "Login incorrect" in tty_lines()[-2], tty_lines()
    assert waits() == 0

    # THE SOURCE IS DOWN: tried once more, then said, and the session opens.
    seen = shown_at_login("testuser")
    assert "info:can'treachyoursource,tryingagain" in seen, seen[-2000:]
    assert f"{without}:can'treachyoursource" in seen, seen[-2000:]
    sid, home = session_of("testuser")
    assert home == "without-home", home
    assert waits() == 1
    end_session("testuser", sid)

    # NO HELPER to ask: the session opens all the same.
    machine.succeed("systemctl stop contract-greeter-first-home.socket")
    seen = shown_at_login("otto")
    assert without in seen, seen[-2000:]
    sid, home = session_of("otto")
    assert home == "without-home", home
    end_session("otto", sid)
    machine.succeed("systemctl start contract-greeter-first-home.socket")

    # THE SOURCE IS UP. The first login waits for the home, and is shown how far along it is: Nix's
    # counts, in our words, and nothing of what is being built.
    quiet()
    ${followSeat.publish}
    machine.fail("test -e /home/otto/${activeMark}")
    seen = shown_at_login("otto")
    assert "info:buildingyourhome" in seen, seen[-2000:]
    updates = set(re.findall(r"info:buildingyourhome\[-{20}\]0%0/1built,(\d+)ssofar", seen))
    assert len(updates) >= 2, (updates, seen[-2000:])
    assert "first-home-slow" not in seen and without not in seen, seen[-2000:]
    sid, home = session_of("otto")
    assert home == "with-home", home
    machine.succeed("grep -qx arrived /home/otto/.first-home")
    assert waits() == 2
    # Nix's log is kept for the wait alone.
    machine.fail("test -e /var/lib/contract-follow/otto/nix-log")
    end_session("otto", sid)

    # EVERY LATER LOGIN passes straight through.
    seen = shown_at_login("otto")
    assert "info:" not in seen, seen[-2000:]
    sid, home = session_of("otto")
    assert home == "with-home", home
    assert waits() == 2
    end_session("otto", sid)

    # THE LIMIT: the session opens without the home, which is said; the follow goes on, and the home is
    # activated in that session when it is ready.
    quiet()
    seen = shown_at_login("testuser")
    assert "info:yourhomeistakinglong,startingwithoutit" in seen, seen[-2000:]
    sid, home = session_of("testuser")
    assert home == "without-home", home
    machine.fail("test -e /home/testuser/.first-home")
    machine.succeed("systemctl show -P ActiveState contract-follow-testuser.service | grep -qx activating")
    status = "runuser -u testuser -- contract-follow --status"
    assert machine.succeed(status) == "building your home\n"
    machine.wait_until_succeeds("grep -qx arrived /home/testuser/.first-home", timeout=180)
    machine.wait_until_succeeds("systemctl show -P ActiveState contract-follow-testuser.service | grep -qx inactive")
    assert machine.succeed(f"loginctl show-session {sid} -P State").strip() == "active"
    out = machine.succeed(status)
    assert out == "your home is active: log out and back in to see all of it\n", out
  '';
}
