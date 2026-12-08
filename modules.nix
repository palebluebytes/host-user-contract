# The contract's umbrella modules — one per eval-side. Each is closed over the option fragments and
# registry projections the kit computes, so it names neither `self` nor `inputs` (ADR-0002).
{
  lib,
  realization,
  heldIdentityOptions,
  grantedOptions,
  modeNames,
  floorMode,
}:
{
  # System kit: the host's declarations, the account schema, and the realization.
  #
  # EVERYTHING THE CONTRACT PUTS ON A HOST LIVES UNDER `contract.*` — the declarations an operator
  # writes and the values a bind writes back — and so does the user's own declaration, in its
  # `user.nix`, on the other eval-side (ADR-0026).
  nixosModule =
    { ... }:
    {
      imports = [
        realization
        ./insecure-packages.nix
      ];

      # THE MACHINE CAPABILITY, and the only thing a host says about itself that is not per-user.
      # A fact about the hardware, never a judgement about a person: incapacity, not policy
      # (ADR-0007, ADR-0009).
      #
      # FAIL-CLOSED, and deliberately the opposite default to the producer's home matrix, which
      # subtracts (ADR-0009, ADR-0012). THE FLOOR IS IMPLICIT and unexcludable: `runsWith` filters
      # the registry rather than concatenating this list, so the declaration is a SET.
      options.contract.modes = lib.mkOption {
        type = lib.types.listOf (lib.types.enum modeNames);
        default = [ ];
        example = [ "gui" ];
        description = "Session shapes this machine can run, beyond the floor (`${floorMode}`), which every host runs. A capability of the box, not a policy about anybody: what a given account is allowed to DO is `affordances`, stated per bind.";
      };

      # A bound account, and the whole of it. Written by a bind; an operator never sets it — and
      # the identity is HELD rather than authored (kit.nix's `heldIdentityOptions`), so "written by
      # a bind" is a fact about the option rather than a convention. A second definition of a bound
      # account's identity is an eval error, not a merge.
      #
      # That is load-bearing on THIS surface in a way it is not on the home's. `trustedKeys` is
      # `listOf str`, which merges by CONCATENATION at equal priority (ADR-0005), and `accountPlan`
      # feeds it straight into the account's `authorizedKeys` — so without the posture, a second
      # module naming the same user appends an SSH key to a realized account with no conflict, no
      # error, and nothing to notice.
      #
      # The `mode` is here because the account needs it: a graphical session's input groups ride
      # the mode rather than a grant (ADR-0006), so `accountPlan` cannot derive an account's groups
      # without it. It defaults to the floor, so an account assembled by hand — a fixture, a host
      # with its own binding — is a terminal account rather than an error.
      options.contract.users = lib.mkOption {
        type = lib.types.attrsOf (
          lib.types.submodule {
            options = {
              identity = heldIdentityOptions;
              granted = grantedOptions;
              mode = lib.mkOption {
                type = lib.types.enum modeNames;
                default = floorMode;
                description = "The session shape this account was bound in. Written by a bind; it decides which mode groups the account needs.";
              };
              # The PARAMETERS the user declared for that mode, off its binding index
              # (`modeParams.<mode>`), so a seat-wide fact that depends on them — the requested
              # desktops — derives from the accounts alone, exactly as the display surface derives
              # from `contract.modes`.
              #
              # The BIND's to write and nobody else's: internal, and `unique` — exactly one
              # definition — so a host defining it beside a bind is an eval error rather than a way
              # to speak for a user (ADR-0030). Not `readOnly`: that counts the option default as a
              # definition, so the bind could never write it at all. null means no bind wrote it —
              # an account assembled by hand asks for nothing. The values were typed by the mode
              # registry where the user declared them; this field only carries them.
              modeParams = lib.mkOption {
                type = lib.types.unique {
                  message = "`modeParams` is written by the contract's bind alone; a host cannot speak for a user's mode parameters.";
                } (lib.types.nullOr (lib.types.attrsOf lib.types.raw));
                default = null;
                internal = true;
                description = "The mode parameters the user declared for the mode this account was bound in, or null if no bind wrote it. Written by a bind, never by a host.";
              };
            };
          }
        );
        default = { };
        description = "Per-user identity, grants, bound mode and its parameters, written by a bind.";
      };

      options.contract.exposed = lib.mkEnableOption "an exposed/agent-facing host — a plain fact a host operator records; the contract enforces nothing on it";

      # WHO MAY PUBLISH A HOME HERE, per principal (ADR-0011, ADR-0019). A bound home is the
      # source's newest tree carrying a signature by one of these keys for that user; a source
      # cannot vouch for itself, so the host names the keys. Required for every bound user.
      options.contract.trustedSigners = lib.mkOption {
        type = lib.types.attrsOf (lib.types.listOf lib.types.str);
        default = { };
        example = {
          ada = [ "ssh-ed25519 AAAA… ada publish" ];
        };
        description = "Per user, the SSH public keys whose signature over that user's published directory this host accepts. A followed home is built only from a tree one of them signed.";
      };

      # HOW a home is built from a source — a followed home and a greeter login alike:
      # `<builder> <src> <username> <mode>`, printing a store path with `activate` in it, run with
      # the pinned posture as NIX_CONFIG. Null takes the contract's default: the source's own
      # contractPackage for the mode.
      options.contract.homeBuilder = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = "Builder for followed homes and greeter logins, called as `<builder> <src> <username> <mode>` under the pinned eval posture. Null uses the contract's default, which builds the source's contractPackage for the mode.";
      };

      # The host's half of program scope (ADR-0016): after each FOLLOW the profile is replaced with
      # the INTERSECTION of this list and the followed home's package manifest.
      # An empty list (the default) means no package policy at all — the profile is left as
      # activated. Each name resolves to `pkgs.<name>` from the host's pin, and an unknown name is
      # silently dropped.
      options.contract.packagePolicy.allowedPrograms = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Programs the host allows in user sessions. Each entry resolves to pkgs.<name> from the host's nixpkgs pin. Non-empty enables profile replacement after contractPackage activation.";
      };
    };

  # Home kit: the identity a home is handed. That is the whole of it — the user's VOICE lives one
  # level up, in `users/<u>/user.nix`, which is not a home-manager module (./contract-user.nix,
  # ADR-0010). A home HOLDS its identity — it neither loads it nor authors it — so `git.userName`
  # and friends read `config.contract.identity` instead of each home re-reading identity.json
  # (ADR-0005).
  #
  # UNDER THE PREFIX like every other surface the contract declares (ADR-0026). The reason here is
  # the collision, not the provenance: this is a home-manager module tree, and a BARE top-level
  # `identity` is the one case ADR-0026's "no prefix" alternative names — home-manager declares
  # what it declares upstream, on its own schedule, and a top-level name that arrives there MERGES
  # with the contract's rather than colliding with it.
  #
  # READ-ONLY, which is the mechanism behind "neither authors it". The contract defines this once
  # when it composes the home; a second definition from the user's own modules is an eval error
  # rather than a merge, so ADR-0005's "one loader, one resolution site, one value" holds all the
  # way to its last consumer instead of stopping at the builder. Without it, `mkForce` in any home
  # module wins silently, and `trustedKeys` — `listOf str`, merged by CONCATENATION at equal
  # priority — takes an appended key with no conflict to notice at all (ADR-0005 names both).
  #
  # THE DEFAULTS ARE GONE from the option set, which is forced rather than chosen: the module
  # system counts a declared `default` as a definition, so a defaulted readOnly option can never
  # also be DEFINED (lib/modules.nix — `readOnly` throws on more than one). Every holder is handed
  # a record that is already complete, resolved once by `identityJson.resolveIdentity` (ADR-0005).
  #
  # It stays evaluable by BARE `evalModules` with no home-manager present (ADR-0002).
  homeModule = _: {
    options.contract.identity = heldIdentityOptions;
  };

  # The HOME BASELINE: the standing, uniform-across-users home-manager hygiene every produced home
  # starts from — a PINNED POSTURE, not an opinion set, with no opt-out knob (ADR-0014).
  # `mkContractHome` composes it by default; `homeModules.baseline` exposes it for a consumer
  # building homes by hand. It lives OUTSIDE `homeModules.default` because it sets home-manager
  # options, and the default umbrella must stay evaluable by bare evalModules (ADR-0002).
  #
  # Every line is `lib.mkDefault`, which is what makes the missing knob safe: a user module's PLAIN
  # definition wins per-option (prio 100 < 1000), while the pin still beats an upstream option
  # default (prio 1000 < 1500).
  homeBaselineModule = _: {
    # Self-manage: the home-manager CLI rides the home it manages — the one line with live effect
    # today (home-manager does not enable it by default in a standalone homeManagerConfiguration).
    programs.home-manager.enable = lib.mkDefault true;
    # PIN, and the line that shows what a pin is: upstream's default is already `true` (the
    # option's apply maps "sd-switch" -> true), so this changes nothing today. It holds the
    # restart-on-switch semantics against upstream default churn (ADR-0014).
    systemd.user.startServices = lib.mkDefault "sd-switch";
  };
}
