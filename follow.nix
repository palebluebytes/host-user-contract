# FOLLOWING — how a bound account's home arrives (ADR-0011). A bind binds the ACCOUNT from the
# host's pin; the HOME is the source's newest signed tree, fetched, verified and built by the
# host, then activated as the user. The pin never names a home.
#
# Three parts, one file, because they must agree byte for byte on what a signature covers and on
# how a home is built:
#
#   mkSourceTools pkgs            the producer's `contract-sign` and the shared `contract-verify`.
#   mkHomeTools pkgs {builder}    fetch a source, build a home under a posture, activate it — the
#                                 steps a follow and a greeter login share (ADR-0011).
#   followConfig {…}              the NixOS config a bind splices in for one account.
#
# THE ORDER IS THE GREETER'S (ADR-0018): fetch as data → verify against host-pinned signers →
# build under the pinned posture → activate. The difference is only what is already decided: the
# account and its mode come from the host's pin, so a follow never touches the account.
{
  lib,
  published,
  renderNixConfig,
  tier1EvalConfig,
}:
let
  inherit (published)
    publishedIndexOf
    signatureOf
    signedSetScript
    ;

  # Every nix call on a source: the source's own nixConfig is ignored, and no registry is consulted —
  # not the global one, not the system's, not the user's. The URL is the source, never a name a
  # registry entry could redirect, and fetching the global registry needs a network a direct source
  # may not.
  nixArgs = "--extra-experimental-features 'nix-command flakes' --option accept-flake-config false --option use-registries false --option flake-registry ''";

  # The `allowed-uris` a restricted evaluation of a fetched source needs: the SCHEMES its own lock
  # uses, and no other. Restricted evaluation refuses every URI, even a locked input already in the
  # store, and `allowed-uris` matches a prefix only up to a `/` or a whole scheme — never a repo URL
  # followed by `?ref=…`. Not a widening in practice: flake evaluation is pure, so any fetch it makes
  # must be locked, and nothing outside the store becomes readable. Shell, reading `$src`.
  lockSchemesScript = ''
    jq -r '[.nodes[] | .locked? // empty
        | if .type == "github" then "github:"
          elif .type == "gitlab" then "gitlab:"
          elif .type == "git" then "git+\(.url | split(":")[0]):"
          elif .type == "path" then "path:"
          elif .type == "tarball" then (.url | split(":")[0]) as $s | "\($s):", "tarball+\($s):"
          elif .type == "file" then (.url | split(":")[0]) as $s | "\($s):", "file+\($s):"
          else empty end] | unique | join(" ")' "$src/flake.lock"
  '';

  # The attribute a source publishes a home at, for the default builder and the producer's IFD check
  # alike: the source's own contractPackage for the mode, which carries `activate` AND the manifest
  # the mode check reads.
  homeAttr =
    system: user: mode:
    "contractUsers.${system}.${user}.contractPackages.${mode}";

  # The builder a host gets when it binds none (`contract.homeBuilder = null`). Invoked as
  # `<builder> <src> <user> <mode>` with the posture in NIX_CONFIG; prints the package.
  defaultBuilder =
    pkgs:
    pkgs.writeShellScript "contract-home-builder" ''
      exec ${pkgs.nix}/bin/nix ${nixArgs} build --no-link \
        --print-out-paths "$1#${homeAttr pkgs.stdenv.hostPlatform.system "$2" "$3"}"
    '';

  mkSourceTools =
    pkgs:
    let
      runtimeInputs = [
        pkgs.openssh
        pkgs.coreutils
        pkgs.findutils
      ];
    in
    {
      # contract-sign [--unchecked] <user> <private-key>: sign `user`'s signed set in the source at
      # $PWD and write the signature beside their index. The producer's last step before committing
      # a publish.
      #
      # Before it signs, it checks the one rule following puts on the producer (ADR-0011): every
      # home the index publishes EVALUATES with import-from-derivation off, the posture a follower
      # builds it under. Only evaluation — nothing is built — so a home that would need IFD is
      # refused here rather than at every host that follows it. `--unchecked` skips that, for a
      # source whose homes are stand-ins with no flake to evaluate (the conformance fixtures).
      sign = pkgs.writeShellApplication {
        name = "contract-sign";
        runtimeInputs = runtimeInputs ++ [
          pkgs.nix
          pkgs.jq
        ];
        text = ''
          check=1
          if [ "''${1:-}" = --unchecked ]; then check=0; shift; fi
          user=$1
          key=$2
          signed_set() { ${signedSetScript} }
          index="${publishedIndexOf "$user"}"
          [ -f "$index" ] || {
            echo "contract-sign: $index is missing — render the index first" >&2
            exit 1
          }
          if [ "$check" = 1 ]; then
            jq -r '.systems // {} | to_entries[] | .key as $s | .value.homes[] | "\($s) \(.)"' "$index" |
              while read -r system mode; do
                attr="${homeAttr "$system" "$user" "$mode"}"
                nix ${nixArgs} --option allow-import-from-derivation false \
                  eval --raw "path:$PWD#$attr.drvPath" >/dev/null || {
                  echo "contract-sign: $attr does not evaluate with import-from-derivation off — a follower could not build it" >&2
                  exit 1
                }
              done
          fi
          # Written OUTSIDE the member directory first: a file appearing inside it while the set
          # is listed would be signed along with it and never verify again.
          tmp=$(mktemp)
          signed_set "$user" | ssh-keygen -Y sign -q -f "$key" -n contract > "$tmp"
          mv "$tmp" "${signatureOf "$user"}"
        '';
      };
      # contract-verify <src> <user> <allowed-signers-file>: does `user`'s signed set in `src` carry
      # a signature by a key the HOST pinned for that principal? Exit status is the answer.
      verify = pkgs.writeShellApplication {
        name = "contract-verify";
        inherit runtimeInputs;
        text = ''
          # Absolute before the `cd`, so a caller may hand relative paths.
          src=$(readlink -f "$1")
          user=$2
          signers=$(readlink -f "$3")
          signed_set() { ${signedSetScript} }
          cd "$src"
          [ -f "${signatureOf "$user"}" ] || exit 1
          signed_set "$user" | ssh-keygen -Y verify -f "$signers" -I "$user" -n contract \
            -s "${signatureOf "$user"}" >/dev/null
        '';
      };
    };

  # THE SHARED STEPS of a follow and a greeter login (ADR-0011: "the greeter is the same flow at a
  # login prompt"). One program per step, so neither path can drift from the other in how it
  # fetches, builds or activates; they differ only in who decided the account and the mode.
  mkHomeTools =
    pkgs:
    {
      # The host's `contract.homeBuilder`, or null for the contract's default.
      homeBuilder,
    }:
    let
      builder = if homeBuilder != null then homeBuilder else defaultBuilder pkgs;
    in
    {
      # contract-fetch-source <url> <attempts>: fetch the source AS DATA — no flake output is
      # evaluated — and print `{"path": <store path>, "rev": <rev>}`. Fails once `attempts` fetches
      # have failed, five seconds apart.
      #
      # A fresh fetcher cache per run: Nix answers an unreachable git remote it has cached with the
      # cached ref, a warning and exit 0, so a cached fetch would quietly hand back an old tree and
      # call it current. With nothing cached there is nothing to fall back to; the cost is one full
      # fetch of the source each time. `prefetch`, not `metadata`: with lazy trees the path
      # `metadata` reports is never copied into the store, and every step after this reads the tree
      # as files.
      fetch = pkgs.writeShellApplication {
        name = "contract-fetch-source";
        runtimeInputs = [
          pkgs.nix
          pkgs.git
          pkgs.jq
          pkgs.coreutils
        ];
        text = ''
          url=$1
          attempts=$2
          # An INDIRECT reference is a registry name, and a source is never one. Refused here as well
          # as by `use-registries = false`, because `nix flake prefetch` does not honour that setting
          # (Nix 2.34) and would resolve the name through the system registry.
          case "$url" in
            flake:*) indirect=1 ;;
            /* | .*) indirect= ;; # a path
            *:*) indirect= ;;     # a scheme: the source itself
            *) indirect=1 ;;      # a bare name, `nixpkgs` or `nixpkgs/<ref>`
          esac
          if [ -n "$indirect" ]; then
            echo "$url is a registry name, not a source: give the source's own URL" >&2
            exit 1
          fi
          cache=$(mktemp -d)
          trap 'rm -rf "$cache"' EXIT
          attempt=1
          until meta=$(XDG_CACHE_HOME=$cache nix ${nixArgs} flake prefetch --json --refresh "$url"); do
            if [ "$attempt" -ge "$attempts" ]; then
              echo "cannot reach $url after $attempt attempts" >&2
              exit 1
            fi
            attempt=$((attempt + 1))
            sleep 5
          done
          src=$(jq -r .storePath <<<"$meta")
          [ -d "$src" ] || { echo "fetched $url but $src is not in the store" >&2; exit 1; }
          jq -c '{path: .storePath, rev: (.locked.rev // "unknown")}' <<<"$meta"
        '';
      };

      # contract-build-home <src> <user> <mode> <posture>: build `user`'s home for `mode` out of the
      # verified tree `src` with the host's builder, under `posture` (a NIX_CONFIG body), and print
      # the package. The input closure is fetched first, so the restricted evaluation needs no
      # network; only the schemes the source's own lock uses are allowed (see `lockSchemesScript`).
      # A package whose manifest freezes another mode is refused: the pin (or the greeter's
      # selection) chose the mode, and a builder cannot change it.
      build = pkgs.writeShellApplication {
        name = "contract-build-home";
        runtimeInputs = [
          pkgs.nix
          pkgs.git
          pkgs.jq
          pkgs.coreutils
        ];
        text = ''
          src=$1
          user=$2
          mode=$3
          posture=$4
          nix ${nixArgs} flake archive "$src" >/dev/null
          uris=$(${lockSchemesScript})
          pkg=$(env NIX_CONFIG="$posture
          allowed-uris = $uris" ${builder} "$src" "$user" "$mode")
          [ -x "$pkg/activate" ] || { echo "the home built for $user ($pkg) has no activate" >&2; exit 1; }
          built=$(jq -r .mode "$pkg/contract-manifest.json" 2>/dev/null || echo "")
          if [ -n "$built" ] && [ "$built" != "$mode" ]; then
            echo "the home built for $user is a $built home, not $mode — refusing it" >&2
            exit 1
          fi
          echo "$pkg"
        '';
      };

      # contract-activate-home <user> <package>: activate a built home AS the user, in a login
      # session (home-manager needs one). A file a settings app replaced is moved aside rather than
      # failing the activation, and every later one with it.
      activate = pkgs.writeShellApplication {
        name = "contract-activate-home";
        runtimeInputs = [ pkgs.util-linux ];
        text = ''
          runuser -l "$1" -c "HOME_MANAGER_BACKUP_EXT=contract-backup $2/activate"
        '';
      };
    };

  # The NixOS config following needs for ONE bound account.
  followConfig =
    {
      pkgs,
      username,
      url,
      mode,
      signers,
      homeBuilder,
      allowedPrograms,
    }:
    let
      system = pkgs.stdenv.hostPlatform.system;
      tools = mkSourceTools pkgs;
      home = mkHomeTools pkgs { inherit homeBuilder; };
      unit = "contract-follow-${username}";
      # How many times a follow tries an unreachable source: long enough to outlast a boot whose
      # network is "online" before its names resolve, short enough that an offline machine says so.
      fetchAttempts = 6;
      signersFile = pkgs.writeText "contract-signers-${username}" (
        lib.concatMapStringsSep "\n" (k: "${username} ${k}") signers + "\n"
      );
      # The host's half of program scope (ADR-0016), as data the follow reads after each build: the
      # host's OWN package for every program it allows. Intersected with the home's manifest at
      # runtime, because the manifest is only known once the home is built.
      policy = pkgs.writeText "contract-policy-${username}.json" (
        builtins.toJSON (
          lib.listToAttrs (
            lib.concatMap (n: lib.optional (pkgs ? ${n}) (lib.nameValuePair n "${pkgs.${n}}")) allowedPrograms
          )
        )
      );
      follow = pkgs.writeShellApplication {
        name = unit;
        runtimeInputs = [
          pkgs.nix
          pkgs.jq
          pkgs.coreutils
          pkgs.findutils
          pkgs.util-linux
          tools.verify
          home.fetch
          home.build
          home.activate
        ];
        text = ''
          user=${lib.escapeShellArg username}
          url=${lib.escapeShellArg url}
          mode=${lib.escapeShellArg mode}
          system=${lib.escapeShellArg system}
          state=/var/lib/contract-follow/$user
          posture=${lib.escapeShellArg (renderNixConfig tier1EvalConfig)}
          mkdir -p "$state"
          signed_set() { ${signedSetScript} }
          say() { echo "contract-follow[$user]: $*" >&2; }
          # Every way a follow can decline keeps the home the account has, and every one is a
          # FAILURE, said as one (ADR-0011): a unit that reports success must mean the account runs
          # the newest signed tree.
          keep() { say "$* — keeping the current home"; exit 1; }

          # 1. FETCH the source as data, from the source itself, retrying past a boot whose names
          #    resolve late. The next boot, login or `contract-follow` tries again.
          meta=$(contract-fetch-source "$url" ${toString fetchAttempts}) || keep "cannot reach $url"
          src=$(jq -r .path <<<"$meta")
          rev=$(jq -r .rev <<<"$meta")

          # 2. VERIFY against the signers THIS HOST pinned for this principal. An unsigned or
          #    mis-signed tree is never built: pushing is not publishing.
          contract-verify "$src" "$user" ${signersFile} ||
            keep "$rev carries no signature by a pinned key for $user"

          # Edge-triggered on WHAT WAS SIGNED and the mode, not on the commit: a commit that touches
          # nothing this user signed changes nothing here, and a home the user activated themselves
          # stands until they publish again.
          signed=$(cd "$src" && signed_set "$user" | sha256sum | cut -d' ' -f1)
          key="$signed $mode"
          if [ -f "$state/activated" ] && [ "$(cat "$state/activated")" = "$key" ]; then
            say "already following $rev ($mode)"
            exit 0
          fi

          # 3. The pin chose the mode; the followed tree must still publish a home for it.
          jq -e --arg s "$system" --arg m "$mode" '.systems[$s].homes | index($m)' \
              "$src/${publishedIndexOf username}" >/dev/null ||
            keep "$rev publishes no $mode home for $system"

          # 4. BUILD under the pinned posture (the greeter's step 5/6).
          pkg=$(contract-build-home "$src" "$user" "$mode" "$posture") || keep "the build of $rev failed"
          nix-store --realise "$pkg" --add-root "$state/home" >/dev/null

          # 5. ACTIVATE as the user.
          contract-activate-home "$user" "$pkg"

          # 6. PROGRAM SCOPE (ADR-0016): when the host allows a set, the profile is the host's own
          #    packages for the programs the home declares AND the host allows.
          if [ "$(jq length ${policy})" -gt 0 ] && [ -f "$pkg/contract-manifest.json" ]; then
            rm -rf "$state/profile" && mkdir -p "$state/profile/bin"
            while read -r p; do
              for b in "$p"/bin/*; do [ -e "$b" ] && ln -sf "$b" "$state/profile/bin/"; done
            done < <(jq -r --slurpfile pol ${policy} \
              '.packages[] | select($pol[0][.] != null) | $pol[0][.]' "$pkg/contract-manifest.json")
            runuser -l "$user" -c "ln -sfn $state/profile \$HOME/.nix-profile"
          fi

          # 7. PROVENANCE — the replacement for what the host's lock used to say about a home.
          printf '%s' "$key" > "$state/activated"
          printf 'rev=%s\nmode=%s\npackage=%s\n' "$rev" "$mode" "$pkg" > "$state/provenance"
          say "activated $rev ($mode): $pkg"
        '';
      };
      # `contract-follow [user]`: follow now. A user may start their OWN follow (the polkit rule
      # below), so seeing a published change needs neither sudo nor a logout.
      cli = pkgs.writeShellApplication {
        name = "contract-follow";
        runtimeInputs = [ pkgs.systemd ];
        text = ''
          exec systemctl start "contract-follow-''${1:-$USER}.service"
        '';
      };
    in
    {
      systemd.services.${unit} = {
        description = "Follow ${username}'s published home";
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        # BOOT is one of the three moments; nothing waits on it, so a slow build never holds up the
        # machine.
        wantedBy = [ "multi-user.target" ];
        restartIfChanged = false;
        # Every start is somebody asking — boot, a login, a user's `contract-follow` — and a follow
        # never restarts itself, so systemd's start rate limit guards no loop here. Left on, a user
        # who asks a few times in quick succession would find the unit refusing to start at all.
        startLimitIntervalSec = 0;
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe follow;
        };
      };
      # LOGIN is the second: the user's own manager asks for a follow and does not wait for it.
      systemd.user.services."${unit}-login" = {
        description = "Ask for a follow of ${username}'s home at login";
        wantedBy = [ "default.target" ];
        unitConfig.ConditionUser = username;
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${pkgs.systemd}/bin/systemctl --no-ask-password start --no-block ${unit}.service";
        };
      };
      # …and ON DEMAND is the third, which a user may do for themselves and nobody else. polkit is
      # what lets an unprivileged user start one unit and no other (ADR-0011).
      security.polkit.enable = lib.mkDefault true;
      security.polkit.extraConfig = ''
        polkit.addRule(function (action, subject) {
          if (action.id == "org.freedesktop.systemd1.manage-units" &&
              action.lookup("unit") == "${unit}.service" &&
              action.lookup("verb") == "start" &&
              subject.user == "${username}") {
            return polkit.Result.YES;
          }
        });
      '';
      environment.systemPackages = [ cli ];
      # The home's user services must outlive the activation's login session, which a follow at boot
      # opens with nobody logged in (ADR-0011).
      users.users.${username}.linger = true;
    };
in
{
  inherit
    mkSourceTools
    mkHomeTools
    followConfig
    ;
}
