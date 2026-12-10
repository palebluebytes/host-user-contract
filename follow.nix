# FOLLOWING — how a bound account's home arrives (ADR-0011). A bind binds the ACCOUNT from the
# host's pin; the HOME is the source's newest signed tree, fetched, verified and built by the
# host, then activated as the user. The pin never names a home.
#
# Five parts, one file, because they must agree byte for byte on what a signature covers and on
# how a home is built:
#
#   mkSourceTools pkgs            the producer's `contract-sign` and the shared `contract-verify`.
#   mkHomeTools pkgs {builder}    fetch a source, build a home under a posture, activate it — the
#                                 steps of the home-arrival route.
#   mkHomeArrival pkgs {…}        the HOME-ARRIVAL ROUTE: the one program that runs those steps in
#                                 order, which a follow and a greeter login both call (ADR-0011).
#   followConfig {…}              the NixOS config a bind splices in for one account — the route's
#                                 first caller.
#   loginTrigger                  the module every bind imports so that a login asks for a follow.
#
# THE ORDER IS THE ROUTE'S, and the greeter's (ADR-0018): fetch as data → verify against
# host-pinned signers → build under the pinned posture → activate. The difference is only what is
# already decided: the account and its mode come from the host's pin, so a follow never touches
# the account.
{
  lib,
  published,
  # A follow's decision as a pure plan (./follow-plan.nix), executed by the follow's script.
  followPlan,
  manifestFileName,
  # The Tier-1 eval posture and its enforcement (./posture.nix): the build step asks it for the
  # posture of a tier, and the producer's IFD check for the very same one.
  posture,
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

  inherit (posture) nixArgs;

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
      # builds it under. It evaluates under that posture itself — tier1's, rendered by ./posture.nix
      # with the source's own lock schemes allowed — so the producer and the follower cannot drift
      # on what "evaluates" means. Only evaluation — nothing is built — so a home that would need
      # IFD is refused here rather than at every host that follows it. `--unchecked` skips that, for a
      # source whose homes are stand-ins with no flake to evaluate (the conformance fixtures).
      sign = pkgs.writeShellApplication {
        name = "contract-sign";
        runtimeInputs = runtimeInputs ++ [
          pkgs.nix
          # The posture's own shell (`posture_config`) reads the source's lock with jq.
          pkgs.jq
          (published.mkIndexReader pkgs)
        ];
        text = ''
          check=1
          if [ "''${1:-}" = --unchecked ]; then check=0; shift; fi
          user=$1
          key=$2
          signed_set() { ${signedSetScript} }
          payload() { ${payloadScript} }
          ${posture.shellFunctions}
          index="${publishedIndexOf "$user"}"
          [ -f "$index" ] || {
            echo "contract-sign: $index is missing — render the index first" >&2
            exit 1
          }
          if [ "$check" = 1 ]; then
            # The homes, listed by the index's owner, so this check reads the index the way a
            # follower will.
            homes=$(contract-index-homes "$index")
            if [ -n "$homes" ]; then
              conf=$(posture_config tier1 "$PWD") || {
                echo "contract-sign: a follower would refuse this source before building it" >&2
                exit 1
              }
            fi
            while read -r system mode; do
              [ -n "$system" ] || continue
              attr="${homeAttr "$system" "$user" "$mode"}"
              # `toString` forces the home's whole derivation (its output path is a hash of all of
              # it), so an IFD anywhere inside it surfaces here; a home that is already a store path
              # is simply that path.
              NIX_CONFIG="$conf" nix ${nixArgs} \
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
      # a signature over their serial and the signed set by a key the HOST trusts for that name?
      # Exit status is the answer. On success it prints `<serial> <digest> <key> <governed>`: the
      # serial the signature covered, the sha256 of exactly what was signed — so a caller acts on
      # the bytes that were verified rather than listing the tree a second time — the fingerprint
      # of the key that signed it, and what governed which keys could.
      #
      # WHICH keys may sign this name (ADR-0019, ADR-0031): a name the file pins keys for — lines
      # whose principal is `user`, as a follow's file always is — is governed by those keys alone
      # (`principal`), and a key trusted for any name does not reach it. Any other name may be
      # published by a key trusted for any name, a `*` line (`any`) — a greeter seat's walk-up
      # case, where the route pins the name to the first such key it sees.
      verify = pkgs.writeShellApplication {
        name = "contract-verify";
        runtimeInputs = runtimeInputs ++ [ pkgs.gawk ];
        text = ''
          # Absolute before the `cd`, so a caller may hand relative paths.
          src=$(readlink -f "$1")
          user=$2
          signed_set() { ${signedSetScript} }
          payload() { ${payloadScript} }
          signers=$(mktemp)
          trap 'rm -f "$signers"' EXIT
          awk -v u="$user" '$1 == u' "$3" > "$signers"
          governed=principal
          if [ ! -s "$signers" ]; then
            governed=any
            awk '$1 == "*"' "$3" > "$signers"
          fi
          [ -s "$signers" ] || exit 1
          cd "$src"
          [ -f "${signatureOf "$user"}" ] && [ -f "${serialOf "$user"}" ] || exit 1
          serial=$(cat "${serialOf "$user"}")
          case "$serial" in "" | *[!0-9]*) exit 1 ;; esac
          signed=$(payload "$serial")
          # ssh-keygen says which key it accepted: `Good "contract" signature for <user> with <type>
          # key <fingerprint>`.
          good=$(ssh-keygen -Y verify -f "$signers" -I "$user" -n contract \
            -s "${signatureOf "$user"}" <<<"$signed")
          printf '%s %s %s %s\n' "$serial" "$(sha256sum <<<"$signed" | cut -d' ' -f1)" "''${good##* }" "$governed"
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

      # contract-build-home <src> <user> <mode> <tier>: build `user`'s home for `mode` out of the
      # verified tree `src` with the host's builder, under the eval posture of `tier`, and print the
      # package. The posture is looked up here, from ./posture.nix — a caller names a tier, never
      # hands over settings — and a tier with none (tier2, deferred) is refused there, as is a
      # source locking inputs on this host's own filesystem. The input closure is fetched first, so
      # the restricted evaluation needs no network; only the schemes the source's own lock uses are
      # allowed.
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
          tier=$4
          ${posture.shellFunctions}
          conf=$(posture_config "$tier" "$src")
          nix ${nixArgs} flake archive "$src" >/dev/null
          pkg=$(env NIX_CONFIG="$conf" ${builder} "$src" "$user" "$mode")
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

  # THE HOME-ARRIVAL ROUTE: the one program that owns the order a home arrives by, so a follow and a
  # greeter login cannot each write it and drift apart (ADR-0011, "the greeter is the same flow at
  # a login prompt"). Bound to what is THIS HOST's — its builder and its program-scope policy — and
  # handed, per arrival, only what ADR-0011 says differs between the paths:
  #
  #   contract-home-arrival <source> <user> <mode> <signers> <tier> <fetch-attempts> [<gate>]
  #
  #   source          the URL to fetch, as data. A caller already holding the tree — a greeter,
  #                   which selected the mode from it — hands `path:<store path>`.
  #   user            the account the home is for. Without a gate it exists already, and the route
  #                   never touches it.
  #   mode            the mode SOMEBODY ELSE decided — the host's pin, or a greeter's selection. The
  #                   route checks the tree still publishes it; it never chooses one.
  #   signers         the allowed-signers file of the keys that may sign for `user`: lines pinned for
  #                   the principal, which govern it alone, or `*` lines for any name, which the
  #                   route pins the name to on first use (`contract-verify`, ADR-0031).
  #   tier            the trust tier, whose posture the build step looks up (./posture.nix) — the
  #                   one place a tier is checked.
  #   fetch-attempts  six for a follow, outlasting a boot whose names resolve late; one where a
  #                   person is waiting at a prompt.
  #   gate            a program that ADMITS a person whose account the route does not own yet — a
  #                   greeter's. The route asks `<gate> admit <src> <user>` (handing it the route's
  #                   own stdin, which nothing else reads) once the tree is verified and the plan
  #                   would not refuse it, before anything is built; and `<gate> provision <src>
  #                   <user> <mode>` once the home is built, before it is activated. A follow has
  #                   none: the host's pin realized its account.
  #
  # The route: fetch → verify → decide, by the plan (./follow-plan.nix: never an older serial than
  # the name was given, never another key than it was pinned to, edge-triggered, the mode still
  # published) → [admit] → build under the tier's posture → GC root → [provision] → activate as the
  # user → program scope → provenance. Every way it declines keeps the home the account has and
  # exits 1, saying why; exit 0 means the account runs the newest signed tree, newly activated or
  # already. What it remembers per NAME — the serial, the pinned key, the edge key, the GC root,
  # the profile, the provenance — lives under `<stateDir>/<user>`, root's, and outlives the account.
  # The CALLER names that directory, so a follow's state and a greeter's walk-up records (ADR-0031)
  # never share one: a seat that both follows a declared account and greets walk-ups keeps the two
  # apart. With a gate, the serial and pinned key are recorded the moment the gate admits the
  # person — before anything about the account can change — and nothing at all is written for a
  # name the gate does not admit.
  #
  # The derivation carries the route's own `fetch` and `verify` steps (`passthru`), for a caller that
  # must look at a tree before handing it over — a greeter selecting a mode — without building a
  # second copy of them.
  mkHomeArrival =
    pkgs:
    {
      # The host's `contract.homeBuilder`, or null for the contract's default.
      homeBuilder,
      # The host's half of program scope (ADR-0016): `contract.packagePolicy.allowedPrograms`.
      allowedPrograms,
      # Who is calling, as the journal should name them: `<logName>[<user>]: …`.
      logName,
      # Where the route keeps what it remembers per name: `<stateDir>/<user>`.
      stateDir,
    }:
    let
      system = pkgs.stdenv.hostPlatform.system;
      tools = mkSourceTools pkgs;
      home = mkHomeTools pkgs { inherit homeBuilder; };
      # Program scope's policy, as data the route reads after each build: the host's OWN package
      # for every program it allows. Intersected with the home's manifest at runtime, because the
      # manifest is only known once the home is built.
      policy = pkgs.writeText "contract-policy.json" (
        builtins.toJSON (
          lib.listToAttrs (
            lib.concatMap (n: lib.optional (pkgs ? ${n}) (lib.nameValuePair n "${pkgs.${n}}")) allowedPrograms
          )
        )
      );
    in
    pkgs.writeShellApplication {
      name = "contract-home-arrival";
      passthru = {
        inherit (home) fetch;
        inherit (tools) verify;
      };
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
        [ "$#" -eq 6 ] || [ "$#" -eq 7 ] || {
          echo "usage: contract-home-arrival <source> <user> <mode> <signers> <tier> <fetch-attempts> [<gate>]" >&2
          exit 2
        }
        url=$1
        user=$2
        mode=$3
        signers=$4
        tier=$5
        attempts=$6
        gate=''${7:-}
        system=${lib.escapeShellArg system}
        ${posture.shellFunctions}
        # The caller's stdin is the gate's alone (a greeter's password): nothing else may read it.
        exec 3<&0 </dev/null
        say() { echo ${lib.escapeShellArg logName}"[$user]: $*" >&2; }
        # The name becomes a state path, and a greeter's walk-up typed it: a plain name or none.
        case "$user" in
          "" | .* | -* | *[!A-Za-z0-9._-]*)
            say "'$user' is not an account name a home can arrive for"
            exit 2
            ;;
        esac
        # Nothing is written here until the name is admitted: read, not created.
        state=${lib.escapeShellArg stateDir}/$user
        # Until a gate has admitted the person, a refusal is a refusal of THEM: nothing about them
        # was checked, provisioned or built.
        admitted=''${gate:+no}
        keep() {
          if [ "$admitted" = no ]; then
            say "$* — refusing $user before admitting them"
          else
            say "$* — keeping the current home"
          fi
          exit 1
        }

        # Everything ON THIS HOST that decides what is built from a verified tree: the build step
        # (which carries the builder), the program-scope policy, and the posture of the tier this
        # arrival is given (./posture.nix). Part of the edge key, so a host that changes any of them
        # rebuilds the home under the new terms rather than keeping one built under the old. A tier
        # with no posture builds nothing, so it is refused here, before anything is fetched.
        settings=$(posture_settings "$tier") || keep "$tier is not a tier a home is built at"
        hostTerms=$(printf '%s %s %s' ${home.build} ${policy} "$settings" | sha256sum | cut -d' ' -f1)

        # 1. FETCH the source as data, from the source itself, at most `attempts` times. The next
        #    try is the caller's.
        meta=$(contract-fetch-source "$url" "$attempts") || keep "cannot reach $url"
        src=$(jq -r .path <<<"$meta")
        rev=$(jq -r .rev <<<"$meta")

        # 2. VERIFY against the keys that govern this name. An unsigned or mis-signed tree is never
        #    built: pushing is not publishing.
        verified=$(contract-verify "$src" "$user" "$signers") ||
          keep "$rev carries no signature by a key trusted for $user"
        read -r serial signed signer governed <<<"$verified"

        # 3. DECIDE. Whether this arrival activates, is already current, or keeps the home — and
        #    why — is the plan's (./follow-plan.nix), a pure function of what was gathered here:
        #    what was signed, its serial and who signed it, the mode, this host's terms, what the
        #    name was given before, and whether the tree still publishes the mode, asked of the
        #    index through its owner (./published.nix) so the version gate a host puts on its
        #    pinned index holds for a fetched one too. An account that does not exist — a walk-up
        #    not provisioned yet, or deleted since — runs no home, whatever was activated for the
        #    name before; the serial and key it was given stand.
        activated=$(cat "$state/activated" 2>/dev/null || true)
        id -u "$user" >/dev/null 2>&1 || activated=
        noHome=$(contract-index-publishes "$src/${publishedIndexOf "$user"}" "$system" "$mode" 2>&1) && noHome=
        plan=$(jq -n \
          --arg user "$user" --arg mode "$mode" --arg signed "$signed" --argjson serial "$serial" \
          --arg signer "$signer" --arg governed "$governed" \
          --arg hostTerms "$hostTerms" \
          --argjson recordedSerial "$(cat "$state/serial" 2>/dev/null || echo 0)" \
          --arg activated "$activated" \
          --arg recordedKey "$(cat "$state/key" 2>/dev/null || true)" \
          --arg noHome "$noHome" \
          '{ $user, $mode, $signed, $serial, $signer, $governed, $hostTerms,
             recorded: {
               serial: $recordedSerial,
               activated: (if $activated == "" then null else $activated end),
               key: (if $recordedKey == "" then null else $recordedKey end) },
             noHome: (if $noHome == "" then null else $noHome end) }' |
          contract-follow-plan decide) || keep "cannot decide on $rev"
        key=$(jq -r .key <<<"$plan")
        action=$(jq -r .action <<<"$plan")
        [ "$action" != keep ] || keep "$rev $(jq -r .reason <<<"$plan")"
        # What the name is held to from now on (ADR-0031): the serial it was given, and the key it is
        # pinned to. Recorded before anything about the account can change — with a gate, as soon
        # as it admits the person; without one, once the home is activated, as a follow always has.
        record() {
          mkdir -p "$state"
          printf '%s\n' "$serial" > "$state/serial"
          p=$(jq -r '.pin // empty' <<<"$plan")
          if [ -n "$p" ]; then printf '%s\n' "$p" > "$state/key"; fi
        }

        # 3b. ADMIT, when there is a gate: the tree is published, by a key the name may be held to,
        #     and no older than the name has had — only now is the person asked who they are, and
        #     still before any of their Nix is built.
        if [ -n "$gate" ]; then
          "$gate" admit "$src" "$user" <&3 || { say "$rev: $user is not admitted"; exit 1; }
          admitted=yes
          record
        fi
        exec 3<&-

        if [ "$action" = following ]; then
          if [ -n "$gate" ]; then
            "$gate" provision "$src" "$user" "$mode" || keep "cannot provision $user"
          fi
          record
          say "already following $rev ($mode)"
          exit 0
        fi

        # 4. BUILD under the tier's posture, and root the home against garbage collection.
        pkg=$(contract-build-home "$src" "$user" "$mode" "$tier") || keep "the build of $rev failed"
        mkdir -p "$state"
        nix-store --realise "$pkg" --add-root "$state/home" >/dev/null

        # 4b. PROVISION, when there is a gate: the account the home is activated into, realized
        #     only once there is a home to activate, so a failed build leaves it as it was.
        if [ -n "$gate" ]; then
          "$gate" provision "$src" "$user" "$mode" || keep "cannot provision $user"
        fi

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

        # 7. PROVENANCE — the replacement for what the host's lock used to say about a home — and
        #    what the name is held to from now on.
        printf '%s' "$key" > "$state/activated"
        record
        printf 'rev=%s\nmode=%s\npackage=%s\n' "$rev" "$mode" "$pkg" > "$state/provenance"
        say "activated $rev ($mode): $pkg"
      '';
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
      unit = "contract-follow-${username}";
      # How many times a follow tries an unreachable source: long enough to outlast a boot whose
      # network is "online" before its names resolve, short enough that an offline machine says so.
      fetchAttempts = 6;
      # How long a follow may run before it is killed and failed (see TimeoutStartSec below).
      followTimeout = "2h";
      signersFile = pkgs.writeText "contract-signers-${username}" (
        lib.concatStringsSep "\n" (signerLinesFor username signers) + "\n"
      );
      # The follow is the home-arrival route's first caller and nothing more: the pin decided the
      # mode, the host pinned the signers, and a follow builds at tier1 with six fetch attempts.
      follow = pkgs.writeShellApplication {
        name = unit;
        runtimeInputs = [
          (mkHomeArrival pkgs {
            inherit homeBuilder allowedPrograms;
            logName = "contract-follow";
            stateDir = "/var/lib/contract-follow";
          })
        ];
        text = ''
          exec contract-home-arrival ${
            lib.escapeShellArgs [
              url
              username
              mode
              "${signersFile}"
              "tier1"
              (toString fetchAttempts)
            ]
          }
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
          # A follow CANNOT HANG: a start joins the one running, so a fetch that never answers or
          # an evaluation that never ends would hold every later follow — at login, at boot, on
          # `contract-follow` — behind it. Long enough for a first build of a whole home from
          # source; past it the follow is killed and is a failed follow, like any other.
          TimeoutStartSec = followTimeout;
        };
      };
      # LOGIN is the second, and its trigger is `loginTrigger` below, a PAM session hook: the
      # lingering manager is up from boot, so nothing about the user's own manager marks a login.
      # ON DEMAND is the third, which a user may do for themselves and nobody else. polkit is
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

  # LOGIN, the follow's second moment (ADR-0011): a NixOS module that asks for an account's follow
  # each time a session opens for it. A module rather than part of `followConfig` because it
  # extends every PAM service's options — which only a module can declare — so that it reaches
  # whatever opens a session: SSH, a console login, a display manager.
  #
  # The hook is ONE PAM session rule per service, for every followed account on the host: every
  # bind imports this module, and its `key` makes the module system keep one copy. It sits on every
  # service that opens a systemd session (`startSession`), `optional` so it can never refuse a
  # login, and it only ENQUEUES the follow (`--no-block`): a session never waits on a fetch or a
  # build. Not the user's own manager: the account lingers (`followConfig`), so its manager is up
  # from boot and a later login never starts it.
  loginTrigger = {
    key = "host-user-contract/follow/login-trigger";
    imports = [
      (
        { config, pkgs, ... }:
        let
          unitOf = user: "contract-follow-${user}";
          # The followed accounts: the bound ones `followConfig` gave a follow unit.
          followed = lib.filter (u: config.systemd.services ? ${unitOf u}) (
            lib.attrNames config.contract.users
          );
          pamExec = "${config.security.pam.package}/lib/security/pam_exec.so";
          ask = pkgs.writeShellScript "contract-follow-login" ''
            case "''${PAM_USER:-}" in
              ${lib.concatMapStringsSep "|" lib.escapeShellArg followed}) ;;
              *) exit 0 ;;
            esac
            exec ${pkgs.systemd}/bin/systemctl --no-ask-password start --no-block \
              "contract-follow-$PAM_USER.service"
          '';
        in
        {
          options.security.pam.services = lib.mkOption {
            type = lib.types.attrsOf (
              lib.types.submodule (
                { config, ... }:
                {
                  config.rules.session.contract-follow = lib.mkIf (config.startSession && followed != [ ]) {
                    control = "optional";
                    modulePath = pamExec;
                    args = [
                      "quiet"
                      "type=open_session"
                      "${ask}"
                    ];
                    # Once the session is registered with logind.
                    order = config.rules.session.systemd.order + 10;
                  };
                }
              )
            );
          };
        }
      )
    ];
  };
in
{
  inherit
    mkSourceTools
    mkHomeTools
    mkHomeArrival
    followConfig
    loginTrigger
    signerLinesFor
    ;
}
