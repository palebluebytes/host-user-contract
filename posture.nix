# THE TIER-1 EVAL POSTURE — the settings a host evaluates a fetched source under, and everything
# that enforces them (ADR-0019). One file owns the posture's settings, how they are rendered, the
# flags every nix call on a source carries, the `allowed-uris` a source's own lock needs, the
# refusal of a lock that reads the host's own filesystem, and which tier gets which posture.
#
# The build step is handed a TIER and asks this file for the posture (`posture_config`); the
# producer's IFD check before signing asks for the very same one. So tier2 is refused in exactly
# one place, and no caller restates a setting by hand. A host may add restrictions in its own
# builder; it can never remove these.
{ lib }:
rec {
  # The Tier-1 restricted-eval posture: the canonical Nix settings under which a host EVALUATES
  # and BUILDS a host-signed (semi-trusted) user home. Tier 1 is vouched-for by the host's
  # signature, not blindly trusted — the build still runs under a restricted eval to contain
  # accidents and, crucially, to keep the repo from WIDENING its own eval posture (a repo cannot
  # self-certify). As nix.conf:
  #   - accept-flake-config = false           the repo's own `nixConfig` is IGNORED — the
  #                                           un-widenable linchpin; without it a Tier-1 flake could
  #                                           relax every setting below by self-declaration.
  #   - restrict-eval = true                  eval may only touch the store + allowed paths/URIs:
  #                                           no `builtins.readFile "/etc/shadow"`, no arbitrary
  #                                           eval-time fetch. Safe because the build step warms the
  #                                           full input closure (nix flake archive) BEFORE building,
  #                                           so the restricted build needs no eval-time network.
  #   - allow-import-from-derivation = false  no IFD — eval cannot force a build and import its output.
  #   - sandbox = true                        the build itself runs isolated (no network, no host fs).
  # Handed to the host's `homeBuilder` as NIX_CONFIG (augmenting the host's /etc/nix/nix.conf, so
  # experimental-features etc. survive), so a naive `nix build` binding gets the floor for free.
  tier1EvalConfig = {
    accept-flake-config = false;
    restrict-eval = true;
    allow-import-from-derivation = false;
    sandbox = true;
  };

  # Render a settings attrset to a NIX_CONFIG / nix.conf body (newline-separated `key = value`).
  # Single-sourced so every caller and the conformance proof apply byte-for-byte the SAME posture.
  renderNixConfig =
    settings:
    lib.concatStringsSep "\n" (
      lib.mapAttrsToList (
        n: v: "${n} = ${if lib.isBool v then lib.boolToString v else toString v}"
      ) settings
    );

  # Every nix call on a source: the source's own nixConfig is ignored, and no registry is consulted —
  # not the global one, not the system's, not the user's. The URL is the source, never a name a
  # registry entry could redirect, and fetching the global registry needs a network a direct source
  # may not.
  nixArgs = "--extra-experimental-features 'nix-command flakes' --option accept-flake-config false --option use-registries false --option flake-registry ''";

  # The posture's shell, for a script to splice in (it needs `jq` on PATH). Four functions:
  #
  #   lock_schemes <src>        the `allowed-uris` a restricted evaluation of `src` needs: the
  #                             SCHEMES its own lock uses, and no other. Restricted evaluation
  #                             refuses every URI, even a locked input already in the store, and
  #                             `allowed-uris` matches a prefix only up to a `/` or a whole scheme —
  #                             never a repo URL followed by `?ref=…`. Not a widening in practice:
  #                             flake evaluation is pure, so any fetch it makes must be locked, and
  #                             nothing outside the store becomes readable. Empty with no lock.
  #
  #   local_lock_inputs <src>   the lock entries a host refuses to fetch, one per line: an input READ
  #                             OFF THE HOST'S OWN FILESYSTEM — an absolute path outside the store,
  #                             or a `file:` git, tarball or file URL. The fetch runs as root, and the
  #                             source's author picks the path; a store path, a path inside the source
  #                             itself, or a remote is something they could have published anyway.
  #
  #   posture_settings <tier>   the rendered posture of `tier` alone, with no source in hand — what a
  #                             caller folds into its terms. Refuses a tier with no posture: tier2
  #                             (untrusted, ephemeral) is DEFERRED, and is refused here rather than
  #                             silently built under tier1's floor.
  #
  #   posture_config <tier> <src>
  #                             the NIX_CONFIG body `src` is evaluated under at `tier`: the rendered
  #                             posture plus `allowed-uris` for the lock's own schemes. Refuses what
  #                             `posture_settings` refuses, and a source whose lock reads this host's
  #                             own filesystem.
  shellFunctions = ''
    lock_schemes() {
      [ -f "$1/flake.lock" ] || return 0
      jq -r '[.nodes[] | .locked? // empty
          | if .type == "github" then "github:"
            elif .type == "gitlab" then "gitlab:"
            elif .type == "git" then "git+\(.url | split(":")[0]):"
            elif .type == "path" then "path:"
            elif .type == "tarball" then (.url | split(":")[0]) as $s | "\($s):", "tarball+\($s):"
            elif .type == "file" then (.url | split(":")[0]) as $s | "\($s):", "file+\($s):"
            else empty end] | unique | join(" ")' "$1/flake.lock"
    }
    local_lock_inputs() {
      [ -f "$1/flake.lock" ] || return 0
      jq -r '.nodes[] | .locked? // empty
          | select(
              (.type == "path" and (.path | startswith("/")) and (.path | startswith("/nix/store/") | not))
              or ((.type == "git" or .type == "tarball" or .type == "file") and (.url | startswith("file:"))))
          | .path // .url' "$1/flake.lock"
    }
    posture_settings() {
      case "$1" in
        tier1) printf '%s\n' ${lib.escapeShellArg (renderNixConfig tier1EvalConfig)} ;;
        tier2)
          echo "no eval posture for tier2 — untrusted, ephemeral homes are deferred (ADR-0018)" >&2
          return 1
          ;;
        *)
          echo "no eval posture for unknown tier '$1'" >&2
          return 1
          ;;
      esac
    }
    posture_config() {
      local tier=$1 src=$2 rendered onhost uris
      rendered=$(posture_settings "$tier") || return 1
      onhost=$(local_lock_inputs "$src") || return 1
      [ -z "$onhost" ] || {
        echo "the source locks inputs on this host's own filesystem, which it will not read for a home: $onhost" >&2
        return 1
      }
      uris=$(lock_schemes "$src") || return 1
      printf '%s\nallowed-uris = %s\n' "$rendered" "$uris"
    }
  '';
}
