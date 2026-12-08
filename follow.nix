# FOLLOWING — how a bound account's home arrives (ADR-0011). A bind binds the ACCOUNT from the
# host's pin; the HOME is the source's newest signed tree, fetched, verified and built by the
# host, then activated as the user. The pin never names a home.
#
# Two halves, one file, because they must agree byte for byte on what a signature covers:
#
#   mkSourceTools pkgs   the producer's `contract-sign` and the shared `contract-verify`.
#   followConfig {…}     the NixOS config a bind splices in for one account.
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
    publishedFileName
    signatureFileName
    memberDirOf
    signedSetScript
    ;

  # The `allowed-uris` a restricted evaluation of a fetched source needs: the SCHEMES its own lock
  # uses, and no other. Restricted evaluation refuses every URI, even a locked input already in the
  # store, and `allowed-uris` matches a prefix only up to a `/` or a whole scheme — never a repo URL
  # followed by `?ref=…`. Not a widening in practice: flake evaluation is pure, so any fetch it makes
  # must be locked, and nothing outside the store becomes readable. Shell, reading `$src`; shared
  # by a follow and the greeter so the two build under one posture (ADR-0019).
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

  # The builder a host gets when it binds none (`contract.homeBuilder = null`): the source's own
  # contractPackage for the mode, which carries `activate` AND the manifest the coupling check reads.
  # Invoked as `<builder> <src> <user> <mode>` with the posture in NIX_CONFIG; prints the package.
  defaultBuilder =
    pkgs:
    pkgs.writeShellScript "contract-home-builder" ''
      exec ${pkgs.nix}/bin/nix --extra-experimental-features 'nix-command flakes' build --no-link \
        --print-out-paths "$1#contractUsers.${pkgs.stdenv.hostPlatform.system}.$2.contractPackages.$3"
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
      # contract-sign <user> <private-key>: sign `user`'s signed set in the source at $PWD and write
      # the signature beside their index. The producer's last step before committing a publish.
      sign = pkgs.writeShellApplication {
        name = "contract-sign";
        inherit runtimeInputs;
        text = ''
          user=$1
          key=$2
          signed_set() { ${signedSetScript} }
          [ -f "${memberDirOf "$user"}/${publishedFileName}" ] || {
            echo "contract-sign: ${memberDirOf "$user"}/${publishedFileName} is missing — render the index first" >&2
            exit 1
          }
          # Written OUTSIDE the member directory first: a file appearing inside it while the set
          # is listed would be signed along with it and never verify again.
          tmp=$(mktemp)
          signed_set "$user" | ssh-keygen -Y sign -q -f "$key" -n contract > "$tmp"
          mv "$tmp" "${memberDirOf "$user"}/${signatureFileName}"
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
          [ -f "${memberDirOf "$user"}/${signatureFileName}" ] || exit 1
          signed_set "$user" | ssh-keygen -Y verify -f "$signers" -I "$user" -n contract \
            -s "${memberDirOf "$user"}/${signatureFileName}" >/dev/null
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
      unit = "contract-follow-${username}";
      # How long a follow keeps trying an unreachable source: long enough to outlast a boot whose
      # network is "online" before its names resolve, short enough that an offline machine says so.
      fetchAttempts = 6;
      fetchRetryDelay = 5;
      signersFile = pkgs.writeText "contract-signers-${username}" (
        lib.concatMapStringsSep "\n" (k: "${username} ${k}") signers + "\n"
      );
      # The host's default builder: the source's own contractPackage for the mode, which carries
      # `activate` AND the manifest the coupling guard reads. A host may bind another, as the
      # greeter's `homeBuilder` is bound; it is handed NIX_CONFIG and must print a path with
      # `activate` in it.
      builder = if homeBuilder != null then homeBuilder else defaultBuilder pkgs;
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
          pkgs.git
          pkgs.openssh
          pkgs.jq
          pkgs.coreutils
          pkgs.findutils
          pkgs.util-linux
          tools.verify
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

          # 1. FETCH the source as data, from the source itself. Unreachable keeps the home the
          #    account has, and the next boot, login or `contract-follow` tries again — but it is a
          #    FAILURE, said as one: a follow that could not look must never report "already
          #    following". Two things make that true:
          #    - a fresh fetcher cache per run. Nix answers an unreachable git remote it has cached
          #      with the cached ref, a warning and exit 0, so a cached follow would quietly re-verify
          #      an old tree and call it current. With nothing cached there is nothing to fall back
          #      to; the cost is one full fetch of the source per follow.
          #    - retries. At boot `network-online.target` can be reached before names resolve, and
          #      the first fetch would fail on that alone.
          #    The URL is the bind's own, so no registry is consulted: an indirection would let a
          #    registry entry decide what this account's home is, and fetching the global one needs
          #    a network a direct source may not.
          cache=$(mktemp -d)
          trap 'rm -rf "$cache"' EXIT
          attempt=1
          until meta=$(XDG_CACHE_HOME=$cache nix --extra-experimental-features 'nix-command flakes' \
              --option accept-flake-config false --option flake-registry "" \
              flake prefetch --json --refresh "$url"); do
            if [ "$attempt" -ge ${toString fetchAttempts} ]; then
              say "cannot reach $url after $attempt attempts — keeping the current home"
              exit 1
            fi
            attempt=$((attempt + 1))
            sleep ${toString fetchRetryDelay}
          done
          # `prefetch`, not `metadata`: with lazy trees the path `metadata` reports is never copied
          # into the store, and everything below reads the tree as files.
          src=$(jq -r .storePath <<<"$meta")
          rev=$(jq -r '.locked.rev // "unknown"' <<<"$meta")
          [ -d "$src" ] || { say "fetched $url but $src is not in the store"; exit 1; }

          # 2. VERIFY against the signers THIS HOST pinned for this principal. An unsigned or
          #    mis-signed tree is never built: pushing is not publishing.
          if ! contract-verify "$src" "$user" ${signersFile}; then
            say "$rev carries no signature by a pinned key for $user — keeping the current home"
            exit 0
          fi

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
          if ! jq -e --arg s "$system" --arg m "$mode" '.systems[$s].homes | index($m)' \
              "$src/${memberDirOf username}/${publishedFileName}" >/dev/null; then
            say "$rev publishes no $mode home for $system — keeping the current home"
            exit 0
          fi

          # 4. BUILD under the pinned posture, with the input closure fetched first so the
          #    restricted evaluation needs no network (the greeter's step 2 → 5/6).
          nix --extra-experimental-features 'nix-command flakes' \
            --option accept-flake-config false --option flake-registry "" \
            flake archive "$src" >/dev/null
          #    Only the schemes the source's own lock uses (see `lockSchemesScript`).
          uris=$(${lockSchemesScript})
          pkg=$(env NIX_CONFIG="$posture
          allowed-uris = $uris" ${builder} "$src" "$user" "$mode")
          built=$(jq -r .mode "$pkg/contract-manifest.json" 2>/dev/null || echo "")
          if [ -n "$built" ] && [ "$built" != "$mode" ]; then
            say "the home built for $user is a $built home, not $mode — refusing it"
            exit 1
          fi
          nix-store --realise "$pkg" --add-root "$state/home" >/dev/null

          # 5. ACTIVATE as the user, in a login session (home-manager needs one). A file a settings
          #    app replaced is moved aside rather than failing the activation.
          runuser -l "$user" -c "HOME_MANAGER_BACKUP_EXT=contract-backup $pkg/activate"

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
      # …and ON DEMAND is the third, which a user may do for themselves and nobody else.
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
      # The home's user services must outlive the activation's login session.
      users.users.${username}.linger = true;
    };
in
{
  inherit
    mkSourceTools
    followConfig
    lockSchemesScript
    defaultBuilder
    ;
}
