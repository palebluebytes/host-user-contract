# Runtime VM for FOLLOWING (ADR-0011): a bind binds the account from the pin, and the home arrives
# as the user's PUBLISHED REVISION on the source's main. Proves, on a booted seat with two users
# bound from one source:
#
#   - the account materializes from the pinned identity, before any home exists;
#   - a source that is not there yet keeps the (empty) home, and the boot-time follow FAILS, saying so
#     and that it tries again at once;
#   - ONLY a failed fetch is tried again: every program of the route tells one apart from any other
#     failure, and a bad signature, a refused publish or a failed build is not retried;
#   - a login while a retry is waiting starts a follow at once, and the retries afresh;
#     `contract-follow` fails without retrying, and is not held by the wait; and a source that stays
#     away is given up on, said so;
#   - a fetch consults no registry: a name the system registry maps to the source is not followed;
#   - a publish evaluates every published home with IFD off first, and refuses one that needs IFD;
#   - a published revision is fetched, verified, built by the contract's DEFAULT builder under the
#     pinned posture — a locked input readable only because the lock's scheme is allowed — and
#     activated as the user with a backup extension, with provenance;
#   - a LOCAL ACTIVATION — the user activating a home through `contract-activate-local`, which leaves
#     the contract's mark — stands: a follow of a publish of that home records it and activates
#     nothing, and so does the last logout's activation of a home staged before the user activated
#     it themselves;
#   - a FIRST HOME that is published while its user is logged in is activated at once, by the follow
#     their login asked for, and `contract-follow --status` advises to log out and back in; the next
#     one they publish in that session is staged, as every later home is;
#   - `contract-follow --status`, run by the user, is right after each of the follows here — checking,
#     staged, and failed or retrying with why — a follow that was killed included; no other user can
#     read it; and `contract-follow` itself says why it failed;
#   - following again with nothing new published activates nothing (edge-triggered on what was
#     signed);
#   - a commit pushed to main without publishing — outside a member's directory or inside one —
#     fails no follow: each user's published revision has not moved, so both are already following;
#   - one user publishing moves their home alone: the other is still already following;
#   - the user may follow on demand, unprivileged;
#   - a real login (SSH) asks for a follow, though the lingering account's manager is up from boot
#     and the login never touches it;
#   - a replayed older publish is a failed follow: the serial a follow records reaches the plan;
#   - a published revision whose content hash is not the tree fetched at it is refused with its own
#     message, before anything is built;
#   - a published revision that stops publishing the bound mode is a failed follow, and the home
#     stands — the plan's "keep", carried out;
#   - a source that has vanished since is a failed follow, never "already following" off the cached
#     clone Nix keeps of a git remote — and the home stands;
#   - a follow that hangs is killed at its start timeout and is a failed follow, and a login meanwhile
#     is not held by it;
#   - a login STAGES the home: built, rooted and recorded with provenance of its own, and not
#     activated while the session is open; a second login builds nothing more; the last session
#     closing activates it, and leaves the status of a fetch that is still being tried again as it is;
#   - `contract-follow`, run by the user in a session, activates at once, a first home with the same
#     advice as any other way; with the source out of reach it applies the staged home, and still fails;
#   - a home staged before the machine went down is activated at the next boot, though the source
#     is gone by then;
#   - a WIPED home comes back from the last ROOTED home: /home is tmpfs here, as on an impermanent
#     host, so a reboot with the source still unreachable empties it, and the boot-time follow
#     re-activates the home it last rooted before it fetches — and still fails, saying why. A name
#     whose follow state was not persisted gets the documented fallback instead: an empty home and
#     a failed follow, not an error in the route;
#   - a source that vanished and comes back is followed with no login and nobody asking, by both, on
#     the schedule as shipped.
#
# What a follow DECIDES — edge-triggering, never going back, which reason keeps a home, program
# scope — is the follow plan's, proven with no machine (./follow-plan.nix); an index on another
# compatibility line is the published-index reader's (./published-index.nix); what the signer signs
# and the verifier answers is ./published-revision.nix's. This VM keeps what needs a machine:
# fetching, signatures, systemd, polkit and linger, activation, and the script carrying out the
# plan's answers.
#
# A build-time-binding seat (greeter off, CONTEXT.md), so ./seat-vm.nix's `greeter = false` boot base
# and its signer are all it needs; ./follow-seat.nix supplies the pins, the publish and the push.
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

  # The two users the source publishes, both bound here.
  members = [
    "testuser"
    "otto"
  ];

  # THE HOMES of each user, as the source publishes them: store paths the source LOCKS as inputs and
  # publishes as its contractPackage, so the default builder's real `nix build` has nothing to
  # build — a nested test VM cannot run a fresh sandboxed build — yet evaluates the source's own
  # flake under the pinned posture to find it. Pre-seeded into the VM. Its activate records the
  # backup extension it was run with; its manifest, read through the contract's `readManifest`, is
  # this user's on this contract's line, frozen to the cli mode.
  #
  # One per GENERATION, each with an `activate` of its own: the account's active home is the package
  # whose `activate` the contract's mark names, so a publish that should activate must publish a
  # home the account does not run. The source publishes the generation its member's `generation`
  # file names (the first, with none), so the test moves a home by editing that file.
  generations = 11;
  homeOf =
    username: generation:
    pkgs.runCommand "follow-vm-home-${username}-${toString generation}" { } ''
      mkdir $out
      { cat ${./fixtures/follow-home/activate}; echo "# generation ${toString generation}"; } > $out/activate
      chmod +x $out/activate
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
    '';
  homes = lib.genAttrs members (u: lib.genAttrs (map toString (lib.range 1 generations)) (homeOf u));
  # The home of testuser's `generation`.
  homeAt = generation: homes.testuser.${toString generation};
  home = homeAt 1;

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
        ${lib.concatStrings (
          lib.concatLists (
            lib.mapAttrsToList (
              u: gs:
              lib.mapAttrsToList (g: h: ''
                inputs.home-${u}-${g} = {
                  url = "path:${h}";
                  flake = false;
                };
              '') gs
            ) homes
          )
        )}
        outputs = inputs:
          let
            generation = user:
              let f = ./users + "/''${user}/generation"; in
              if builtins.pathExists f then builtins.replaceStrings [ "\n" ] [ "" ] (builtins.readFile f) else "1";
            homeOf = system: user:
              assert builtins.readFile "''${inputs.dep}/marker" == "follow-vm locked input\n";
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
                  ''"''${inputs."home-''${user}-''${generation user}"}"''
              };
          in
          {
            contractUsers = builtins.listToAttrs (map (system: {
              name = system;
              value = builtins.listToAttrs (map (user: {
                name = user;
                value.contractPackages.cli = homeOf system user;
              }) [ ${lib.concatMapStringsSep " " (u: ''"${u}"'') members} ]);
            }) [ ${lib.concatMapStringsSep " " (s: ''"${s}"'') publishedSystems} ]);
          };
      }
    '';
  inherit (pkgs) lib;
  lock = import ./path-lock.nix { inherit pkgs; } (
    {
      dep = input;
    }
    // lib.concatMapAttrs (u: gs: lib.mapAttrs' (g: lib.nameValuePair "home-${u}-${g}") gs) homes
  );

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
      flake = flakeWith { };
      inherit lock;
      seed = [ input ] ++ lib.concatMap lib.attrValues (lib.attrValues homes);
    };
  };
  inherit (followSeat) served push git;
  homeTools = mkHomeTools pkgs { homeBuilder = null; };
  fetch = "${homeTools.fetch}/bin/contract-fetch-source";
  build = "${homeTools.build}/bin/contract-build-home";
  # The build step of a host whose own builder fails with the very status that says a fetch failed.
  buildFailing75 = "${
    (mkHomeTools pkgs { homeBuilder = pkgs.writeShellScript "follow-vm-builder-75" "exit 75"; }).build
  }/bin/contract-build-home";
  # A source that locks an input nobody serves.
  unreachableInput = pkgs.runCommand "follow-vm-unreachable-input" { } ''
    mkdir $out
    cp ${pkgs.writeText "flake.nix" ''
      {
        inputs.gone = {
          url = "git+https://localhost:1/gone";
          flake = false;
        };
        outputs = _: { };
      }
    ''} $out/flake.nix
    cp ${
      pkgs.writeText "flake.lock" (
        builtins.toJSON {
          nodes = {
            gone = {
              flake = false;
              locked = {
                type = "git";
                url = "https://localhost:1/gone";
                rev = "0123456789abcdef0123456789abcdef01234567";
                narHash = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
                lastModified = 1;
                revCount = 1;
                ref = "refs/heads/main";
              };
              original = {
                type = "git";
                url = "https://localhost:1/gone";
              };
            };
            root.inputs.gone = "gone";
          };
          root = "root";
          version = 7;
        }
      )
    } $out/flake.lock
  '';
  # …and one that is no flake: its flake.nix does not parse.
  notAFlake = pkgs.runCommand "follow-vm-not-a-flake" { } ''
    cp -r --no-preserve=mode ${unreachableInput} $out
    echo '{ inputs = ' > $out/flake.nix
  '';
  sign = "${(mkSourceTools pkgs).sign}/bin/contract-sign";
  activateLocal = "${(mkSourceTools pkgs).activateLocal}/bin/contract-activate-local";
  # Where the contract marks the home an account runs (CONTEXT.md, active home).
  activeMark = ".local/state/contract/home";
  remote = "/srv/users.git";
  # The key a real login over SSH presents.
  loginKey = pkgs.runCommand "follow-vm-login-key" { nativeBuildInputs = [ pkgs.openssh ]; } ''
    mkdir -p $out
    ssh-keygen -q -t ed25519 -N "" -C follow-vm-login -f $out/key
  '';
  loginKeyPub = lib.removeSuffix "\n" (builtins.readFile "${loginKey}/key.pub");
in
mkSeatVM {
  name = "contract-follow";
  greeter = false;
  seat = {
    imports = [ followSeat.seat ];
    # A real login path: SSH, with a key the test holds.
    services.openssh.enable = true;
    users.users.testuser.openssh.authorizedKeys.keys = [ loginKeyPub ];
    users.users.otto.openssh.authorizedKeys.keys = [ loginKeyPub ];
    # The seat is its own forge for a `git+ssh:` fetch: the forge side of it runs git-upload-pack.
    environment.systemPackages = [ pkgs.git ];
    # AN IMPERMANENT /home: a reboot wipes every home, while the root — and with it the follow's
    # state directory, which the host must persist — survives. The store's writable layer is on disk
    # too, so the home a follow built and rooted survives the reboot as it would on a real host.
    virtualisation.fileSystems."/home" = {
      device = "tmpfs";
      fsType = "tmpfs";
      # Mounted before the accounts are realized, so their homes are created on it.
      neededForBoot = true;
    };
    virtualisation.writableStoreUseTmpfs = false;
    # A name the SYSTEM registry maps to the source. A follow consults no registry, this one
    # included, so fetching the name must fail while fetching the URL succeeds.
    nix.registry.followalias.to = {
      type = "git";
      url = "file://${remote}";
    };
  };

  testScript = ''
    activations = "wc -l < /home/testuser/.contract-activated"
    otto_activations = "wc -l < /home/otto/.contract-activated"
    unit = "contract-follow-testuser.service"
    otto = "contract-follow-otto.service"
    # A real login as the user: SSH, which opens a PAM session like any login does. `-n`: ssh reads
    # nothing, so it never touches the console the driver's shell runs on — a login that once came
    # back without the driver ever seeing its result hung this test until its global timeout.
    login = (
        "ssh -n -i /root/login-key -o BatchMode=yes -o StrictHostKeyChecking=no "
        + "-o UserKnownHostsFile=/dev/null testuser@localhost"
    )

    def journal(u):
        return machine.succeed(f"journalctl -u {u} -b --no-pager | tail -n 20")

    def show(u, prop):
        return machine.succeed(f"systemctl show -P {prop} {u}").strip()

    def wait_for(u, prop, value, timeout=120):
        machine.wait_until_succeeds(f"systemctl show -P {prop} {u} | grep -qx '{value}'", timeout=timeout)

    def says(expected, user="testuser"):
        # What the user is told, asked as themselves.
        got = machine.succeed(f"runuser -u {user} -- contract-follow --status").splitlines()
        assert got == expected, (got, expected)

    ready = "a new home is ready: it applies when you log out, or run `contract-follow` to apply it now"

    def follow_fails(why, cause, u=unit, retried=False):
        machine.fail(f"systemctl start {u}")
        assert show(u, "Result") == "exit-code"
        assert why in journal(u), journal(u)
        # A failed fetch waits for its retry; anything else has failed for good.
        assert show(u, "SubState") == ("auto-restart" if retried else "failed"), journal(u)
        assert show(u, "NRestarts") == "0"
        how = "failed, and is tried again on its own" if retried else "failed"
        says([f"the last follow {how}: {cause}"])

    def said(u, what):
        machine.succeed(f"journalctl -u {u} -b --no-pager | grep -qF '{what}'")

    def failed_once(u):
        # The first try is over, whatever a retry is doing by now.
        machine.wait_until_succeeds(f"[ $(systemctl show -P NRestarts {u}) -ge 1 ]", timeout=180)
        said(u, "cannot reach")

    # The retries, on a schedule of the test's own: every wait `wait`, given up after `limit`.
    def retry_every(wait, limit):
        machine.succeed(
            f"mkdir -p /run/systemd/system/{unit}.d",
            f"printf '[Service]\\nRestartSec={wait}\\nRestartSteps=0\\nRestartMaxDelaySec=infinity\\n"
            + f"Environment=CONTRACT_FOLLOW_RETRIES={limit}\\n' > /run/systemd/system/{unit}.d/retry.conf",
            "systemctl daemon-reload",
        )

    def exits(status, command):
        got, out = machine.execute(f"{command} 2>&1")
        assert got == status, f"{command} exited {got}, not {status}: {out}"

    def already_following(u):
        count = f"journalctl -u {u} -b --no-pager | grep -c 'already following' || true"
        before = int(machine.succeed(count))
        machine.succeed(f"systemctl start {u}")
        assert int(machine.succeed(count)) == before + 1, journal(u)

    machine.start()
    machine.wait_for_unit("multi-user.target")

    # The account is the pin's, and exists before any home does.
    machine.succeed("getent passwd testuser")
    machine.succeed("getent passwd testuser | cut -d: -f5 | grep -qx 'Test User'")

    # The boot-time follow found no source: it kept the home it had (none) and failed, saying so,
    # after its attempts — and that it tries again, which it then does at once.
    machine.wait_until_succeeds(f"journalctl -u {unit} -b --no-pager | grep -qF 'trying again now'")
    machine.succeed(f"journalctl -u {unit} -b --no-pager | grep -q 'cannot reach .* after 6 attempts'")
    machine.wait_until_succeeds(f"[ $(systemctl show -P NRestarts {unit}) -ge 1 ]", timeout=20)
    machine.fail("test -e /home/testuser/.contract-activated")
    # The follows are asked for by hand from here: publishing takes several pushes, and a retry that
    # met the source half published would fail for good, rightly.
    machine.succeed(f"systemctl stop {unit} {otto}")

    # A publish whose home needs IFD is refused before anything is signed.
    machine.succeed(
        "mkdir -p /tmp/ifd/users && cp -r --no-preserve=mode ${./fixtures/sources/follow-seat}/users/. /tmp/ifd/users/",
        "cp ${flakeWith { ifd = true; }} /tmp/ifd/flake.nix && cp ${lock} /tmp/ifd/flake.lock",
        "install -m600 ${signer}/key /root/ifd-key",
        "cd /tmp/ifd && ${pkgs.git}/bin/git init -q && ${pkgs.git}/bin/git add -A"
        + " && ${pkgs.git}/bin/git -c user.name=p -c user.email=p@example.invalid commit -q -m ifd",
    )
    out = machine.fail("cd /tmp/ifd && ${sign} testuser /root/ifd-key 2>&1")
    # Nix's own refusal, not merely contract-sign's: the home failed for needing IFD and nothing else.
    assert "'allow-import-from-derivation' is disabled" in out, out
    machine.fail("test -e /tmp/ifd/users/testuser/contract.sig")

    # PUBLISH both users (checked), then follow: fetched, verified, built by the default builder,
    # activated as the user with the backup extension, provenance recorded.
    ${followSeat.publish}
    machine.succeed(f"systemctl start {unit}")
    assert machine.succeed(activations).strip() == "1"
    machine.succeed("stat -c %U /home/testuser/.contract-activated | grep -qx testuser")
    machine.succeed("grep -q 'backup=contract-backup' /home/testuser/.contract-activated")
    machine.succeed("grep -qx 'mode=cli' /var/lib/contract-follow/testuser/provenance")
    # The provenance names the PUBLISHED revision: the commit testuser signed, not main's head.
    published_rev = machine.succeed("cut -d' ' -f1 ${served}/users/testuser/contract.revision").strip()
    machine.succeed(f"grep -qx 'rev={published_rev}' /var/lib/contract-follow/testuser/provenance")
    # The follow says so in the journal as itself, whichever route its home arrived by.
    machine.succeed(f"journalctl -u {unit} -b --no-pager | grep -qF 'contract-follow[testuser]: activated'")
    # The package is the home the source locked, as its own copy in the store.
    machine.succeed(
        "cmp ${home}/contract-manifest.json "
        + "$(sed -n 's/^package=//p' /var/lib/contract-follow/testuser/provenance)/contract-manifest.json"
    )
    says(["your home is up to date"])

    # A FIRST HOME IN A SESSION. otto has no home yet and logs in: the follow his login asks for
    # activates it while the session is open, and says he will see all of it at the next login.
    machine.succeed("install -m600 ${loginKey}/key /root/login-key")
    machine.wait_for_unit("sshd.service")
    otto_login = login.replace("testuser@", "otto@")
    machine.fail("test -e /home/otto/.contract-activated")
    machine.succeed(f"{otto_login} 'exec sleep 600' </dev/null >/dev/null 2>&1 &")
    machine.wait_until_succeeds("pgrep -u otto -x sleep")
    machine.wait_until_succeeds("grep -qx mode=cli /var/lib/contract-follow/otto/provenance")
    wait_for(otto, "ActiveState", "inactive")
    assert machine.succeed(otto_activations).strip() == "1"
    machine.succeed("pgrep -u otto -x sleep")
    says(["your home is active: log out and back in to see all of it"], "otto")
    # His status is his own: not another user's to read, though root may, and not one's to write.
    machine.fail("runuser -u testuser -- contract-follow --status otto")
    machine.succeed("contract-follow --status otto")
    machine.fail("runuser -u otto -- sh -c 'echo > /run/contract-follow/otto/status'")
    # A LATER HOME, published in that same session, is staged: only a first one goes in under it.
    machine.succeed("echo 2 > ${served}/users/otto/generation")
    ${followSeat.signServedAs "otto"}
    machine.succeed(f"systemctl start {otto}")
    assert machine.succeed(otto_activations).strip() == "1"
    says([ready], "otto")
    machine.succeed("pkill -u otto -x sleep")
    machine.wait_until_succeeds(otto_activations + " | grep -qx 2")
    wait_for("contract-follow-logout-otto.service", "ActiveState", "inactive")
    says(["your home is up to date"], "otto")

    # A `git+ssh:` SOURCE, fetched as a fleet host fetches its users repo off a forge: `ssh` named by
    # GIT_SSH_COMMAND with the host's own key, and a PATH that holds nothing, as systemd's minimal
    # PATH holds no ssh. The fetch must carry the ssh it calls. The forge is this seat's own sshd.
    machine.succeed(
        "install -d -m 700 /root/.ssh",
        "cat /etc/ssh/ssh_host_ed25519_key.pub >> /root/.ssh/authorized_keys",
    )
    machine.wait_for_unit("sshd.service")
    machine.succeed(
        "PATH=/var/empty GIT_SSH_COMMAND='ssh -i /etc/ssh/ssh_host_ed25519_key"
        + " -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null'"
        + " ${fetch} git+ssh://root@localhost${remote} 1"
    )

    # No registry: the URL is fetched, the name the system registry maps to it is not.
    machine.succeed("${fetch} git+file://${remote} 1")
    machine.fail("${fetch} flake:followalias 1")
    machine.fail("${fetch} followalias 1")

    # A FAILED FETCH IS TOLD APART, by the status the retry goes by: a source that cannot be reached
    # and an input that cannot, but neither a source that is refused, nor one that is no flake, nor a
    # builder that failed, whatever status it failed with.
    exits(75, "${fetch} git+file:///srv/nowhere.git 1")
    exits(1, "${fetch} followalias 1")
    exits(75, "${build} ${unreachableInput} testuser cli tier1")
    exits(1, "${build} ${notAFlake} testuser cli tier1")
    exits(1, "${buildFailing75} ${served} testuser cli tier1")

    # Nothing new published: following again activates nothing.
    already_following(unit)
    assert machine.succeed(activations).strip() == "1"

    # A commit pushed to main without publishing fails no follow. The WHOLE TREE at a published
    # revision is what is built, so a shared module any home might import, pushed unsigned, is not
    # built — and nor is a change inside a member's directory. Neither published revision moved:
    # both users are already following.
    machine.succeed("mkdir -p ${served}/shared && echo '{ }' > ${served}/shared/module.nix && ${push}")
    already_following(unit)
    already_following(otto)
    machine.succeed("echo unsigned > ${served}/users/testuser/unsigned-change && ${push}")
    already_following(unit)
    already_following(otto)
    assert machine.succeed(activations).strip() == "1"
    assert machine.succeed(otto_activations).strip() == "2"

    # testuser PUBLISHES, alone: the USER follows on demand, unprivileged, and the new revision
    # activates…
    machine.succeed("echo 2 > ${served}/users/testuser/generation")
    ${followSeat.signServed}
    # Kept, to replay once a newer publish has been followed.
    older = machine.succeed("${git} rev-parse HEAD").strip()
    machine.succeed("runuser -u testuser -- contract-follow")
    assert machine.succeed(activations).strip() == "2"
    # …while otto, who did not publish, is still on the revision otto published.
    already_following(otto)
    assert machine.succeed(otto_activations).strip() == "2"

    # LOGIN: a real login — over SSH, a session PAM opens — asks for a follow. The account lingers,
    # so its manager has been up since boot and a login does not start it: the trigger is the
    # session, not the manager, and the manager is left exactly as it was.
    machine.succeed("loginctl show-user testuser -p Linger --value | grep -qx yes")
    uid = machine.succeed("id -u testuser").strip()
    manager = machine.succeed(f"systemctl show -p InvocationID --value user@{uid}.service").strip()
    assert manager != "", "the lingering account's manager is not running"
    machine.succeed(
        "echo again > ${served}/users/testuser/unsigned-change",
        "echo 3 > ${served}/users/testuser/generation",
    )
    ${followSeat.signServed}
    machine.succeed(f"{login} true", timeout=120)
    machine.wait_until_succeeds(activations + " | grep -qx 3")
    assert machine.succeed(f"systemctl show -p InvocationID --value user@{uid}.service").strip() == manager

    homes_at = ${builtins.toJSON (lib.mapAttrs (_: h: "${h}") homes.testuser)}
    staged = "/var/lib/contract-follow/testuser/staged/provenance"
    active = "/var/lib/contract-follow/testuser/provenance"

    def published_now():
        return machine.succeed("cut -d' ' -f1 ${served}/users/testuser/contract.revision").strip()

    def hold_session():
        # A session that stays open until the test ends it: a login running a command that waits.
        machine.succeed(f"{login} 'exec sleep 600' </dev/null >/dev/null 2>&1 &")
        machine.wait_until_succeeds("pgrep -u testuser -x sleep")

    def end_session():
        machine.succeed("pkill -u testuser -x sleep")

    def follow_done():
        machine.wait_until_succeeds(f"systemctl show -p ActiveState --value {unit} | grep -qx inactive")

    def publish_generation(g, why):
        machine.succeed(
            f"echo {g} > ${served}/users/testuser/generation",
            f"echo {why} > ${served}/users/testuser/unsigned-change",
        )
        ${followSeat.signServed}

    def activate_locally(g):
        machine.succeed(f"runuser -l testuser -c '${activateLocal} {homes_at[str(g)]}'")

    # A LOCAL ACTIVATION: the user activates a home they built themselves through the contract's
    # own tool, which leaves the contract's mark — then publishes that home. The follow builds the
    # package the account already runs: it records the publish and its provenance, says it is
    # already following, and activates nothing over the user's own activation.
    follow_done()
    activate_locally(4)
    assert machine.succeed(activations).strip() == "4"
    machine.succeed("runuser -u testuser -- readlink /home/testuser/${activeMark} | grep -qx ${homeAt 4}")
    publish_generation(4, "local")
    already_following(unit)
    assert machine.succeed(activations).strip() == "4"
    machine.succeed(f"grep -qx 'rev={published_now()}' {active}")

    # STAGE, THEN ACTIVATE, THE SAME PACKAGE: a login stages a publish, the user activates that very
    # home themselves while the session is open, and the last logout's activation finds it already
    # the active home — it records it, and activates nothing.
    publish_generation(5, "staged-local")
    rev = published_now()
    hold_session()
    machine.wait_until_succeeds(f"grep -qx 'rev={rev}' {staged}")
    follow_done()
    assert machine.succeed(activations).strip() == "4"
    activate_locally(5)
    assert machine.succeed(activations).strip() == "5"
    end_session()
    machine.wait_until_succeeds(f"grep -qx 'rev={rev}' {active}")
    machine.succeed(f"test ! -e {staged}")
    machine.wait_until_succeeds(
        "journalctl -u contract-follow-logout-testuser -b --no-pager"
        + f" | grep -qF 'already following {rev} (cli)'"
    )
    assert machine.succeed(activations).strip() == "5"

    # NEVER GOES BACK: the serial the follow recorded reaches the plan. The remote is rolled back to
    # an older publish — it verifies, and what it signed differs from what the account runs, so
    # only the recorded serial tells it apart: a failed follow, and the home stands. The login's
    # follow is let finish first: it records the serial after it activates, and a start while it
    # runs would join it rather than follow the rolled-back remote.
    machine.wait_until_succeeds(f"systemctl show -p ActiveState --value {unit} | grep -qx inactive")
    machine.succeed(f"${git} push -q -f origin {older}:main")
    follow_fails("older than publish", "your publish is older than one this host has seen")
    assert machine.succeed(activations).strip() == "5"
    machine.succeed("${git} push -q -f origin HEAD:main")

    # A published revision whose content hash is not the tree at it — signed by the user's own key,
    # with a newer serial — is refused with its own message, before anything is built.
    machine.succeed(
        "cd ${served}/users/testuser"
        + " && read -r rev _ < contract.revision"
        + " && serial=$(($(cat contract.serial) + 1)) && bogus=$(printf '0%.0s' $(seq 64))"
        + " && printf 'contract-user testuser\\ncontract-serial %s\\ncontract-revision %s\\ncontract-content %s\\n' \"$serial\" \"$rev\" \"$bogus\""
        + " | ${pkgs.openssh}/bin/ssh-keygen -Y sign -q -f /root/publish-key -n contract > contract.sig"
        + " && echo \"$rev $bogus\" > contract.revision && echo \"$serial\" > contract.serial"
        + " && ${push}"
    )
    follow_fails("is not the tree testuser signed", "your published files are not the ones that were signed")
    assert machine.succeed(activations).strip() == "5"

    # Signed by a key nobody here trusts; then trusted, but with a home that does not build. Neither
    # is a failed fetch, so neither is tried again.
    machine.succeed("cd ${served} && ${push} && ${sign} --unchecked testuser /root/login-key && ${push}")
    follow_fails(
        "carries no signature by a key trusted for testuser",
        "your publish has no signature this host trusts",
    )
    machine.succeed(
        "echo 99 > ${served}/users/testuser/generation",
        "cd ${served} && ${push} && ${sign} --unchecked testuser /root/publish-key && ${push}",
    )
    follow_fails("the build of", "your home could not be built")
    # The user who asks is told why, and not only which unit failed.
    out = machine.fail("runuser -u testuser -- contract-follow 2>&1")
    assert out == "contract-follow: your home could not be built\n", out
    assert machine.succeed(activations).strip() == "5"

    # A published revision that no longer publishes the bound mode here: a failed follow, the home
    # stands.
    machine.succeed(
        "echo 5 > ${served}/users/testuser/generation",
        "cp ${noHomeHere} ${served}/users/testuser/published.json",
    )
    ${followSeat.signServed}
    follow_fails("publishes no cli home", "your publish has no home for this host")
    assert machine.succeed(activations).strip() == "5"
    provenance = machine.succeed("cat /var/lib/contract-follow/testuser/provenance")

    # The remote VANISHES, as a forge that cannot be reached. Nix holds a cached clone of it and
    # would answer from that with exit 0; the follow must not: it fails, and the home stands.
    ${followSeat.vanish}
    retry_every("1h", 99)
    follow_fails("cannot reach", "can't reach your source", retried=True)
    assert "trying again now" in journal(unit), journal(unit)
    machine.fail(f"journalctl -u {unit} -b --no-pager | tail -n 20 | grep -q 'already following'")
    assert machine.succeed(activations).strip() == "5"
    assert machine.succeed("cat /var/lib/contract-follow/testuser/provenance") == provenance

    # Later tries go quiet: here one asked for by hand, which counts as the next.
    machine.fail(f"systemctl start {unit}")
    assert show(unit, "NRestarts") == "1"
    said(unit, "the fetch failed again")

    # A LOGIN DURING THE WAIT starts a follow at once: the next retry is an hour away. It is the first
    # of a schedule of its own, and says so.
    first_tries = f"journalctl -u {unit} -b --no-pager | grep -cF 'trying again now'"
    before = int(machine.succeed(first_tries))
    machine.succeed(f"timeout 15 {login} true")
    wait_for(unit, "SubState", "start", timeout=20)
    wait_for(unit, "SubState", "auto-restart")
    assert int(machine.succeed(first_tries)) == before + 1, journal(unit)
    assert show(unit, "NRestarts") == "0"

    # `contract-follow`, meanwhile, runs without waiting for the retry, and fails without one of its
    # own, saying why.
    now = "contract-follow-now-testuser.service"
    out = machine.fail("runuser -u testuser -- contract-follow 2>&1")
    assert out == "contract-follow: can't reach your source; a follow in the background tries again\n", out
    says(["the last follow failed, and is tried again on its own: can't reach your source"])
    assert show(now, "SubState") == "failed"
    assert "cannot reach" in journal(now) and "trying again" not in journal(now), journal(now)
    assert show(unit, "SubState") == "auto-restart"

    # STOPPED while it waits, it is not tried again, and nobody is told that it is.
    machine.succeed(f"systemctl stop {unit}")
    says(["the last follow failed: can't reach your source"])

    # A source that stays away is GIVEN UP on, at the bound, and the follow says so.
    retry_every("1s", 1)
    machine.fail(f"systemctl start {unit}")
    machine.wait_until_succeeds(f"journalctl -u {unit} -b --no-pager | grep -qF 'gave up'", timeout=120)
    wait_for(unit, "SubState", "failed")
    assert show(unit, "NRestarts") == "1"
    says(["the last follow failed: can't reach your source"])
    machine.succeed(f"rm /run/systemd/system/{unit}.d/retry.conf && systemctl daemon-reload")

    # A FOLLOW CANNOT HANG. It runs under a start timeout generous enough for a first build…
    assert machine.succeed(f"systemctl show -p TimeoutStartUSec --value {unit}").strip() == "2h"
    # …which this test shortens, and a remote that never answers: its HEAD is a pipe nobody writes,
    # so the fetch blocks on it forever.
    machine.succeed(
        f"mkdir -p /run/systemd/system/{unit}.d",
        f"printf '[Service]\\nTimeoutStartSec=20s\\n' > /run/systemd/system/{unit}.d/timeout.conf",
        "systemctl daemon-reload",
        "mv ${remote}.gone ${remote} && rm ${remote}/HEAD && mkfifo ${remote}/HEAD",
    )
    machine.succeed(f"systemctl start --no-block {unit}")
    machine.wait_until_succeeds(f"systemctl show -p ActiveState --value {unit} | grep -qx activating")
    # A login while the follow hangs is not held by it: the session opens and closes at once.
    machine.succeed(f"timeout 15 {login} true")
    machine.succeed(f"systemctl show -p ActiveState --value {unit} | grep -qx activating")
    says(["checking your source for a newer home"])
    # The hung follow is killed at its timeout and is a FAILED follow; the home stands.
    machine.wait_until_succeeds(f"systemctl show -p ActiveState --value {unit} | grep -qx failed", timeout=60)
    machine.succeed(f"systemctl show -p Result --value {unit} | grep -qx timeout")
    says(["the last follow failed: it took too long and was stopped"])
    assert machine.succeed(activations).strip() == "5"
    assert machine.succeed("cat /var/lib/contract-follow/testuser/provenance") == provenance

    # A LOGIN STAGES THE HOME. The remote answers again, with the timeout as shipped, and a
    # revision that publishes the bound mode again, with a home the account does not run.
    machine.succeed(
        f"rm /run/systemd/system/{unit}.d/timeout.conf && systemctl daemon-reload",
        "rm ${remote}/HEAD && echo 'ref: refs/heads/main' > ${remote}/HEAD",
        "cp ${./fixtures/sources/follow-seat}/users/testuser/published.json ${served}/users/testuser/",
    )
    publish_generation(6, "staged")

    # The login's follow builds, roots and STAGES the published revision — and does not activate it
    # while the session is open. The provenance tells the staged home apart from the active one.
    rev = published_now()
    hold_session()
    machine.wait_until_succeeds(f"grep -qx 'rev={rev}' {staged}")
    follow_done()
    machine.succeed(f"journalctl -u {unit} -b --no-pager | grep -qF 'contract-follow[testuser]: staged {rev}'")
    machine.succeed(f"test -e $(sed -n 's/^package=//p' {staged})/activate")
    assert machine.succeed(activations).strip() == "5"
    assert machine.succeed(f"cat {active}") == provenance
    says([ready])
    # Logging in again while it is staged builds nothing more: already staged.
    machine.succeed(f"{login} true", timeout=120)
    machine.wait_until_succeeds(f"journalctl -u {unit} -b --no-pager | grep -qF 'already staged {rev}'")
    follow_done()
    assert machine.succeed(activations).strip() == "5"

    # The LAST session closes — the one held open, after the one above — and the staged home
    # activates: it is the active home now, and nothing is staged.
    end_session()
    machine.wait_until_succeeds(activations + " | grep -qx 6")
    machine.wait_until_succeeds(f"grep -qx 'rev={rev}' {active}")
    machine.succeed(f"test ! -e {staged}")

    # contract-follow, run by the user in a session, activates NOW: the user asked.
    publish_generation(7, "now")
    rev = published_now()
    hold_session()
    machine.wait_until_succeeds(f"grep -qx 'rev={rev}' {staged}")
    assert machine.succeed(activations).strip() == "6"
    machine.succeed(f"{login} contract-follow", timeout=600)
    assert machine.succeed(activations).strip() == "7"
    machine.succeed(f"grep -qx 'rev={rev}' {active}")
    machine.succeed(f"test ! -e {staged}")
    says(["your home is up to date"])

    # A FIRST home that `contract-follow` brings in a session comes with the same advice as one that
    # arrived by itself. The machine forgets the account's, so its next is its first.
    machine.succeed("rm -r /var/lib/contract-follow/testuser /home/testuser/.local/state/contract")
    machine.succeed("runuser -u testuser -- contract-follow")
    assert machine.succeed(activations).strip() == "8"
    says(["your home is active: log out and back in to see all of it"])
    end_session()

    # `contract-follow` with THE SOURCE OUT OF REACH applies the home that is staged, as the user was
    # told it would, and still fails: it cannot say there is no newer one.
    publish_generation(10, "staged-offline")
    rev = published_now()
    hold_session()
    machine.wait_until_succeeds(f"grep -qx 'rev={rev}' {staged}")
    follow_done()
    ${followSeat.vanish}
    out = machine.fail("runuser -u testuser -- contract-follow 2>&1")
    assert out == (
        "contract-follow: the home that was ready is active now, but looking for a newer one failed:"
        + " can't reach your source\n"
    ), out
    assert machine.succeed(activations).strip() == "9"
    machine.succeed(f"grep -qx 'rev={rev}' {active}", f"test ! -e {staged}")
    says(["the last follow failed: can't reach your source", "the home that was ready is active now"])
    end_session()
    machine.succeed("mv ${remote}.gone ${remote}")

    # A LOGOUT WHILE A FAILED FETCH WAITS to be tried again activates the staged home, and the status
    # goes on saying what is still true: the source is out of reach, and is tried again.
    publish_generation(11, "logout-offline")
    rev = published_now()
    hold_session()
    machine.wait_until_succeeds(f"grep -qx 'rev={rev}' {staged}")
    follow_done()
    ${followSeat.vanish}
    retry_every("1h", 99)
    machine.fail(f"systemctl start {unit}")
    retried = "the last follow failed, and is tried again on its own: can't reach your source"
    says([retried, ready])
    end_session()
    machine.wait_until_succeeds(activations + " | grep -qx 10")
    wait_for("contract-follow-logout-testuser.service", "ActiveState", "inactive")
    machine.succeed(f"test ! -e {staged}")
    assert show(unit, "SubState") == "auto-restart"
    says([retried])
    machine.succeed(
        f"systemctl stop {unit}",
        f"rm /run/systemd/system/{unit}.d/retry.conf && systemctl daemon-reload",
        "mv ${remote}.gone ${remote}",
    )

    # A STAGED HOME IS ACTIVATED AT THE NEXT BOOT. Staged during a session, and the machine goes down
    # hard, so no logout activates it — and the source is gone by the time it is back, so the boot's
    # follow fails, and still activates the home it had staged.
    publish_generation(8, "boot")
    rev = published_now()
    hold_session()
    machine.wait_until_succeeds(f"grep -qx 'rev={rev}' {staged}")
    follow_done()
    assert machine.succeed(activations).strip() == "10"
    ${followSeat.vanish}
    machine.succeed("sync")
    machine.crash()
    machine.start()
    failed_once(unit)
    # /home is tmpfs here, so the crash took every earlier activation with it. The boot restored the
    # last home it had activated, then activated the one it had staged.
    assert machine.succeed(activations).strip() == "2"
    machine.succeed(f"journalctl -u {unit} -b --no-pager | grep -qF 'restored the last rooted home'")
    machine.succeed(f"grep -qx 'rev={rev}' {active}")
    machine.succeed(f"test ! -e {staged}")

    # THE MACHINE REBOOTS with the source still unreachable, and /home wiped. testuser's follow
    # state persisted; otto's did not, as on a host that does not persist the state directory.
    rooted = machine.succeed("readlink -f /var/lib/contract-follow/testuser/home").strip()
    machine.succeed("rm -rf /var/lib/contract-follow/otto")
    machine.shutdown()
    machine.start()
    machine.wait_for_unit("multi-user.target")

    # testuser's last ROOTED home is activated again, before and without a fetch — and the follow
    # still fails, saying why.
    failed_once(unit)
    said(unit, f"restored the last rooted home {rooted}")
    assert machine.succeed(activations).strip() == "1"
    machine.succeed("stat -c %U /home/testuser/.contract-activated | grep -qx testuser")
    machine.succeed("grep -q 'backup=contract-backup' /home/testuser/.contract-activated")

    # otto has no state to restore from: the documented fallback — an empty home, and a follow that
    # fails because the source is unreachable, not because of anything in the route.
    failed_once(otto)
    machine.fail(f"journalctl -u {otto} -b --no-pager | grep -q restored")
    machine.fail("test -e /home/otto/.contract-activated")

    # THE SOURCE COMES BACK, with a newer publish of testuser's, and nobody logs in or asks: the
    # retries bring both homes, on the schedule as shipped.
    machine.succeed("${git} remote set-url origin ${remote}.gone")
    publish_generation(9, "back")
    machine.succeed("${git} remote set-url origin ${remote} && mv ${remote}.gone ${remote}")
    machine.wait_until_succeeds(activations + " | grep -qx 2", timeout=400)
    machine.wait_until_succeeds(f"grep -qx 'rev={published_now()}' {active}")
    machine.wait_until_succeeds(otto_activations + " | grep -qx 1", timeout=400)
  '';
}
