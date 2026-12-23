# Runtime VM: the FULL real login — the one truly-runtime path every other greeter test stops short
# of. greeter-provision-vm/integration-vm drive `provision`/`session` directly with a pre-built home;
# this boots a seat with greetd running the contract's broker on tty1, fronted by the stock front end
# — agreety, from greetd's own package (ADR-0032) — and TYPES at it, as a person would, through both
# of the broker's paths:
#
#   - a WALK-UP (alice): username at agreety, then the broker's flake URL + password questions → the
#     unprivileged broker hands them over the bind socket to the root helper → fetch (real fetch of
#     a local flake) → mode selection → the home-arrival route: Tier-1 signature verification →
#     eval-free password auth → the default builder (a REAL runtime `nix build`) → GC root →
#     provision (account realization) → activation → program scope → provenance, each stage shown
#     at agreety as info → greetd opens the session through PAM, the broker answering its password
#     question. A walk-up the helper refuses shows agreety the helper's reason.
#   - a DECLARED account (carol, in the seat's own config): its whole conversation is greetd's PAM,
#     relayed unchanged → session. Nothing is fetched or built at the prompt.
#
# Each session is observed as what it must be: a logind session of class `user` on seat0, owned by
# the user, with their user manager running — not a desktop run from inside greetd's own session.
# And the broker and its front end hold no power: they run as `greeter`, and the helper's socket
# admits nobody else.
#
# THE SESSION CHOICE, too: the front end sees only the seat's session list (Default, then a marker
# entry per offered desktop). Default starts the desktop the walk-up publishes, a marker pick starts
# the desktop picked, and a command that is no marker starts the published desktop and never runs.
#
# With `secondPrompt` (the greeter-bind-loop-second-prompt check) the seat's PAM stack asks a
# one-time code after the password, so both paths prove the broker relays every PAM prompt: a wrong
# code fails the login with no session, the right one logs in.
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
  # The live contract version, for the homes' manifests (read through `readManifest`).
  contractVersion,
  # The published index's owner (./published.nix): the fixture's index is rendered through it.
  published,
  # A seat whose PAM stack asks a SECOND question after the password — a one-time code (pam_oath) —
  # so the broker must relay every prompt rather than answer one. Both paths then log in only with the
  # right code, and a wrong one fails the login without opening a session.
  secondPrompt ? false,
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
  # The homes are pre-seeded below, and the selected one is COPIED BY A BUILD that takes its time
  # (`slowly`), so the first login has something to wait for. Each activate writes its own mode into the home, so the test sees WHICH home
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
  # How long the selected home takes to build: a few updates' worth (`contract.greeter.progressInterval`).
  buildSeconds = 14;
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
      outputs = inputs:
      let
        # Tools already in the seat's store, as a build's inputs.
        tool = path: builtins.appendContext path { ''${path}.path = true; };
        # The shell ends the build itself: cp closes its output before it exits, and Nix kills a
        # builder it hears no more from.
        slowly = home: derivation {
          name = "bind-loop-slow-home";
          system = "${system}";
          builder = "''${tool "${pkgs.bash}"}/bin/bash";
          PATH = "''${tool "${pkgs.coreutils}"}/bin";
          args = [ "-c" "sleep ${toString buildSeconds}; cp -r ''${home} $out; exit" ];
        };
      in
      {
        contractUsers.${system}.${username}.contractPackages = {
          ${lib.concatMapStrings (m: ''
            ${m} = ${lib.optionalString (m == selectedMode) "slowly "}"''${inputs.home-${m}}";
          '') fixtureModes}
        };
      };
    }
  '';
  fixtureLock = import ./path-lock.nix { inherit pkgs; } (
    lib.mapAttrs' (m: lib.nameValuePair "home-${m}") homes
  );

  # The member's published index: both modes, on this system.
  # It publishes a desktop, too — not the seat's default — so a login that starts "the published
  # desktop" is told apart from one that fell back to the seat's.
  publishedIndex = builtins.toJSON (
    published.renderPublished {
      ${system} = {
        modes = fixtureModes;
        modeParams.${selectedMode}.desktop = publishedDesktop;
        contractPackages = homes;
      };
    }
  );

  # The fetched "user repo", PUBLISHED (ADR-0011): a git repository holding flake.nix + its lock
  # (so archive does not regenerate one and change the built tree) + the member's directory —
  # identity.json (username + a known hashedPassword) and published.json — and, on top, the
  # member's published revision, signed by the producer's own `contract-sign`. Signed by the
  # harness's Tier-1 trust anchor (`signer`), whose public key the seat pins for this principal
  # below. Served from the store as a bare repository, as a forge serves one.
  repo = import ./published-repo.nix { inherit pkgs mkSourceTools published; };
  repos =
    pkgs.runCommand "bind-loop-repos"
      {
        nativeBuildInputs = repo.nativeBuildInputs ++ [ pkgs.perl ];
      }
      ''
        ${repo.functions}
        w=$TMPDIR/work
        mkdir -p "$w/users/${username}"
        cp ${fixtureFlake} "$w/flake.nix"
        cp ${fixtureLock} "$w/flake.lock"

        hash=$(perl -e 'print crypt($ARGV[0], $ARGV[1])' '${password}' '$6$bindloopsalt$')
        printf '{"username":"%s","name":"Bind Loop User","email":"alice@example.invalid","hashedPassword":"%s"}\n' \
          '${username}' "$hash" > "$w/users/${username}/identity.json"
        cp ${pkgs.writeText "published.json" publishedIndex} "$w/users/${username}/published.json"

        install -m600 ${signer}/key "$TMPDIR/key"
        mkdir $out
        repo_publish "$w" ${username} "$TMPDIR/key"
        repo_serve "$w" $out/user.git

        # The same member, signed but with NO published index — what a hand-rolled signer could
        # produce, since `contract-sign` refuses to. The signature is good, so only the greeter's
        # own index check stands between it and a login.
        rm "$w/users/${username}/published.json"
        repo_sign_by_hand "$w" ${username} "$TMPDIR/key"
        repo_serve "$w" $out/unpublished.git
      '';
  userRepo = "git+file://${repos}/user.git";
  unpublishedRepo = "git+file://${repos}/unpublished.git";
  # The desktops the seat offers: each records who it runs as, in which logind session, and which
  # desktop it is, then stays up, so the session can be inspected while it is live. `marker` is the
  # seat's default, `published` the one alice publishes, `picked` one nobody publishes.
  desktopNamed =
    name:
    ''echo "$(id -un) $XDG_SESSION_ID ${name}" > "$HOME/.bind-loop-session"; exec sleep infinity'';
  publishedDesktop = "published";
  # The bind socket, spoken as the broker speaks it.
  bindClient = lib.getExe (import ./bind-client.nix { inherit pkgs; });
  declared = "carol";
  declaredPassword = "declared-pw";
  socat = "${pkgs.socat}/bin/socat";

  # The second question's key and codes: nixpkgs' own pam-oath-login test's, HOTP counter 0 for
  # every user (each user's line in the users file keeps its own counter, and a wrong code does not
  # advance it).
  oathKey = "cdd4083ef8ff1fa9178c6d46bfb1a3";
  oathCode = "143349";
  wrongCode = "000000";
  # What the seat's PAM says before it asks anything, on the second-prompt seat.
  pamNotice = "seat-notice-before-the-password";
  # A session file the system itself carries, which the front end must never be offered.
  leakedSession = "system-session";
in
mkSeatVM {
  name = "contract-greeter-bind-loop" + lib.optionalString secondPrompt "-second-prompt";

  # greetd runs the contract's broker on tty1, agreety in front of it, and the test types at it.
  liveGreeter = true;

  seat =
    { config, lib, ... }:
    {
      imports = lib.optional secondPrompt {
        # greetd's PAM service asks for the password, then — only if it was right — a one-time code:
        # pam_unix requisite (a wrong password ends there, as greetd's auth_error), then pam_oath
        # sufficient (the right code logs in; a wrong one falls through to deny). And before either,
        # PAM says something that asks nothing (pam_echo, an info message), so the walk-up's typed
        # password must still answer the first SECRET question, not merely greetd's first reply.
        security.pam.services.greetd = {
          oathAuth = true;
          rules.auth.notice = {
            order = config.security.pam.services.greetd.rules.auth.unix.order - 10;
            control = "optional";
            modulePath = "${config.security.pam.package}/lib/security/pam_echo.so";
            args = [ pamNotice ];
          };
          rules.auth.unix.control = lib.mkForce "requisite";
          rules.auth.oath = {
            order = config.security.pam.services.greetd.rules.auth.unix.order + 10;
            control = lib.mkForce "sufficient";
          };
        };
        security.pam.oath.window = 10;
        # pam_oath rewrites its users file (the counter), so it is a root-only regular file written
        # at boot, not a store path: one line for the walk-up, one for the declared account.
        systemd.services.oath-users = {
          wantedBy = [ "greetd.service" ];
          before = [ "greetd.service" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          script = ''
            install -m600 /dev/null ${config.security.pam.oath.usersFile}
            printf 'HOTP/E/6 %s - ${oathKey}\n' ${username} ${declared} > ${config.security.pam.oath.usersFile}
          '';
        };
      };

      # What the system shares, as a seat with a desktop installed shares it: an icon theme, and a
      # desktop package's own session file, which the front end must not be offered.
      environment.systemPackages = [
        pkgs.hicolor-icon-theme
        (pkgs.writeTextDir "share/wayland-sessions/${leakedSession}.desktop" ''
          [Desktop Entry]
          Type=Application
          Name=${leakedSession}
          Exec=${leakedSession}
        '')
      ];
      environment.pathsToLink = [
        "/share/icons"
        "/share/wayland-sessions"
      ];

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
      contract.greeter.desktops = lib.genAttrs [ "marker" "picked" publishedDesktop ] (n: {
        command = desktopNamed n;
      });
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

      # What the runtime build resolves to, so nothing is fetched: the homes the source locks (with
      # the shell their activate runs), the tools the selected one is built with, the fetched repos,
      # and the signer.
      virtualisation.additionalPaths = [
        homes.cli
        homes.gui
        pkgs.bash
        pkgs.coreutils
        repos
        signer
      ];
    };

  testScript = ''
    import re

    def session_of(user):
        """The live session a login opened: who its desktop runs as, the logind session it is in, and
        which desktop it is."""
        machine.wait_for_file(f"/home/{user}/.bind-loop-session", timeout=600)
        who, sid, desktop = machine.succeed(f"cat /home/{user}/.bind-loop-session").split()
        assert who == user, f"the desktop runs as {who}, not {user}"
        show = lambda p: machine.succeed(f"loginctl show-session {sid} -p {p} --value").strip()
        assert show("Name") == user, show("Name")
        assert show("Class") == "user", show("Class")
        assert show("Seat") == "seat0", show("Seat")
        machine.wait_for_unit(f"user@{machine.succeed(f'id -u {user}').strip()}.service")
        return sid, desktop

    def end_session(user, sid):
        """Log out, and wait for the seat to be the greeter's again."""
        machine.succeed(f"loginctl terminate-session {sid}")
        machine.succeed(f"rm -f /home/{user}/.bind-loop-session")
        greeter_waiting()

    def front_end():
        return machine.succeed("pgrep -u greeter -x agreety").split()[0]

    def greeter_waiting():
        machine.wait_until_succeeds("pgrep -u greeter -f bin/contract-greeter-broker")
        machine.wait_until_succeeds("pgrep -u greeter -x agreety")

    def tty_lines():
        return [l.rstrip() for l in machine.get_tty_text("1").splitlines() if l.strip()]

    def screen():
        """tty1 with every blank removed, so a line the console wrapped still reads whole."""
        return "".join(machine.get_tty_text("1").split())

    def tty_at(prompt):
        """Wait until tty1's last line ends with `prompt`: the question asked NOW, not one on the
        screen that was already answered."""
        retry(lambda _: (lines := tty_lines()) != [] and lines[-1].endswith(prompt), 600)

    def walk_up(repo="${userRepo}", command=None):
        tty_at("login:")
        if command is not None:
            # agreety's own way to name the session: `!<command>` at its login prompt.
            machine.send_chars(f"!{command}\n")
            tty_at("login:")
        machine.send_chars("${username}\n")
        tty_at("flake URL:")
        machine.send_chars(f"{repo}\n")
        tty_at("password:")
        machine.send_chars("${password}\n")

    def declared_login():
        tty_at("login:")
        machine.send_chars("${declared}\n")
        # greetd's PAM asks this one, not the broker: relayed as it was asked.
        tty_at("Password:")
        machine.send_chars("${declaredPassword}\n")

    def answer_code(user, code):
        """The second question, asked once the password was right: shown to the person, who answers."""
        tty_at(f"One-time password (OATH) for `{user}':")
        machine.send_chars(f"{code}\n")

    def refused(user):
        """A login that failed: agreety is back at its prompt, says so, and no session opened."""
        tty_at("login:")
        assert "Login incorrect" in tty_lines()[-2], tty_lines()
        machine.fail(f"loginctl list-sessions --no-legend | grep -qw {user}")
        machine.fail(f"test -e /home/{user}/.bind-loop-session")

    second_prompt = ${if secondPrompt then "True" else "False"}

    machine.start()
    machine.wait_for_unit("greetd.service")
    machine.wait_for_unit("contract-greeter-bind.socket")

    # The external user does not exist at build time — NixOS users are declarative.
    machine.fail("getent passwd ${username}")

    # The broker and its front end hold no power: they run as greetd's `greeter`, and the helper's
    # socket — the only way to the privileged half — admits that group and root alone.
    greeter_waiting()
    machine.fail("pgrep -u root -f bin/contract-greeter-broker")
    machine.fail("pgrep -u root -x agreety")
    machine.succeed("stat -c '%U:%G %a' /run/contract-greeter/bind.sock | grep -qx 'root:greeter 660'")
    machine.fail("runuser -u ${declared} -- ${socat} -u /dev/null UNIX-CONNECT:/run/contract-greeter/bind.sock")

    # The front end finds the seat's session list, and no other: Default, then a marker entry per
    # offered desktop, none of them a desktop's real command — though the system carries a session
    # file of its own. Every session list under its XDG_DATA_DIRS, as a front end looks them up:
    data_dirs = machine.succeed(
        f"tr '\\0' '\\n' < /proc/{front_end()}/environ | sed -n 's/^XDG_DATA_DIRS=//p'"
    ).strip().split(":")
    machine.succeed("test -e /run/current-system/sw/share/wayland-sessions/${leakedSession}.desktop")
    execs = machine.succeed(
        "runuser -u greeter -- sh -c 'for d in \"$@\"; do cat \"$d\"/wayland-sessions/*.desktop \"$d\"/xsessions/*.desktop; done 2>/dev/null; true' sh "
        + " ".join(data_dirs)
        + " | sed -n 's/^Exec=//p'"
    ).split("\n")
    assert sorted(e for e in execs if e) == [
        "contract-desktop Default",
        "contract-desktop marker",
        "contract-desktop picked",
        "contract-desktop published",
    ], (data_dirs, execs)
    # …while the rest of what the system shares — icon themes, cursors, schemas, which a graphical
    # front end draws with — still resolves through it, as the front end's own user reads it.
    machine.succeed("test -e /run/current-system/sw/share/icons/hicolor/index.theme")
    machine.succeed(
        "runuser -u greeter -- sh -c 'for d in \"$@\"; do test -e \"$d\"/icons/hicolor/index.theme && exit 0; done; exit 1' sh "
        + " ".join(data_dirs)
    )

    # 0. A member who signed but published no index is refused by name, before any account exists —
    # asked over the helper's socket as the broker asks it: framed messages, a stage, then the refusal.
    status, out = machine.execute(
        "runuser -u greeter -- ${bindClient} '${unpublishedRepo}' ${username} '${password}'"
    )
    assert status == 1, (status, out)
    assert out.startswith("progress fetching\n"), out
    assert "\nrefused " in out and "publishes no index" in out, out
    assert "ok " not in out, out
    machine.fail("getent passwd ${username}")

    # …and the same refusal, typed at agreety: its reason reaches the front end.
    walk_up("${unpublishedRepo}")
    refused("${username}")
    assert "info:fetchingyoursource" in screen(), tty_lines()
    assert "error:" in screen() and "publishesnoindexfor'${username}'" in screen(), tty_lines()
    machine.fail("getent passwd ${username}")

    # 0b. A source nobody can reach is tried once more, and the person is told so, naming the host
    # alone; then the login ends, saying why. Asked over the socket, then typed at agreety.
    unreachable = "git+https://unreachable.invalid/users.git"
    status, out = machine.execute(
        f"runuser -u greeter -- ${bindClient} '{unreachable}' ${username} '${password}'"
    )
    assert status == 1 and out.startswith("progress fetching\n"), (status, out)
    assert out.count("notice can't reach unreachable.invalid, trying again\n") == 1, out
    assert out.splitlines()[-1] == f"refused cannot reach {unreachable}", out
    walk_up(unreachable)
    refused("${username}")
    assert screen().count("info:can'treachunreachable.invalid,tryingagain") == 1, tty_lines()
    assert f"error:cannotreach{unreachable}" in screen(), tty_lines()

    if second_prompt:
        # greetd's PAM asks the password, then a one-time code — and a wrong password stops there.
        auth = [l.split() for l in machine.succeed("cat /etc/pam.d/greetd").splitlines() if l.startswith("auth ")]
        rules = [(a[1], a[2].rsplit("/", 1)[-1]) for a in auth]
        unix, oath = ("requisite", "pam_unix.so"), ("sufficient", "pam_oath.so")
        assert unix in rules and oath in rules and rules.index(unix) < rules.index(oath), rules

    # 1. A WALK-UP, typed at agreety: username, then the broker's flake URL and password — and, on a
    # seat that asks one, the second answer, which the person gives: a wrong one fails the login, the
    # right one opens the session. agreety asks for "contract-desktop Default": the published desktop.
    def shown_until(done):
        """Everything tty1 showed until `done()`: the session clears the screen when it starts."""
        seen = ""
        for _ in range(3000):
            if done():
                return seen
            seen += screen()
        raise Exception("the login never got there")

    # The first walk-up is the one that builds: each stage is shown to the person as it begins.
    if second_prompt:
        walk_up()
        seen = shown_until(lambda: tty_lines()[-1].endswith("(OATH) for `${username}':"))
        # PAM said something before it asked the password: shown to the person, and the password
        # they typed to the broker still answered PAM's question — it was never asked again.
        assert "info:${pamNotice}" in seen, seen[-2000:]
        assert "Password:" not in seen, seen[-2000:]
        answer_code("${username}", "${wrongCode}")
        refused("${username}")
        walk_up()
        answer_code("${username}", "${oathCode}")
    else:
        walk_up()
        seen = shown_until(lambda: machine.execute("test -e /home/${username}/.bind-loop-session")[0] == 0)
    for stage in ["fetchingyoursource", "verifyingyourpublish", "buildingyourhome", "settingupyouraccount", "activatingyourhome"]:
        assert f"info:{stage}" in seen, (stage, seen[-2000:])
    # …and the build, which takes ${toString buildSeconds} seconds, says how far along it is every few of them, with
    # Nix's own count and nothing of what it is building.
    updates = set(re.findall(r"info:buildingyourhome\[-{20}\]0%0/1built,(\d+)ssofar", seen))
    assert len(updates) >= 3, (updates, seen[-2000:])
    assert "slow-home" not in seen, seen[-2000:]
    sid, desktop = session_of("${username}")
    assert desktop == "${publishedDesktop}", desktop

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
    end_session("${username}", sid)

    if not second_prompt:
        # THE SESSION CHOICE. A marker pick starts the desktop picked, for this login only…
        walk_up(command="contract-desktop picked")
        sid, desktop = session_of("${username}")
        assert desktop == "picked", desktop
        end_session("${username}", sid)
        # …and a command that is no marker starts the published desktop: it never runs as written.
        walk_up(command="touch /tmp/ran-as-written")
        sid, desktop = session_of("${username}")
        assert desktop == "${publishedDesktop}", desktop
        machine.fail("test -e /tmp/ran-as-written")
        # The broker says so, and in the journal: its own stdio is tty1, which nothing keeps.
        machine.succeed("journalctl -t contract-greeter-broker --no-pager | grep -q 'touch /tmp/ran-as-written.* is not a session this seat offers'")
        end_session("${username}", sid)

    # 2. A DECLARED account: username and password (and the second answer), nothing fetched. It
    # publishes no desktop, so Default is the seat's.
    if second_prompt:
        declared_login()
        answer_code("${declared}", "${wrongCode}")
        refused("${declared}")
    declared_login()
    if second_prompt:
        answer_code("${declared}", "${oathCode}")
    _, desktop = session_of("${declared}")
    assert desktop == "marker", desktop
    machine.fail("journalctl -u 'contract-greeter-bind@*' --no-pager | grep -q ${declared}")
  '';
}
