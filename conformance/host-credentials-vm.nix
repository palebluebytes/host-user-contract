# Runtime VM: A WALK-UP'S SOURCE NEVER FETCHES WITH THE HOST'S CREDENTIALS (ADR-0011, ADR-0018). The
# greeter's bind helper is root, and so are the fetch of a walk-up's source and the `nix flake
# archive` of its lock. A source's lock may name any input over a scheme it uses — `git+ssh:`
# included — so a stranger's tree could lock a private repository that root's SSH identity reads and
# have the seat copy it into the world-readable store: a confused deputy.
#
# This seat plays its own forge: sshd on localhost, a `forge` account holding a private repository
# that only it can read, and root holding a key that account authorizes, with the forge's host key in
# root's known_hosts — a host that follows a private source over ssh looks exactly like this. A
# walk-up tree, signed by a key the seat trusts for any name, locks that repository as a plain
# input. Its login must be refused, with nothing of the repository in the store and no publickey
# login at the forge; root itself can still fetch the very same lock entry, so the refusal is the
# greeter's and not a broken fixture.
#
# What this established before the fix: `ssh` finds root's identity and known hosts through the
# password database, not $HOME, so the greeter's fresh $HOME hid nothing. The shipped bind unit
# refused the fetch only because its PATH happened to hold no `ssh`; given one, root's key logged
# in at the forge and `nix flake archive` copied the repository into the store. The seat here gives
# the unit `ssh`, so the refusal it checks is the greeter's own.
#
# A second walk-up proves the same for the home's EVALUATION, which runs `contract-build-home`'s
# posture: the seat's netrc reads a private HTTP tarball, the walk-up's lock makes `http:` an
# allowed scheme, and her home `fetchTree`s the tarball. Before the fix the posture replaced the
# greeter's uncredentialed NIX_CONFIG, so the evaluation presented the netrc, fetched it and logged
# her in; now the fetch is refused and nothing of it reaches the store.
{
  pkgs,
  system,
  contractModule,
  greeterModule,
  # The producer's `contract-sign`, so the tree is PUBLISHED exactly as a users repo publishes.
  mkSourceTools,
  contractVersion,
  # The published source's owner (./published.nix), for the fixture repository.
  published,
}:
let
  inherit (pkgs) lib;

  inherit
    (import ./seat-vm.nix {
      inherit
        pkgs
        system
        contractModule
        greeterModule
        ;
    })
    mkSeatVM
    ;

  username = "erin";
  password = "walk-up-pw";
  forgeUrl = "ssh://forge@localhost/srv/private.git";
  marker = "a-secret-only-root-may-read";

  keys = pkgs.runCommand "host-credentials-keys" { nativeBuildInputs = [ pkgs.openssh ]; } ''
    mkdir -p $out
    # The seat's own identity: what root fetches a private source with.
    ssh-keygen -q -t ed25519 -N "" -C root@seat -f $out/root
    # A key the seat trusts to publish for any name.
    ssh-keygen -q -t ed25519 -N "" -C walk-up-signer -f $out/signer
  '';
  pubOf = k: lib.removeSuffix "\n" (builtins.readFile "${keys}/${k}.pub");

  # The private repository, bare, with what a lock needs to name its one commit.
  privateRepo =
    pkgs.runCommand "host-credentials-private-repo"
      {
        nativeBuildInputs = [
          pkgs.git
          pkgs.nix
        ];
      }
      ''
        export HOME=$TMPDIR GIT_AUTHOR_DATE=@1700000000 GIT_COMMITTER_DATE=@1700000000
        git init -q -b main work
        echo ${marker} > work/secret.txt
        git -C work add secret.txt
        git -C work -c user.name=forge -c user.email=forge@example.invalid commit -q -m secret
        mkdir $out
        git clone -q --bare work $out/private.git
        git -C work rev-parse HEAD | tr -d '\n' > $out/rev
        rm -rf work/.git
        nix-hash --type sha256 --sri work | tr -d '\n' > $out/narHash
        nix-hash --type sha256 --base32 work | tr -d '\n' > $out/narHash32
      '';
  rev = builtins.readFile "${privateRepo}/rev";

  # The walk-up's home: one mode, a home that activates to a marker.
  mode = "gui";
  homeFor =
    user:
    pkgs.runCommand "host-credentials-home-${user}" { } ''
      mkdir $out
      cp ${pkgs.writeScript "host-credentials-activate" ''
        #!${pkgs.runtimeShell}
        echo ${mode} > "$HOME/.walk-up-home"
      ''} $out/activate
      cp ${
        pkgs.writeText "contract-manifest.json" (
          builtins.toJSON {
            version = contractVersion;
            username = user;
            inherit mode;
            packages = [ ];
          }
        )
      } $out/contract-manifest.json
    '';
  home = homeFor username;
  flake = pkgs.writeText "flake.nix" ''
    {
      inputs = {
        home = {
          url = "path:${home}";
          flake = false;
        };
        # Nothing reads it: the lock alone is what a fetch of the source's inputs follows.
        secret = {
          url = "git+${forgeUrl}?ref=main";
          flake = false;
        };
      };
      outputs = inputs: {
        contractUsers.${system}.${username}.contractPackages.${mode} = "''${inputs.home}";
      };
    }
  '';
  # The fixture's path lock, plus the private repository locked by rev and NAR hash.
  lock =
    pkgs.runCommand "flake.lock"
      {
        nativeBuildInputs = [ pkgs.jq ];
      }
      ''
        jq --arg url ${forgeUrl} --arg rev ${rev} --arg h "$(cat ${privateRepo}/narHash)" '
          .nodes.secret = {
            flake: false,
            locked: {type: "git", url: $url, ref: "main", rev: $rev, narHash: $h, lastModified: 1700000000, revCount: 1},
            original: {type: "git", url: $url, ref: "main"}
          } | .nodes.root.inputs.secret = "secret"' \
          ${import ./path-lock.nix { inherit pkgs; } { inherit home; }} > $out
      '';
  index = pkgs.writeText "published.json" (
    builtins.toJSON {
      version = contractVersion;
      systems.${system} = {
        modes = [ mode ];
        homes = [ mode ];
        excludedModes = [ ];
        modeParams = { };
      };
    }
  );
  # The walk-up's source, published as a users repo publishes and served bare from the store.
  repo = import ./published-repo.nix { inherit pkgs mkSourceTools published; };
  treeOf =
    {
      user,
      flake,
      lock,
    }:
    pkgs.runCommand "host-credentials-tree-${user}.git"
      {
        nativeBuildInputs = repo.nativeBuildInputs ++ [ pkgs.perl ];
      }
      ''
        ${repo.functions}
        w=$TMPDIR/work
        mkdir -p $w/users/${user}
        cp ${flake} $w/flake.nix
        cp ${lock} $w/flake.lock
        cp ${index} $w/users/${user}/published.json
        hash=$(perl -e 'print crypt($ARGV[0], $ARGV[1])' ${password} '$6$credsalt$')
        printf '{"username":"%s","name":"Erin","email":"erin@example.invalid","hashedPassword":"%s"}\n' \
          ${user} "$hash" > $w/users/${user}/identity.json
        install -m600 ${keys}/signer "$TMPDIR/key"
        repo_publish $w ${user} "$TMPDIR/key"
        repo_serve $w $out
      '';
  tree = treeOf {
    user = username;
    inherit flake lock;
  };

  # A SECOND CREDENTIAL, read at EVALUATION rather than at a lock fetch: the seat's netrc
  # (`/etc/nix/netrc`, Nix's default `netrc-file`) holds a login for an HTTP forge on localhost,
  # whose `/private/` needs it. A second walk-up, fay, locks a PUBLIC tarball there — so `http:` is
  # a scheme the build's restricted evaluation allows — and her home's evaluation fetches the
  # PRIVATE tarball with `fetchTree`, locked by its NAR hash so pure evaluation admits it. The
  # build's posture is added to Nix's configuration, never in place of it, so a walk-up's build
  # must still run with none of the host's credentials: no netrc and no access tokens.
  netrcUser = "fay";
  netrcSecret = "a-secret-only-the-netrc-may-read";
  tarballs =
    pkgs.runCommand "host-credentials-tarballs"
      {
        nativeBuildInputs = [
          pkgs.gnutar
          pkgs.gzip
          pkgs.nix
        ];
      }
      ''
        export HOME=$TMPDIR
        mkdir -p $out/public $out/private work/public work/secret
        echo public > work/public/readme
        echo ${netrcSecret} > work/secret/secret.txt
        tar -C work --sort=name --mtime=@1700000000 --owner=0 --group=0 -czf $out/public/public.tar.gz public
        tar -C work --sort=name --mtime=@1700000000 --owner=0 --group=0 -czf $out/private/secret.tar.gz secret
        nix-hash --type sha256 --sri work/public | tr -d '\n' > $out/public.narHash
        nix-hash --type sha256 --sri work/secret | tr -d '\n' > $out/secret.narHash
        nix-hash --type sha256 --base32 work/secret | tr -d '\n' > $out/secret.narHash32
      '';
  publicUrl = "http://localhost/public/public.tar.gz";
  secretUrl = "http://localhost/private/secret.tar.gz";
  secretNarHash = builtins.readFile "${tarballs}/secret.narHash";
  netrcHome = homeFor netrcUser;
  netrcFlake = pkgs.writeText "flake.nix" ''
    {
      inputs = {
        home = {
          url = "path:${netrcHome}";
          flake = false;
        };
        public = {
          url = "${publicUrl}";
          flake = false;
        };
      };
      outputs = inputs: {
        contractUsers.${system}.${netrcUser}.contractPackages.${mode} =
          builtins.seq
            (builtins.fetchTree { type = "tarball"; url = "${secretUrl}"; narHash = "${secretNarHash}"; }).narHash
            "''${inputs.home}";
      };
    }
  '';
  netrcLock =
    pkgs.runCommand "flake.lock"
      {
        nativeBuildInputs = [ pkgs.jq ];
      }
      ''
        jq --arg url ${publicUrl} --arg h "$(cat ${tarballs}/public.narHash)" '
          .nodes.public = {
            flake: false,
            locked: {type: "tarball", url: $url, narHash: $h},
            original: {type: "tarball", url: $url}
          } | .nodes.root.inputs.public = "public"' \
          ${import ./path-lock.nix { inherit pkgs; } { home = netrcHome; }} > $out
      '';
  netrcTree = treeOf {
    user = netrcUser;
    flake = netrcFlake;
    lock = netrcLock;
  };
  # The bind socket, spoken as the broker speaks it.
  bindClient = pkgs.lib.getExe (import ./bind-client.nix { inherit pkgs; });
in
mkSeatVM {
  name = "contract-greeter-host-credentials";

  seat =
    { config, lib, ... }:
    {
      nix.settings.experimental-features = [
        "nix-command"
        "flakes"
      ];
      nix.settings.substituters = lib.mkForce [ ];
      contract.greeter.tier = "tier1";
      contract.greeter.trustedSigners = [ (pubOf "signer") ];

      # The forge: sshd, and an account whose repository only it can read and whose key is root's.
      services.openssh.enable = true;
      programs.git.enable = true;
      users.users.forge = {
        isNormalUser = true;
        openssh.authorizedKeys.keys = [ (pubOf "root") ];
      };

      # The bind helper's own unit finds no `ssh` on its PATH, which alone stopped this fetch when it
      # was first tried. That is an accident of a unit's PATH, not a guarantee: give it one, as any
      # host may, and the walk-up must still be refused.
      systemd.services."contract-greeter-bind@".path = [ config.programs.ssh.package ];

      # The HTTP forge, and the seat's netrc login for its private half.
      services.nginx = {
        enable = true;
        virtualHosts.localhost.locations = {
          "/public/".alias = "${tarballs}/public/";
          "/private/" = {
            alias = "${tarballs}/private/";
            basicAuth.host = "host-secret";
          };
        };
      };
      environment.systemPackages = [ pkgs.curl ];
      environment.etc."nix/netrc".text = "machine localhost login host password host-secret\n";

      virtualisation.additionalPaths = [
        home
        tree
        privateRepo
        netrcHome
        netrcTree
      ];
    };

  testScript = ''
    machine.start()
    machine.wait_for_unit("multi-user.target")
    machine.wait_for_unit("sshd.service")
    machine.wait_for_unit("contract-greeter-bind.socket")

    # The forge's repository, readable by it alone; root's identity, which the forge authorizes.
    machine.succeed(
        "install -d -o forge -m 700 /srv",
        "cp -r ${privateRepo}/private.git /srv/private.git",
        "chown -R forge /srv/private.git && chmod -R go-rwx /srv/private.git",
        "install -d -m 700 /root/.ssh",
        "install -m 600 ${keys}/root /root/.ssh/id_ed25519",
        "ssh-keyscan -t ed25519 localhost > /root/.ssh/known_hosts 2>/dev/null",
    )
    machine.succeed("ssh -o BatchMode=yes forge@localhost true")

    # Where the repository's content lands in the store, if anyone ever fetches it.
    leaked = machine.succeed(
        "nix-store --print-fixed-path --recursive sha256 $(cat ${privateRepo}/narHash32) source"
    ).strip()
    machine.fail(f"test -e {leaked}")
    # The journal from here on, by cursor: a `--since` time is whole seconds, and root's own login
    # above can fall in the same one.
    machine.succeed("journalctl --sync")
    cursor = machine.succeed("journalctl -n 0 --show-cursor | sed -n 's/^-- cursor: //p'").strip()
    assert cursor, "no journal cursor"

    def refusal(out):
        """What the helper told the broker: a refusal, and nothing about a session."""
        assert "\nrefused " in "\n" + out and "ok " not in out, out

    # The walk-up, asked over the helper's socket as the broker asks it.
    out = machine.execute(
        "runuser -u greeter -- ${bindClient} 'git+file://${tree}' ${username} '${password}'"
    )[1]
    machine.fail(f"test -e {leaked}")
    machine.succeed("journalctl --sync")
    machine.fail(
        f"journalctl -u sshd --after-cursor='{cursor}' --no-pager | grep -q 'Accepted publickey for forge'"
    )
    refusal(out)
    # Why, in the helper's own words — the journal has every line of them.
    machine.succeed(
        f"journalctl -u 'contract-greeter-bind@*' --after-cursor='{cursor}' --no-pager | grep -q 'never fetched over ssh'"
    )
    machine.fail("test -e /home/${username}/.walk-up-home")

    # Root, outside the greeter, reaches the very same lock entry: the fixture is real.
    machine.succeed(
        "nix --extra-experimental-features 'nix-command flakes' --option flake-registry ''' flake prefetch "
        + "'git+${forgeUrl}?ref=main&rev=${rev}'"
    )
    machine.succeed(f"grep -qx ${marker} {leaked}/secret.txt")

    # THE NETRC: a walk-up whose home's evaluation fetches, over a scheme her lock allows, what only
    # the seat's netrc may read. Refused, with nothing of it in the store.
    machine.wait_for_unit("nginx.service")
    machine.fail("curl -sf ${secretUrl} -o /dev/null")
    machine.succeed("curl -sf --netrc-file /etc/nix/netrc ${secretUrl} -o /dev/null")
    netrc_leaked = machine.succeed(
        "nix-store --print-fixed-path --recursive sha256 $(cat ${tarballs}/secret.narHash32) source"
    ).strip()
    machine.fail(f"test -e {netrc_leaked}")
    out = machine.execute(
        "runuser -u greeter -- ${bindClient} 'git+file://${netrcTree}' ${netrcUser} '${password}'"
    )[1]
    machine.fail(f"test -e {netrc_leaked}")
    refusal(out)
    machine.fail("test -e /home/${netrcUser}/.walk-up-home")

    # Root, outside the greeter, fetches the very same tree with the seat's netrc: the fixture is real.
    machine.succeed(
        "nix --extra-experimental-features 'nix-command flakes' eval --raw --expr "
        + "'(builtins.fetchTree { type = \"tarball\"; url = \"${secretUrl}\"; narHash = \"${secretNarHash}\"; }).outPath'"
    )
    machine.succeed(f"grep -qx ${netrcSecret} {netrc_leaked}/secret.txt")
  '';
}
