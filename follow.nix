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
  # A follow's decision as a pure plan (./follow-plan.nix), executed by the follow's script.
  followPlan,
  manifestFileName,
  renderNixConfig,
  tier1EvalConfig,
}:
let
  inherit (published)
    publishedIndexOf
    signatureOf
    serialOf
    signedSetScript
    ;

  # What a signature actually covers: the publish's serial, then the signed set (./published.nix).
  # The serial rides INSIDE the signed payload but outside the tree, so it is authenticated for
  # this user without changing any other member's signed set. Shell; `$1` is the serial.
  payloadScript = ''
    printf 'contract-serial %s\n' "$1"
    signed_set
  '';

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

  # The lock entries a host refuses to fetch: an input READ OFF THE HOST'S OWN FILESYSTEM — an
  # absolute path outside the store, or a `file:` git, tarball or file URL. The fetch runs as root,
  # and the source's author picks the path; a store path, a path inside the source itself, or a
  # remote is something they could have published anyway. Shell, reading `$src`; prints the
  # offending URLs, one per line.
  localLockInputsScript = ''
    jq -r '.nodes[] | .locked? // empty
        | select(
            (.type == "path" and (.path | startswith("/")) and (.path | startswith("/nix/store/") | not))
            or ((.type == "git" or .type == "tarball" or .type == "file") and (.url | startswith("file:"))))
        | .path // .url' "$src/flake.lock"
  '';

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
        pkgs.gnused
        pkgs.git
      ];
    in
    {
      # contract-sign [--unchecked] <user> <private-key>: sign the source at $PWD for `user`, writing
      # their serial and signature beside their index. The producer's last step before committing
      # a publish; with several members, each is signed, since any commit changes every member's
      # signed set (./published.nix).
      #
      # The serial is the time of signing, or one past the last serial if the clock says otherwise,
      # so it only grows: a follower refuses a tree whose serial is older than the home it runs.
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
          (published.mkIndexReader pkgs)
        ];
        text = ''
          check=1
          if [ "''${1:-}" = --unchecked ]; then check=0; shift; fi
          user=$1
          key=$2
          signed_set() { ${signedSetScript} }
          payload() { ${payloadScript} }
          index="${publishedIndexOf "$user"}"
          [ -f "$index" ] || {
            echo "contract-sign: $index is missing — render the index first" >&2
            exit 1
          }
          if [ "$check" = 1 ]; then
            # The homes, listed by the index's owner, so this check reads the index the way a
            # follower will.
            homes=$(contract-index-homes "$index")
            while read -r system mode; do
              [ -n "$system" ] || continue
              attr="${homeAttr "$system" "$user" "$mode"}"
              # `toString` forces the home's whole derivation (its output path is a hash of all of
              # it), so an IFD anywhere inside it surfaces here; a home that is already a store path
              # is simply that path.
              nix ${nixArgs} --option allow-import-from-derivation false \
                eval --raw "path:$PWD#$attr" --apply toString >/dev/null || {
                echo "contract-sign: $attr does not evaluate with import-from-derivation off — a follower could not build it" >&2
                exit 1
              }
            done <<<"$homes"
          fi
          last=0
          if [ -f "${serialOf "$user"}" ]; then last=$(cat "${serialOf "$user"}"); fi
          case "$last" in "" | *[!0-9]*) echo "contract-sign: ${serialOf "$user"} is not a serial" >&2; exit 1 ;; esac
          now=$(date +%s)
          serial=$((now > last ? now : last + 1))
          # Written OUTSIDE the source first, then moved in: the signature and serial are not in
          # the signed set, but nothing half-written should ever sit beside the index.
          tmp=$(mktemp)
          trap 'rm -f "$tmp"' EXIT
          signed=$(payload "$serial")
          ssh-keygen -Y sign -q -f "$key" -n contract <<<"$signed" > "$tmp"
          printf '%s\n' "$serial" > "${serialOf "$user"}"
          mv "$tmp" "${signatureOf "$user"}"
        '';
      };
      # contract-verify <src> <user> <allowed-signers-file>: does the source `src` carry, for `user`,
      # a signature over their serial and the signed set by a key the HOST pinned for that
      # principal? Exit status is the answer. On success it prints `<serial> <digest> <key>`: the
      # serial the signature covered, the sha256 of exactly what was signed — so a caller acts on
      # the bytes that were verified rather than listing the tree a second time — and the
      # fingerprint of the key that signed it, which a greeter seat pins a walk-up to (ADR-0031).
      verify = pkgs.writeShellApplication {
        name = "contract-verify";
        inherit runtimeInputs;
        text = ''
          # Absolute before the `cd`, so a caller may hand relative paths.
          src=$(readlink -f "$1")
          user=$2
          signers=$(readlink -f "$3")
          signed_set() { ${signedSetScript} }
          payload() { ${payloadScript} }
          cd "$src"
          [ -f "${signatureOf "$user"}" ] && [ -f "${serialOf "$user"}" ] || exit 1
          serial=$(cat "${serialOf "$user"}")
          case "$serial" in "" | *[!0-9]*) exit 1 ;; esac
          signed=$(payload "$serial")
          # ssh-keygen says which key it accepted: `Good "contract" signature for <user> with <type>
          # key <fingerprint>`.
          good=$(ssh-keygen -Y verify -f "$signers" -I "$user" -n contract \
            -s "${signatureOf "$user"}" <<<"$signed")
          printf '%s %s %s\n' "$serial" "$(sha256sum <<<"$signed" | cut -d' ' -f1)" "''${good##* }"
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
      # The contract's own `readManifest` (./manifest.nix), executed over a built home's manifest:
      # the version gate and the field set come from their one owner rather than a jq spelling of
      # them. Contract code over a file the host built — no user Nix — so it runs unrestricted, as
      # the greeter's other runtime evaluators do (./greeter/account-plan-eval.nix).
      readManifest =
        let
          exprFile = pkgs.writeText "contract-read-manifest.nix" ''
            let
              lib = import ${pkgs.path}/lib;
              kit = import ${import ./greeter/contract-source.nix { inherit pkgs; }}/kit.nix { inherit lib; };
            in
            kit.internal.readManifest (builtins.getEnv "CONTRACT_MANIFEST")
          '';
        in
        pkgs.writeShellApplication {
          name = "contract-read-manifest";
          runtimeInputs = [ pkgs.nix ];
          text = ''
            CONTRACT_MANIFEST=$1 exec nix eval --impure --json \
              --extra-experimental-features nix-command -f ${exprFile}
          '';
        };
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
      # The package must carry a manifest this contract can read — on its compatibility line, for
      # this user, frozen to `mode` — or it is refused: the pin (or the greeter's selection) chose
      # the mode, and a builder cannot change it. A home with no manifest would skip the mode check
      # and program scope both, so a missing one is a refusal, not a pass.
      build = pkgs.writeShellApplication {
        name = "contract-build-home";
        runtimeInputs = [
          pkgs.nix
          pkgs.git
          pkgs.jq
          pkgs.coreutils
          readManifest
        ];
        text = ''
          src=$1
          user=$2
          mode=$3
          posture=$4
          if [ -f "$src/flake.lock" ]; then
            onhost=$(${localLockInputsScript})
            [ -z "$onhost" ] || {
              echo "the source locks inputs on this host's own filesystem, which it will not read for a home: $onhost" >&2
              exit 1
            }
          fi
          nix ${nixArgs} flake archive "$src" >/dev/null
          uris=$(${lockSchemesScript})
          pkg=$(env NIX_CONFIG="$posture
          allowed-uris = $uris" ${builder} "$src" "$user" "$mode")
          [ -x "$pkg/activate" ] || { echo "the home built for $user ($pkg) has no activate" >&2; exit 1; }
          manifest=$(contract-read-manifest "$pkg/${manifestFileName}") || {
            echo "the home built for $user ($pkg) carries no manifest this contract can read — refusing it" >&2
            exit 1
          }
          for field in username:"$user" mode:"$mode"; do
            want=''${field#*:}
            got=$(jq -r --arg f "''${field%%:*}" '.[$f]' <<<"$manifest")
            [ "$got" = "$want" ] || {
              echo "the home built for $user declares ''${field%%:*} '$got', not '$want' — refusing it" >&2
              exit 1
            }
          done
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
          runuser -l "$1" -c "HOME_MANAGER_BACKUP_EXT=contract-backup $(printf %q "$2/activate")"
        '';
      };
    };

  # Lines of an ssh allowed-signers file: `principal key`, one per key. The one spelling, shared by
  # a follow's file and a greeter seat's, so the two verify against the same format.
  signerLinesFor = principal: map (k: "${principal} ${k}");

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
        lib.concatStringsSep "\n" (signerLinesFor username signers) + "\n"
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
      # Everything ON THIS HOST that decides what a follow builds from a verified tree: the build
      # step (which carries the builder), the posture, the program-scope policy. Part of the edge
      # key, so a host that changes any of them rebuilds the home under the new terms rather than
      # keeping one built under the old.
      hostTerms = builtins.hashString "sha256" (
        builtins.unsafeDiscardStringContext "${home.build} ${policy} ${renderNixConfig tier1EvalConfig}"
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
          (published.mkIndexReader pkgs)
          (followPlan.mkPlanner pkgs)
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
          verified=$(contract-verify "$src" "$user" ${signersFile}) ||
            keep "$rev carries no signature by a pinned key for $user"
          read -r serial signed _ <<<"$verified"

          # 3. DECIDE. Whether this follow activates, is already following, or keeps the home — and
          #    why — is the plan's (./follow-plan.nix), a pure function of what was gathered here:
          #    what was signed and its serial, the mode, this host's terms, what the account runs
          #    now, and whether the tree still publishes the mode, asked of the index through its
          #    owner (./published.nix) so the version gate a host puts on its pinned index holds for
          #    a followed one too.
          noHome=$(contract-index-publishes "$src/${publishedIndexOf username}" "$system" "$mode" 2>&1) && noHome=
          plan=$(jq -n \
            --arg user "$user" --arg mode "$mode" --arg signed "$signed" --argjson serial "$serial" \
            --arg hostTerms ${hostTerms} \
            --argjson recordedSerial "$(cat "$state/serial" 2>/dev/null || echo 0)" \
            --arg activated "$(cat "$state/activated" 2>/dev/null || true)" \
            --arg noHome "$noHome" \
            '{ $user, $mode, $signed, $serial, $hostTerms,
               recorded: { serial: $recordedSerial, activated: (if $activated == "" then null else $activated end) },
               noHome: (if $noHome == "" then null else $noHome end) }' |
            contract-follow-plan decide) || keep "cannot decide a follow of $rev"
          key=$(jq -r .key <<<"$plan")
          case "$(jq -r .action <<<"$plan")" in
            activate) ;;
            following)
              say "already following $rev ($mode)"
              exit 0
              ;;
            *) keep "$rev $(jq -r .reason <<<"$plan")" ;;
          esac

          # 4. BUILD under the pinned posture (the greeter's step 5/6).
          pkg=$(contract-build-home "$src" "$user" "$mode" "$posture") || keep "the build of $rev failed"
          nix-store --realise "$pkg" --add-root "$state/home" >/dev/null

          # 5. ACTIVATE as the user.
          contract-activate-home "$user" "$pkg" || keep "the activation of $rev failed"

          # 6. PROGRAM SCOPE (ADR-0016): when the host allows a set, the profile is the plan's — the
          #    host's own packages for the programs the home declares AND the host allows.
          scope=$(contract-follow-plan scope ${policy} "$pkg/${manifestFileName}") ||
            keep "cannot read the manifest of $pkg"
          if [ "$scope" != null ]; then
            rm -rf "$state/profile" && mkdir -p "$state/profile/bin"
            while read -r p; do
              [ -n "$p" ] || continue
              for b in "$p"/bin/*; do [ -e "$b" ] && ln -sf "$b" "$state/profile/bin/"; done
            done < <(jq -r '.[]' <<<"$scope")
            runuser -l "$user" -c "ln -sfn $state/profile \$HOME/.nix-profile"
          fi

          # 7. PROVENANCE — the replacement for what the host's lock used to say about a home.
          printf '%s' "$key" > "$state/activated"
          printf '%s\n' "$serial" > "$state/serial"
          printf 'rev=%s\nmode=%s\npackage=%s\n' "$rev" "$mode" "$pkg" > "$state/provenance"
          say "activated $rev ($mode): $pkg"
        '';
      };
      # `contract-follow [user]`: follow now. A user may start their OWN follow (the polkit rule
      # below), so seeing a published change needs neither sudo nor a logout.
      cli = pkgs.writeShellApplication {
        name = "contract-follow";
        runtimeInputs = [
          pkgs.systemd
          pkgs.coreutils
        ];
        text = ''
          exec systemctl start "contract-follow-''${1:-$(id -un)}.service"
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
    signerLinesFor
    ;
}
