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
# by PRIVILEGE: the login UI runs as greetd's unprivileged `greeter` user and holds no power; the
# steps that touch the store or the account database run as root in a helper reached over a socket
# only that user can open; and the session is greetd's own, opened through PAM:
#   1. prompt (username; for a walk-up, also flake URL; password) — replaceable UI, ./greeter/ui.nix
#      A DECLARED account (one this seat's config defines) skips to 8: its home is already followed.
#   2. fetch the SOURCE as data, as a follow does        — no user Nix yet    } ./greeter/bind.nix
#   3. authenticate EVAL-FREE (jq users/<u>/identity.json: Tier-1 signature over the member's
#      signed set, held to the seat's walk-up record (ADR-0031), then the      } (the root helper,
#      password) — ./greeter/auth.nix, ./greeter/walk-up.nix                    }
#   4. classify the tier                                   — host policy        }  one instance per
#   4b. SELECT THE MODE: read the member's published index (data) and intersect }  connection on
#       it with what this seat runs — the same selection a declarative bind     }  the bind socket)
#       makes, over the same file                                               }
#   5/6. build the home under the PINNED restricted-eval posture — `contract.homeBuilder`, by
#        default the source's own contractPackage, as a follow builds it
#   7. provision: FULLY realize the account + activate the home — CRUX        — ./greeter/provision.nix
#   8. greetd authenticates through PAM and opens the session; the launcher renders the user's
#      DESKTOP in it                                                          — ./greeter/session.nix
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
  renderNixConfig,
  identityFields,
  published,
  follow,
}:
let
  # The Tier-1 restricted-eval posture, rendered to a NIX_CONFIG body the greeter
  # exports to the host's homeBuilder. Single-sourced from the contract's canonical tier1EvalConfig
  # via the contract's own renderer, so what the greeter applies is exactly what conformance proves.
  tier1NixConfig = renderNixConfig tier1EvalConfig;
in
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
  enrolledGroups = baselineGroups ++ [ markerGroup ];

  # The shipped programs, one per file (the canonical mechanism + the replaceable UI). Each is
  # a writeShellApplication closed over only what it needs; bind orchestrates the rest.
  # A SEAT REMEMBERS ITS WALK-UPS (ADR-0031): per walk-up name, the newest serial this seat accepted
  # and the key that first published it. Root-owned seat state, outside every home, so it outlives
  # the account it describes: freeing a name is the operator's deliberate act.
  walkUpRecords = "/var/lib/contract-greeter/walk-ups";
  walkUpScript = import ./greeter/walk-up.nix { inherit pkgs; };
  authScript = import ./greeter/auth.nix {
    inherit pkgs identityFields;
    inherit (published) identityOf;
    inherit ((follow.mkSourceTools pkgs)) verify;
    walkUp = walkUpScript;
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
  # fetch / build / activate: the very tools a follow runs, bound to the same `contract.homeBuilder`,
  # so a walk-up login and a followed home arrive the same way (ADR-0011).
  homeTools = follow.mkHomeTools pkgs { inherit (config.contract) homeBuilder; };
  provisionScript = import ./greeter/provision.nix {
    inherit
      pkgs
      lib
      accountPlanEval
      greeterGrantsFile
      seatGroupsFile
      markerGroup
      ;
    activateHome = homeTools.activate;
  };
  sessionScript = import ./greeter/session.nix {
    inherit pkgs lib;
    inherit (cfg) desktops defaultDesktop;
  };
  bindScript = import ./greeter/bind.nix {
    inherit
      pkgs
      lib
      tier1NixConfig
      authScript
      provisionScript
      signersFile
      walkUpRecords
      ;
    inherit homeTools;
    walkUp = walkUpScript;
    inherit (published) identityOf publishedIndexOf;
    inherit (cfg) tier;
    modeSelectScript = modeSelectEval;
    indexReader = published.mkIndexReader pkgs;
    # The seat's own system, so the mode selection reads this user's published index under the
    # right key. Read off the host's `pkgs`, exactly as a declarative bind reads it — the two paths
    # must agree about which system's index they are reading.
    system = pkgs.stdenv.hostPlatform.system;
  };
  # The root helper's socket: one bind instance per connection, reachable by the greeter user alone.
  bindSocket = "/run/contract-greeter/bind.sock";
  # One connection's helper, as the socket hands it over: everything the bind says goes back to the
  # UI (which shows it) AND to the journal (where an operator reads it).
  bindServe = pkgs.writeShellApplication {
    name = "contract-greeter-bind-serve";
    runtimeInputs = [
      bindScript
      pkgs.coreutils
    ];
    text = ''
      contract-greeter-bind 2>&1 | tee >(cat >&2)
    '';
  };

  # What the UI needs to know about this seat, frozen to store JSON: the accounts its own config
  # declares (each with the desktop its bound mode asks for, empty when none), the session launcher,
  # and the helper's socket. A declared account logs in with its password and nothing else; the
  # seat already follows its home. The desktop is the account's `requestedDesktop`, the one reader
  # that may ask whether a bind wrote `modeParams` at all: reading `modeParams` itself would throw
  # on an account no bind wrote (modules.nix).
  seatFile = pkgs.writeText "contract-greeter-seat.json" (
    builtins.toJSON {
      declared = lib.mapAttrs (
        u: _:
        let
          requested = config.contract.users.${u}.requestedDesktop or null;
        in
        if requested == null then "" else requested
      ) (lib.filterAttrs (_: u: u.isNormalUser) config.users.users);
      session = lib.getExe sessionScript;
      inherit bindSocket;
    }
  );
  uiScript = import ./greeter/ui.nix { inherit pkgs seatFile; };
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
        signed set (their `users/<u>/` directory plus the root `flake.nix` and `flake.lock`) marks
        that member published and semi-trusted, whatever their name — the walk-up case. Keys pinned
        for one principal belong in `contract.trustedSigners.<user>`, which this seat also honours —
        and which govern that name alone: a key listed here does not reach a name the host pins.
        For any other name, the seat remembers which of these keys first published it and refuses
        the others for it, until the seat's operator removes the name's walk-up record under
        `/var/lib/contract-greeter/walk-ups/` (ADR-0031).
        This is the host's trust BINDING and the SOLE Tier-1 authority — with neither set, no repo
        is Tier-1 on this seat, and a repo cannot vouch for its own tier. Distinct from the user's
        `identity.json.trustedKeys`, which are SSH LOGIN keys.
      '';
    };

    desktops = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            command = lib.mkOption {
              type = lib.types.str;
              description = "The self-contained command that launches this desktop's session (its `wayland-sessions`/`xsessions` Exec). The SEAT owns the session type: if the desktop needs `XDG_SESSION_TYPE` or other session env, the command sets it itself — the contract does not know wayland vs x11.";
            };
          };
        }
      );
      default = { };
      example = lib.literalExpression ''
        {
          gnome.command = "''${pkgs.gnome-session}/bin/gnome-session";
          plasma.command = "''${pkgs.kdePackages.plasma-workspace}/bin/startplasma-wayland";
        }
      '';
      description = ''
        Host BINDING: the desktops this seat offers, keyed by the free-form name a user asks for
        via `contract.gui.desktop` in their `user.nix`. The contract ships no desktop; the seat enables its DEs and
        binds each one's session-entry command here, exactly as a display manager launches them. A
        requested name this seat does not offer degrades to `defaultDesktop`.
      '';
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
    # greetd runs the login UI as its own unprivileged `greeter` user, and opens every session
    # itself, through PAM. The default_session command is mkDefault so a host can substitute its own
    # UI (the replaceable half), which must keep the split: ask the helper, then ask greetd.
    services.greetd = {
      enable = true;
      useTextGreeter = true;
      settings.default_session.command = lib.mkDefault (lib.getExe uiScript);
    };

    # The privileged half of a walk-up login: root, one instance per connection, on a socket only
    # the greeter user can reach. The password crosses it, so it is never wider than that.
    systemd.sockets.contract-greeter-bind = {
      description = "The contract greeter's bind helper";
      wantedBy = [ "sockets.target" ];
      listenStreams = [ bindSocket ];
      socketConfig = {
        Accept = true;
        SocketUser = "root";
        SocketGroup = config.users.users.${config.services.greetd.settings.default_session.user}.group;
        SocketMode = "0660";
        DirectoryMode = "0755";
      };
    };
    systemd.services."contract-greeter-bind@" = {
      description = "Bind a walk-up account for the contract greeter";
      serviceConfig = {
        ExecStart = lib.getExe bindServe;
        StandardInput = "socket";
        StandardOutput = "socket";
        StandardError = "journal";
        # The walk-up records' home (ADR-0031), root's alone; systemd never removes it.
        StateDirectory = "contract-greeter";
        StateDirectoryMode = "0700";
      };
    };

    # The greeter-seat baseline: the groups this seat's session shapes need + a `greeter-users`
    # marker group, pre-realized once, declaratively, so `provision` only ENROLLS each runtime
    # account into them — no per-login rebuild. Declared empty so a host's own display binding
    # (which may set a gid) merges cleanly.
    users.groups = lib.genAttrs enrolledGroups (_: { });

    # The bind/auth/provision/session scripts are on PATH so the helpers (and a host's own greeter
    # UI) can call them; provision is the privileged crux greetd invokes pre-session.
    environment.systemPackages = [
      uiScript
      bindScript
      authScript
      walkUpScript
      provisionScript
      sessionScript
      accountPlanEval
      modeSelectEval
    ];
  };
}
