# nixosModules.greeter — the contract's REFERENCE runtime greeter, and the NORTH STAR path.
#
# Any seat host running this takes a flake URL, a username and a password, and transparently
# enables that user — with a graphical session by default on any seat that declared it has a
# display. Nothing about the USER is declared in advance on either side: they are a stranger to
# this machine until they type their URL.
#
# This is the "reference & replaceable program" half (ADR-0017): the greetd integration, the
# eval-free auth flow, mode selection, and the privileged runtime-provisioning helper. Opt-in
# (`contract.greeter.enable`) — a headless host simply never enables it, which is incapacity, not a
# ban. It is the ONE place the contract ships scripts that reference real packages, and that does
# NOT break the package-free invariant: those packages come from the HOST's `pkgs` at module-eval
# time, so the contract FLAKE still inputs only nixpkgs `lib` (ADR-0002). A host may swap this
# module for its own program as long as it honours ADR-0017's three conformance conditions.
#
# The flow ("data before code" — authenticate on inert data before running any Nix) is one
# program per step, each in ./greeter/ so this module stays a thin schema + wiring layer. It is split
# by PRIVILEGE: the broker and the host's front end run as greetd's unprivileged `greeter` user and
# hold no power; the steps that touch the store or the account database run as root in a helper
# reached over a socket only that user can open; and the session is greetd's own, opened through PAM:
#   1. the FRONT END asks the username — any greetd front end, agreety by default (ADR-0032) — and
#      the BROKER between it and greetd asks a walk-up the flake URL and password — ./greeter/broker.nix
#   2. resolve the member's PUBLISHED REVISION, as a follow does — no user Nix } ./greeter/bind.nix
#   3. SELECT THE MODE: read the member's published index (data) and intersect  } (the root helper,
#      it with what this seat runs — the same selection a declarative bind      }  one instance per
#      makes, over the same file, once its signature verifies                  }  connection on
#   then the HOME-ARRIVAL ROUTE (../follow.nix), the program a follow runs:     }  the bind socket)
#   4. verify the Tier-1 signature over the member's published revision, and hold the name to
#      the seat's walk-up record (ADR-0031): no older serial, no other first-use key
#   5. its gate ADMITS: authenticate EVAL-FREE (jq users/<u>/identity.json + crypt) — ./greeter/auth.nix
#   6. build the home under the tier's PINNED restricted-eval posture — `contract.homeBuilder`, by
#      default the source's own contractPackage — and root it against garbage collection
#   7. its gate PROVISIONS: FULLY realize the account — CRUX — ./greeter/provision.nix; then the
#      route activates the home, applies program scope (ADR-0016) and records provenance
#   8. greetd authenticates through PAM and opens the session; the launcher renders the user's
#      DESKTOP in it                                                          — ./greeter/session.nix
#   A DECLARED account (one this seat's config defines) skips 2–7: its home is already followed. If
#   it has none here yet, the broker waits for that follow once greetd has let the person in, with a
#   limit — ./greeter/first_home.py, a second root helper.
#
# Runtime grant effects are a STANDING greeter-seat baseline, not a per-login rebuild (ADR-0018):
# this module declares the safe set's group memberships + a `greeter-users` marker group, and
# `provision` enrolls the account into them. `provision` is the runtime, shell-side equivalent of
# `realization.nix`, so a greeter user realizes IDENTICALLY to a build-time one — modulo the
# `greeter-users` marker, which is seat infrastructure rather than part of the portable account
# (ADR-0020).
{
  lib,
  modeRegistry,
  greeterAffordances,
  runsWith,
  tier1EvalConfig,
  identityFields,
  published,
  follow,
}:
{
  config,
  pkgs,
  ...
}:
let
  cfg = config.contract.greeter;

  # WHAT THIS SEAT RUNS, and it is a property of the MACHINE rather than of the contract. It used
  # to be `runsFor safeSet` — a constant, identical on every host, which meant a greeter-enabled
  # box with no display still claimed to run a graphical session and would select a graphical home
  # for a walk-up user. Reading the machine's own declaration fixes that at the root.
  runs = runsWith config.contract.modes;

  # The group memberships a seat's sessions need — the standing greeter-seat baseline this module
  # pre-realizes and `provision` enrolls each account into. Derived from the MODES this machine
  # runs, because that is where session groups live: a graphical session needs its input devices
  # by virtue of being graphical. `accountPlan` (which `provision` evaluates) folds the selected
  # mode's groups into the record for each user; `enrolledGroups` re-adds the whole seat's set
  # alongside the `greeter-users` MARKER — the one group beyond the portable account (a build-time
  # user never gets it), which is why the marker lives here on the seat side rather than inside the
  # seat-agnostic accountPlan.
  baselineGroups = lib.unique (lib.concatMap (m: modeRegistry.${m}.groups or [ ]) runs);
  markerGroup = "greeter-users";
  # Where the seat keeps its walk-up records, one directory per name (ADR-0031).
  walkUpRecords = "/var/lib/contract-greeter/walk-ups";
  enrolledGroups = baselineGroups ++ [ markerGroup ];

  # The shipped programs, one per file (the canonical mechanism + the broker), each closed over
  # only what it needs: the mechanism's are shell programs (writeShellApplication), the broker and
  # the bind socket's server Python ones (./greeter/broker.nix); bind orchestrates the rest.
  authScript = import ./greeter/auth.nix {
    inherit pkgs identityFields;
    inherit (published) identityOf;
  };

  # WHO MAY PUBLISH what this seat lets in (ADR-0019), as an allowed-signers file. Two sources, one
  # file: the keys the host pins PER PRINCIPAL (`contract.trustedSigners.<user>`, the same pins a
  # follow verifies against), and the greeter's own `trustedSigners`, which may publish for ANY
  # name — the walk-up case, where the seat cannot know its users in advance.
  signerLines =
    lib.concatLists (lib.mapAttrsToList follow.signerLinesFor config.contract.trustedSigners)
    ++ follow.signerLinesFor "*" cfg.trustedSigners;
  signersFile =
    if signerLines == [ ] then
      "/var/empty/contract-greeter-signers"
    else
      pkgs.writeText "contract-greeter-allowed-signers" (lib.concatStringsSep "\n" signerLines + "\n");

  # The account-plan evaluator: the tool `provision` execs to compute the
  # account record from the ONE shared `accountPlan`, instead of re-spelling the fold in jq. Built
  # here (it needs `pkgs`, which the pure kit lacks) exactly as auth/provision/session are.
  accountPlanEval = import ./greeter/account-plan-eval.nix { inherit pkgs; };
  # The mode-selection evaluator: the contract's own `selectModeOver`, executed at login so the
  # greeter and a declarative bind cannot come to different answers. Built here (it needs `pkgs`)
  # exactly as the account-plan evaluator is, and for exactly the same reason — a rule with two
  # spellings is a rule with two behaviours.
  modeSelectEval = import ./greeter/mode-select-eval.nix {
    inherit pkgs;
    system = pkgs.stdenv.hostPlatform.system;
    # The seat's run set, frozen to store JSON. It can no longer be read out of the contract
    # source — it is a fact about THIS machine — so it joins the two files below as a build-time
    # fact the login-time tools read. That also makes it auditable: `cat` this path and you know
    # what the box will offer a stranger.
    inherit runsFile;
  };
  # What a greeter affords (the empty safe set), the seat's run set, and the seat's enrolled
  # groups, all frozen to store JSON the login-time tools read. `provision` passes the grant to the
  # account-plan evaluator and unions the record's groups with `seatGroupsFile` (the baseline ∪ the
  # `greeter-users` marker) before enrolling.
  greeterGrantsFile = pkgs.writeText "greeter-grants.json" (builtins.toJSON greeterAffordances);
  runsFile = pkgs.writeText "greeter-runs.json" (builtins.toJSON runs);
  seatGroupsFile = pkgs.writeText "greeter-seat-groups.json" (builtins.toJSON enrolledGroups);
  # THE HOME-ARRIVAL ROUTE a follow runs, bound to the same `contract.homeBuilder` and the same
  # program-scope policy, so a walk-up login and a followed home arrive the same way (ADR-0011,
  # ADR-0016). Its state for a walk-up name is the seat's walk-up record (ADR-0031), kept in the
  # greeter's own directory rather than beside the follows this host may also run.
  homeArrival = follow.mkHomeArrival pkgs {
    inherit (config.contract) homeBuilder;
    inherit (config.contract.packagePolicy) allowedPrograms;
    logName = "contract-greeter";
    stateDir = walkUpRecords;
  };
  provisionScript = import ./greeter/provision.nix {
    inherit
      pkgs
      lib
      accountPlanEval
      greeterGrantsFile
      seatGroupsFile
      markerGroup
      ;
  };
  # What the seat adds to the route for a walk-up: authentication, then provisioning.
  gateScript = import ./greeter/gate.nix {
    inherit
      pkgs
      lib
      authScript
      provisionScript
      markerGroup
      ;
    inherit (published) identityOf;
  };
  sessionScript = import ./greeter/session.nix {
    inherit pkgs lib;
    inherit (cfg) desktops defaultDesktop;
  };
  bindScript = import ./greeter/bind.nix {
    inherit
      pkgs
      lib
      gateScript
      homeArrival
      signersFile
      ;
    inherit (published) publishedIndexOf;
    inherit (follow) fetchFailed fetchPause;
    inherit (cfg) tier;
    modeSelectScript = modeSelectEval;
    indexReader = published.mkIndexReader pkgs;
    # The seat's own system, so the mode selection reads this user's published index under the
    # right key. Read off the host's `pkgs`, exactly as a declarative bind reads it — the two paths
    # must agree about which system's index they are reading.
    system = pkgs.stdenv.hostPlatform.system;
  };
  # The root helpers' sockets: one instance per connection, reachable by the greeter user alone.
  bindSocket = "/run/contract-greeter/bind.sock";
  firstHomeSocket = "/run/contract-greeter/first-home.sock";
  # A socket only greetd's greeter user can reach, and the root helper behind it.
  helperSocket = description: path: {
    inherit description;
    wantedBy = [ "sockets.target" ];
    listenStreams = [ path ];
    socketConfig = {
      Accept = true;
      SocketUser = "root";
      SocketGroup = config.users.users.${config.services.greetd.settings.default_session.user}.group;
      SocketMode = "0660";
      DirectoryMode = "0755";
    };
  };
  helperService = description: program: {
    inherit description;
    serviceConfig = {
      ExecStart = lib.getExe program;
      StandardInput = "socket";
      StandardOutput = "journal";
      StandardError = "journal";
    };
  };

  # The session list's MARKER command and its first entry, spelled here alone: the session list,
  # the default front end and the broker (through the seat file) all read them from these.
  marker = "contract-desktop";
  defaultEntry = "Default";
  # A desktop's name is one word of a marker command, which a front end hands back and greetd
  # re-parses with `sh`: a plain word, so it comes back as it went out — and never the Default
  # entry's, which means the published desktop.
  desktopName =
    lib.types.addCheck (lib.types.strMatching "[A-Za-z0-9][A-Za-z0-9._-]*") (n: n != defaultEntry)
    // {
      description = "a plain word (letters, digits, `.`, `_` and `-`, starting with a letter or digit) other than `${defaultEntry}`";
    };
  # The desktops' names, each read through the option that checks it.
  desktopNames = map (d: d.name) (lib.attrValues cfg.desktops);

  # THE SESSION LIST the front end sees (ADR-0032): a Default entry — the user's published desktop
  # — then one per desktop this seat offers, each running the marker `contract-desktop <name>`,
  # never the desktop's real command. The broker reads the name off the marker; the real command
  # only ever comes from the seat. The broker puts this first in the front end's XDG_DATA_DIRS and
  # leaves every other session list out of it, so a desktop package's own session file does not
  # show up beside it.
  sessionEntry = file: name: comment: ''
    mkdir -p $out/share/wayland-sessions
    cat > $out/share/wayland-sessions/${file}.desktop <<'EOF'
    [Desktop Entry]
    Type=Application
    Name=${name}
    Comment=${comment}
    Exec=${marker} ${name}
    EOF
  '';
  sessions = pkgs.runCommand "contract-greeter-sessions" { } (
    sessionEntry "00-default" defaultEntry "The desktop you publish"
    + lib.concatMapStrings (
      name: sessionEntry "desktop-${name}" name "The ${name} desktop"
    ) desktopNames
  );

  # What the broker needs to know about this seat, frozen to store JSON: the accounts its own
  # config declares (each with the desktop its bound mode asks for, empty when none), the desktops
  # it offers, the session launcher, the helper's socket, the front end, and the session list with
  # its marker spelling; what the person reads for each stage the bind helper reports, and how often
  # within one. A declared account's login is greetd's alone; the seat already follows its home. The
  # desktop is the account's `requestedDesktop`, the one reader that may ask whether a bind wrote
  # `modeParams` at all: reading `modeParams` itself would throw on an account no bind wrote
  # (modules.nix). And `firstHome`: the declared accounts whose homes this seat follows, and what the
  # wait for the first one needs — where the follow says how it goes, and the words for that.
  seatFile = pkgs.writeText "contract-greeter-seat.json" (
    builtins.toJSON {
      declared = lib.mapAttrs (
        u: _:
        let
          requested = config.contract.users.${u}.requestedDesktop or null;
        in
        if requested == null then "" else requested
      ) (lib.filterAttrs (_: u: u.isNormalUser) config.users.users);
      desktops = desktopNames;
      inherit marker defaultEntry;
      inherit (bindScript) stages;
      session = lib.getExe sessionScript;
      inherit bindSocket;
      inherit (cfg) frontEnd progressInterval;
      sessions = "${sessions}/share";
      firstHome = follow.firstHome // {
        socket = firstHomeSocket;
        accounts = follow.followedOf config;
        limit = cfg.firstHomeLimit;
        without = "couldn't get your home, starting without it";
      };
    }
  );
  # The broker greetd runs, and the servers of its two sockets (one instance per connection).
  inherit (import ./greeter/broker.nix { inherit pkgs seatFile bindScript; })
    broker
    bindServe
    firstHome
    ;
in
{
  # The builder moved to `contract.homeBuilder`, shared with following: a walk-up login and a
  # followed home are built by the same binding, by default the source's own contractPackage.
  imports = [
    (lib.mkRenamedOptionModule [ "contract" "greeter" "homeBuilder" ] [ "contract" "homeBuilder" ])
  ];

  options.contract.greeter = {
    enable = lib.mkEnableOption ''
      the contract's reference runtime greeter (greetd + the eval-free
      bind→select→build→provision flow). A seat host enables it; a headless host simply does not
      (incapacity, not a ban). The contract evaluates with this module present but unbound'';

    tier = lib.mkOption {
      type = lib.types.enum [
        "tier1"
        "tier2"
      ];
      default = "tier1";
      description = ''
        The trust tier this seat binds at (host POLICY). `tier1` (semi-trusted, own identities):
        the repo must be signed by a host-trusted key, the home is persisted, and eval runs under
        the contract-pinned restricted-eval posture (`tier1EvalConfig`) to guard accidents and stop
        the repo widening its own eval — built now. `tier2` (untrusted, anyone): ephemeral home,
        hardened eval — designed-for but DEFERRED, so the provisioning helper refuses it today.
      '';
    };

    tier1EvalConfig = lib.mkOption {
      type = lib.types.attrsOf (lib.types.either lib.types.bool lib.types.str);
      readOnly = true;
      default = tier1EvalConfig;
      description = ''
        Read-only introspection of the Tier-1 restricted-eval posture: the canonical Nix settings
        the greeter hands the builder as NIX_CONFIG when it builds a host-signed home. Fixed
        to the contract's `tier1EvalConfig` — `accept-flake-config = false` (the repo cannot widen
        its own eval), `restrict-eval`, no IFD, and a sandboxed build — plus `allowed-uris` for the
        schemes the source's own lock uses. A host may add restrictions in its `contract.homeBuilder`,
        never remove these.
      '';
    };

    trustedSigners = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Tier-1 allowed signers for ANY principal: SSH public keys whose signature over a member's
        published revision (the commit named in their directory on main, and the content hash of its
        whole tree) marks that member published and semi-trusted, whatever their name — the walk-up case. Keys pinned
        for one principal belong in `contract.trustedSigners.<user>`, which this seat also honours —
        and which govern that name alone: a key listed here does not reach a name the host pins.
        For any other name, the seat remembers which of these keys first published it and refuses
        the others for it, until the seat's operator removes the name's walk-up record,
        `/var/lib/contract-greeter/walk-ups/<user>/` (ADR-0031).
        This is the host's trust BINDING and the SOLE Tier-1 authority — with neither set, no repo
        is Tier-1 on this seat, and a repo cannot vouch for its own tier. Distinct from the user's
        `identity.json.trustedKeys`, which are SSH LOGIN keys.
      '';
    };

    desktops = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule (
          { name, ... }:
          {
            options = {
              name = lib.mkOption {
                type = desktopName;
                default = name;
                readOnly = true;
                description = "The desktop's name, as the session list offers it and a user asks for it: its attribute name, checked to be a plain word.";
              };
              command = lib.mkOption {
                type = lib.types.str;
                description = "The self-contained command that launches this desktop's session (its `wayland-sessions`/`xsessions` Exec). The SEAT owns the session type: if the desktop needs `XDG_SESSION_TYPE` or other session env, the command sets it itself — the contract does not know wayland vs x11.";
              };
            };
          }
        )
      );
      default = { };
      example = lib.literalExpression ''
        {
          gnome.command = "''${pkgs.gnome-session}/bin/gnome-session";
          plasma.command = "''${pkgs.kdePackages.plasma-workspace}/bin/startplasma-wayland";
        }
      '';
      description = ''
        Host BINDING: the desktops this seat offers, keyed by the name a user asks for via
        `contract.gui.desktop` in their `user.nix` — a plain word (letters, digits, `.`, `_` and
        `-`), and never `${defaultEntry}`, the session list's entry for the published desktop. The contract ships no desktop; the seat enables its DEs and
        binds each one's session-entry command here, exactly as a display manager launches them. A
        requested name this seat does not offer degrades to `defaultDesktop`.
      '';
    };

    frontEnd = lib.mkOption {
      type = lib.types.str;
      default = "${pkgs.greetd}/bin/agreety --cmd '${marker} ${defaultEntry}'";
      defaultText = lib.literalExpression ''"''${pkgs.greetd}/bin/agreety --cmd 'contract-desktop Default'"'';
      example = lib.literalExpression ''"''${pkgs.greetd}/bin/agreety --cmd 'contract-desktop Default'"'';
      description = ''
        The FRONT END: the command, run by `sh`, of any program that speaks greetd's protocol —
        agreety, tuigreet, ReGreet, gtkgreet (ADR-0032). greetd runs the contract's broker, and the
        broker runs this with `GREETD_SOCK` pointing at itself, so the front end cannot tell it is not
        talking to greetd. It runs as greetd's unprivileged `greeter` user. The default is agreety,
        the text greeter in greetd's own package.

        Its session list is the seat's: the front end starts with an `XDG_DATA_DIRS` under which it
        finds a Default entry (the user's published desktop) and one entry per `desktops` name, each
        running the marker `contract-desktop <name>`. A front end that asks for a session by command
        (agreety's `--cmd`, its `!command`) names one the same way; any command that is not a marker
        starts the published desktop, and never runs.
      '';
    };

    progressInterval = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.positive;
      default = 4;
      description = ''
        How often, in seconds, a person waiting on a stage of their login (a download, a build) is
        told how far along it is: a walk-up, or a declared account whose first home is on its way.
        Each update is one more greetd `info` message, a line such as
        `building your home [#########-----------] 46% 12/26 built, 2m10s so far`. The default suits
        agreety, which prints each on a line of its own, and ReGreet, which hides a message after 5
        seconds and so needs the next one sooner.

        `null` sends one line as each stage begins and nothing within it. Set it with a front end
        that does not take a stream of messages: tuigreet, which appends each and crashes once they
        outgrow the screen, and gtkgreet, which wants a click for every one.
      '';
    };

    # Not for a host to set: a wait nobody can cancel at most front ends must end, and what comes
    # after it is a session, so there is nothing to tune. The suite shortens it.
    firstHomeLimit = lib.mkOption {
      type = lib.types.ints.positive;
      default = 600;
      internal = true;
      description = "How long, in seconds, a declared account's login waits for its first home before the session starts without one (ADR-0032).";
    };

    defaultDesktop = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "The `desktops` name to launch when the user asks for none, or asks for one this seat does not offer.";
    };

    affordances = lib.mkOption {
      type = lib.types.attrsOf lib.types.bool;
      readOnly = true;
      default = greeterAffordances;
      description = ''
        Read-only introspection of what this seat confers on a walk-up user — the contract's
        `greeterAffordances`, which is the SAFE SET and is currently EMPTY. There is no operator in
        the loop at a greeter, so a stranger receives every runtime-eligible feature and nothing
        more; every feature in the registry carries privileged groups, so that is nothing at all.
        A stranger gets a SESSION, not powers.
      '';
    };

    runs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      readOnly = true;
      default = runs;
      description = ''
        Read-only introspection of the MODES this seat runs — the floor plus whatever
        `contract.modes` declares, through the same derivation a declarative bind uses, so the two
        paths cannot come to different answers about what this machine can run. The bind
        orchestrator selects a login's mode over this set intersected with what the user publishes.

        This is what makes "gui by default" true for a stranger with a flake URL: a seat with a
        display declares it once, runs the gui mode for everybody, and the mode carries its own
        input groups. Nothing is granted to make that happen — and a seat WITHOUT a display no
        longer claims otherwise.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # greetd runs the BROKER as its own unprivileged `greeter` user, and opens every session itself,
    # through PAM; the broker runs the front end (ADR-0032). The contract sets nothing else of
    # greetd's — no [terminal], source_profile or initial_session, and no auto-login: those are the
    # host's. The command is mkDefault, so a host can set its own, and with it bypass the broker,
    # its walk-ups and its desktop markers. agreety is a text greeter on the console, so greetd
    # hands the default session its VT as stdio.
    services.greetd = {
      enable = true;
      useTextGreeter = true;
      settings.default_session.command = lib.mkDefault (lib.getExe broker);
    };

    # The privileged half of a walk-up login: root, one instance per connection, on a socket only
    # the greeter user can reach. The password crosses it, so it is never wider than that.
    systemd.sockets.contract-greeter-bind = helperSocket "The contract greeter's bind helper" bindSocket;
    systemd.services."contract-greeter-bind@" =
      helperService "Bind a walk-up account for the contract greeter" bindServe;
    # …and what a declared account's first home is waited for through: it starts that account's follow
    # and reads how it goes, and nothing else, so it is given nothing else.
    systemd.sockets.contract-greeter-first-home = helperSocket "The contract greeter's wait for a first home" firstHomeSocket;
    systemd.services."contract-greeter-first-home@" =
      lib.recursiveUpdate (helperService "Wait for a declared account's first home" firstHome)
        {
          serviceConfig = {
            ProtectSystem = "strict";
            ProtectHome = "read-only";
            # The log it reads is emptied as it grows (./greeter/nix_log.py).
            ReadWritePaths = "-${follow.firstHome.stateDir}";
            PrivateTmp = true;
            PrivateNetwork = true;
            NoNewPrivileges = true;
          };
        };

    # The greeter-seat baseline: the groups this seat's session shapes need + a `greeter-users`
    # marker group, pre-realized once, declaratively, so `provision` only ENROLLS each runtime
    # account into them — no per-login rebuild. Declared empty so a host's own display binding
    # (which may set a gid) merges cleanly.
    users.groups = lib.genAttrs enrolledGroups (_: { });

    # The bind/auth/provision/session scripts are on PATH so an operator can drive the helpers by
    # hand; provision is the privileged crux the bind helper invokes before the session.
    environment.systemPackages = [
      broker
      bindScript
      authScript
      gateScript
      provisionScript
      sessionScript
      accountPlanEval
      modeSelectEval
    ];
  };
}
