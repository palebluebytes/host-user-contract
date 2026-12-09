# Conformance domain: the Tier-1 eval posture as the thing that ENFORCES itself (../posture.nix).
# Two execution proofs over the posture's own shell, the same shell the build step and the
# producer's IFD check run:
#
#   - the lock-scheme allow-list, table-driven: for each kind of input a source's own `flake.lock`
#     may lock, exactly the `allowed-uris` entries its restricted evaluation needs — no more.
#   - the tier dispatch: a tier's settings alone (`posture_settings`), and tier1 yields the
#     rendered posture plus that allow-list; tier2 is refused
#     by name, an unknown tier is refused, and a source locking inputs on the host's own
#     filesystem is refused before any posture is handed out.
#
# …and one over the build step itself: `contract-build-home` takes a TIER, not a posture string,
# and refuses tier2 through the posture before anything is fetched or built.
{
  lib,
  pkgs,
  posture,
  mkHomeTools,
  mkProofPrelude,
}:
let
  # One lock per row: the `locked` attrs of a single non-root input, and the allow-list that lock
  # must yield. Expected values are written out by hand, from what `allowed-uris` matches (a whole
  # scheme, or a prefix up to a `/`), never recomputed the way the script computes them.
  schemeTable = [
    {
      name = "github";
      locked = {
        type = "github";
        owner = "o";
        repo = "r";
        rev = "0000000000000000000000000000000000000000";
      };
      want = "github:";
    }
    {
      name = "gitlab";
      locked = {
        type = "gitlab";
        owner = "o";
        repo = "r";
        rev = "0000000000000000000000000000000000000000";
      };
      want = "gitlab:";
    }
    {
      name = "git over https";
      locked = {
        type = "git";
        url = "https://example.invalid/r.git";
        rev = "0000000000000000000000000000000000000000";
      };
      want = "git+https:";
    }
    {
      name = "git over ssh";
      locked = {
        type = "git";
        url = "ssh://git@example.invalid/r.git";
        rev = "0000000000000000000000000000000000000000";
      };
      want = "git+ssh:";
    }
    {
      name = "path";
      locked = {
        type = "path";
        path = "/nix/store/00000000000000000000000000000000-src";
      };
      want = "path:";
    }
    {
      name = "tarball";
      locked = {
        type = "tarball";
        url = "https://example.invalid/r.tar.gz";
      };
      want = "https: tarball+https:";
    }
    {
      name = "file";
      locked = {
        type = "file";
        url = "https://example.invalid/blob";
      };
      want = "file+https: https:";
    }
    {
      # A type with no scheme of its own to allow (an unlocked registry name never reaches here,
      # but a lock may carry one) contributes nothing rather than a guess.
      name = "an unknown type";
      locked = {
        type = "indirect";
        id = "nixpkgs";
      };
      want = "";
    }
  ];

  lockWith =
    inputs:
    builtins.toJSON {
      nodes = {
        root.inputs = lib.listToAttrs (
          lib.imap0 (i: _: lib.nameValuePair "i${toString i}" "i${toString i}") inputs
        );
      }
      // lib.listToAttrs (
        lib.imap0 (i: locked: lib.nameValuePair "i${toString i}" { inherit locked; }) inputs
      );
      root = "root";
      version = 7;
    };

  # Every row together: the union, each scheme once, in order.
  allTogether = {
    name = "all of them in one lock";
    lock = lockWith (map (r: r.locked) schemeTable);
    want = "file+https: git+https: git+ssh: github: gitlab: https: path: tarball+https:";
  };

  rows =
    map (r: {
      inherit (r) name want;
      lock = lockWith [ r.locked ];
    }) schemeTable
    ++ [ allTogether ];

  lockSchemesProof =
    pkgs.runCommand "contract-posture-lock-schemes" { nativeBuildInputs = [ pkgs.jq ]; }
      (
        mkProofPrelude "posture-lock-schemes"
        + ''
          ${posture.shellFunctions}
        ''
        + lib.concatMapStrings (r: ''
          src=$(mktemp -d)
          install -m644 ${builtins.toFile "flake.lock" r.lock} "$src/flake.lock"
          got=$(lock_schemes "$src")
          [ "$got" = ${lib.escapeShellArg r.want} ] \
            || fail ${lib.escapeShellArg r.name}": allowed $got, want ${r.want}"
        '') rows
        + ''
          touch $out
        ''
      );

  rendered = posture.renderNixConfig posture.tier1EvalConfig;
  githubLock = builtins.toFile "flake.lock" (lockWith [ (lib.head schemeTable).locked ]);
  onHostLock = builtins.toFile "flake.lock" (lockWith [
    {
      type = "path";
      path = "/home/someone/src";
    }
  ]);
  renderedFile = builtins.toFile "tier1.conf" rendered;

  tierDispatchProof =
    pkgs.runCommand "contract-posture-tier-dispatch" { nativeBuildInputs = [ pkgs.jq ]; }
      (
        mkProofPrelude "posture-tier-dispatch"
        + ''
          ${posture.shellFunctions}
          src=$(mktemp -d)
          install -m644 ${githubLock} "$src/flake.lock"

          # The settings alone, which a caller hashes into its terms without a source in hand:
          # tier1's are the rendered posture, verbatim; a tier with none is refused, by name.
          settings=$(posture_settings tier1) || fail "tier1's settings were refused"
          [ "$settings" = "$(cat ${renderedFile})" ] || fail "tier1's settings are not the rendered posture"
          for t in tier2 tier9; do
            if posture_settings "$t" > out 2> err; then fail "$t was handed settings"; fi
            [ ! -s out ] || fail "$t printed settings before refusing"
            grep -q "$t" err || fail "$t was refused without naming it: $(cat err)"
          done

          # tier1: the rendered posture, verbatim, then the source's own schemes.
          conf=$(posture_config tier1 "$src") || fail "tier1 was refused"
          { cat ${renderedFile}; echo; echo "allowed-uris = github:"; } > want
          printf '%s\n' "$conf" | diff want - >&2 || fail "tier1 is not the rendered posture plus the lock's schemes"

          # tier2: deferred, and refused by name rather than built under tier1's floor.
          if posture_config tier2 "$src" > out 2> err; then fail "tier2 was handed a posture"; fi
          [ ! -s out ] || fail "tier2 printed a posture before refusing"
          grep -q "tier2" err || fail "tier2 was refused without naming it: $(cat err)"
          grep -q "deferred" err || fail "tier2 was refused without saying it is deferred: $(cat err)"

          # an unknown tier is refused too.
          if posture_config tier9 "$src" > out 2> err; then fail "an unknown tier was handed a posture"; fi
          grep -q "tier9" err || fail "an unknown tier was refused without naming it: $(cat err)"

          # a source locking an input on this host's own filesystem gets no posture at all.
          install -m644 ${onHostLock} "$src/flake.lock"
          if posture_config tier1 "$src" > out 2> err; then fail "an on-host lock input was handed a posture"; fi
          grep -q "/home/someone/src" err || fail "the on-host input was not named: $(cat err)"
          touch $out
        ''
      );
  # The build step a follow and a greeter login share, with the default builder.
  buildHome = "${(mkHomeTools pkgs { homeBuilder = null; }).build}/bin/contract-build-home";
  buildStepTierProof = pkgs.runCommand "contract-posture-build-step-tier" { } (
    mkProofPrelude "posture-build-step-tier"
    + ''
      src=$(mktemp -d)
      install -m644 ${githubLock} "$src/flake.lock"
      if ${buildHome} "$src" someone cli tier2 > out 2> err; then fail "the build step built a tier2 home"; fi
      grep -q "no eval posture for tier2" err || fail "the build step did not refuse tier2 through the posture: $(cat err)"
      # A posture STRING in the tier's place is not a tier: refused, never applied.
      if ${buildHome} "$src" someone cli ${lib.escapeShellArg rendered} > out 2> err; then
        fail "the build step accepted a posture string as its tier"
      fi
      grep -q "no eval posture for unknown tier" err || fail "a posture string was not refused as a tier: $(cat err)"
      touch $out
    ''
  );
in
{
  drvs = {
    postureBuildStepTier = buildStepTierProof;
    postureLockSchemes = lockSchemesProof;
    postureTierDispatch = tierDispatchProof;
  };
  assertions = [ ];
}
