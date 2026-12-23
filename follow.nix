# FOLLOWING — how a bound account's home arrives (ADR-0011). A bind binds the ACCOUNT from the
# host's pin; the HOME is the user's PUBLISHED REVISION — the commit named, and signed, in
# their directory on the source's main — fetched, verified and built by the host, then activated as
# the user. The pin never names a home.
#
# Five parts, one file, because they must agree byte for byte on what a signature covers and on
# how a home is built:
#
#   mkSourceTools pkgs            the producer's `contract-sign` and `contract-publish`, and the shared
#                                 `contract-verify`.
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
  # What a follow records of itself, and the words it is told in (./follow-status.nix).
  followStatus,
  manifestFileName,
  # The Tier-1 eval posture and its enforcement (./posture.nix): the build step asks it for the
  # posture of a tier, and the producer's IFD check for the very same one.
  posture,
}:
let
  inherit (published)
    memberDirOf
    membersDir
    publishFileNames
    publishedFileName
    publishedIndexOf
    signatureOf
    serialOf
    revisionOf
    contentHashScript
    materializeScript
    isRevisionScript
    payloadScript
    ;

  inherit (posture) nixArgs;

  # The follow's units, one per moment it is asked at (`followConfig`): `<prefix>-<user>`. One
  # spelling, for the units themselves, the login hook that starts them and the user's
  # `contract-follow`.
  unitPrefix = {
    stage = "contract-follow";
    now = "contract-follow-now";
    logout = "contract-follow-logout";
  };
  unitOf = moment: user: "${unitPrefix.${moment}}-${user}";

  # The exit status that says a FETCH FAILED — main's head, the published revision, or an input the
  # source's lock names — and nothing else did: sysexits' EX_TEMPFAIL. Every program of the route
  # passes it on, so the boot and login follow is retried for it alone (`followConfig`); every other
  # refusal is a 1, which trying again would not change.
  fetchFailed = 75;
  # …and those of the resolve step (`contract-resolve-published`) for a publish it refuses, told
  # apart for the cause a follow's status names: a tree other than the one signed, which
  # `contract-verify` exits with too, and no signature by a trusted key.
  treeNotSigned = 3;
  noTrustedSignature = 4;

  # Where a follow keeps what it remembers per account, and where it says what it is doing
  # (./follow-status.nix).
  stateDir = "/var/lib/contract-follow";
  runDir = "/run/contract-follow";
  # Nix's own log of the follow that brings an account's FIRST home, root's alone, in the follow's
  # state for the account while it runs: what a greeter reads progress from (`followConfig`).
  progressLog = "nix-log";

  # The accounts this host follows: the bound ones `followConfig` gave a follow unit.
  followedOf =
    config:
    lib.filter (u: config.systemd.services ? ${unitOf "stage" u}) (lib.attrNames config.contract.users);

  # Where an activated home links the package it runs, relative to the home (`contract-activate-home`).
  activeMark = ".local/state/contract/home";

  # What a follow leaves in its state for the account: the home it last rooted, against garbage
  # collection and for a wiped home to come back from, and the edge key of the last one it activated.
  # The root is made BEFORE the activation, the key after it.
  rootedHome = "home";
  activatedKey = "activated";

  # HAS THE ACCOUNT A HOME HERE? The one definition, as a shell test over its home directory and the
  # follow's state for it: one was successfully ACTIVATED — it is there, marked, or it was wiped since
  # and a follow restores it. A home that is only rooted does not count: its activation is still under
  # way, or failed, or was cut off. An account with none is getting its FIRST home (ADR-0011), which
  # ./greeter/first_home.py asks too (`Follow.has_home`).
  hasHome =
    home: state:
    ''{ [ -L "${home}/${activeMark}" ] || { [ -e "${state}/${activatedKey}" ] && [ -e "${state}/${rootedHome}" ]; }; }'';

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
    rec {
      # contract-activate-local <package>: a user's LOCAL ACTIVATION of a contractPackage they built,
      # leaving the contract's mark so a follow of the same home does not activate it again — the
      # home tools' own program (`mkHomeTools`), here because a users repo is where it is run from.
      inherit (mkHomeTools pkgs { homeBuilder = null; }) activateLocal;
      # contract-sign [--unchecked] <user> <private-key> [<revision>]: PUBLISH `user`'s
      # `revision` — a commit of the git repository at $PWD, the head by default — writing beside
      # their index the published revision and the content hash of its tree, a new
      # serial, and the signature over all of it (./published.nix). These are left for the
      # producer to commit and push to main; only then do followers see it. Other members' published
      # revisions are untouched, so each member publishes alone.
      #
      # The revision is read out of git, never off the work tree, so signing works from a linked
      # worktree, and an untracked or ignored file cannot reach what is signed: what is signed is
      # what a follower fetches at that revision.
      #
      # The serial is the time of signing, or one past the last serial if the clock says otherwise,
      # so it only grows: a follower refuses a publish whose serial is older than the home it runs.
      #
      # Before it signs, it checks the one rule following puts on the producer (ADR-0011): every
      # home the revision's index publishes EVALUATES with import-from-derivation off, the posture a
      # follower builds it under. It evaluates under that posture itself — tier1's, rendered by
      # ./posture.nix with the source's own lock schemes allowed — so the producer and the follower
      # cannot drift on what "evaluates" means. Only evaluation — nothing is built — so a home that
      # would need IFD is refused here rather than at every host that follows it. `--unchecked`
      # skips that, for a source whose homes are stand-ins with no flake to evaluate (the
      # conformance fixtures).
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
          [ "$#" -eq 2 ] || [ "$#" -eq 3 ] || {
            echo "usage: contract-sign [--unchecked] <user> <private-key> [<revision>]" >&2
            exit 2
          }
          user=$1
          key=$(readlink -f "$2")
          content_hash() { ${contentHashScript} }
          materialize() { ${materializeScript} }
          payload() { ${payloadScript} }
          ${posture.shellFunctions}
          top=$(git rev-parse --show-toplevel 2>/dev/null) || {
            echo "contract-sign: $PWD is not in a git work tree — a publish points at a commit" >&2
            exit 1
          }
          cd "$top"
          rev=$(git rev-parse --verify --quiet "''${3:-HEAD}^{commit}") || {
            echo "contract-sign: ''${3:-HEAD} is not a commit of this repository" >&2
            exit 1
          }
          tree=$(mktemp -d)
          tmp=$(mktemp)
          trap 'rm -rf "$tree" "$tmp"' EXIT
          materialize "$rev" "$tree"
          index="$tree/${publishedIndexOf "$user"}"
          [ -f "$index" ] || {
            echo "contract-sign: $rev has no ${publishedIndexOf "$user"} — render the index and commit it first" >&2
            exit 1
          }
          if [ "$check" = 1 ]; then
            # The homes, listed by the index's owner, so this check reads the index the way a
            # follower will.
            homes=$(contract-index-homes "$index")
            if [ -n "$homes" ]; then
              conf=$(posture_config tier1 "$tree") || {
                echo "contract-sign: a follower would refuse $rev before building it" >&2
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
                eval --raw "path:$tree#$attr" --apply toString >/dev/null || {
                echo "contract-sign: $attr does not evaluate with import-from-derivation off — a follower could not build it" >&2
                exit 1
              }
            done <<<"$homes"
          fi
          content=$(cd "$tree" && content_hash)
          last=0
          if [ -f "${serialOf "$user"}" ]; then last=$(cat "${serialOf "$user"}"); fi
          case "$last" in "" | *[!0-9]*) echo "contract-sign: ${serialOf "$user"} is not a serial" >&2; exit 1 ;; esac
          now=$(date +%s)
          serial=$((now > last ? now : last + 1))
          # Signed OUTSIDE the source first, then moved in, so nothing half-written ever sits
          # beside the index.
          payload "$user" "$serial" "$rev" "$content" |
            ssh-keygen -Y sign -q -f "$key" -n contract > "$tmp"
          mkdir -p "${memberDirOf "$user"}"
          printf '%s %s\n' "$rev" "$content" > "${revisionOf "$user"}"
          printf '%s\n' "$serial" > "${serialOf "$user"}"
          mv "$tmp" "${signatureOf "$user"}"
          echo "contract-sign: $user publishes $rev (serial $serial) — commit ${memberDirOf "$user"} and push it to main" >&2
        '';
      };
      # contract-verify <src> <user> <allowed-signers-file> [<tree>]: does the source `src` — main's
      # head, as fetched — carry, for `user`, a published revision signed by a key the HOST trusts
      # for that name? And, handed the `tree` fetched at that revision, is it the tree that was
      # signed? Two answers a caller must tell apart, so they exit differently:
      #
      #   0  yes. Prints `<serial> <revision> <content> <key> <governed>`: the serial and the
      #      revision the signature covered, the content hash of the tree it covered — what a
      #      follow is triggered by — the fingerprint of the key that signed it, and what governed
      #      which keys could.
      #   1  no signature for this user: none published, or none by a key trusted for the name.
      #   3  signed, but `tree` differs from what was signed.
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
          [ "$#" -eq 3 ] || [ "$#" -eq 4 ] || {
            echo "usage: contract-verify <src> <user> <allowed-signers> [<tree>]" >&2
            exit 2
          }
          # Absolute before the `cd`, so a caller may hand relative paths.
          src=$(readlink -f "$1")
          user=$2
          tree=''${4:+$(readlink -f "$4")}
          content_hash() { ${contentHashScript} }
          payload() { ${payloadScript} }
          is_revision() { ${isRevisionScript} }
          unsigned() { echo "contract-verify: $*" >&2; exit 1; }
          signers=$(mktemp)
          trap 'rm -f "$signers"' EXIT
          awk -v u="$user" '$1 == u' "$3" > "$signers"
          governed=principal
          if [ ! -s "$signers" ]; then
            governed=any
            awk '$1 == "*"' "$3" > "$signers"
          fi
          [ -s "$signers" ] || unsigned "no key is trusted for $user"
          cd "$src"
          for f in "${signatureOf "$user"}" "${serialOf "$user"}" "${revisionOf "$user"}"; do
            [ -f "$f" ] || unsigned "$user has published no revision here ($f)"
          done
          serial=$(cat "${serialOf "$user"}")
          read -r rev content _ < "${revisionOf "$user"}" || true
          case "$serial" in "" | *[!0-9]*) unsigned "${serialOf "$user"} is not a serial" ;; esac
          is_revision "$rev" || unsigned "${revisionOf "$user"} names no revision"
          case "$content" in *[!0-9a-f]* | "") unsigned "${revisionOf "$user"} carries no content hash" ;; esac
          # ssh-keygen says which key it accepted: `Good "contract" signature for <user> with <type>
          # key <fingerprint>`.
          good=$(payload "$user" "$serial" "$rev" "$content" |
            ssh-keygen -Y verify -f "$signers" -I "$user" -n contract -s "${signatureOf "$user"}") ||
            unsigned "$user's published revision is not signed by a key trusted for $user"
          if [ -n "$tree" ]; then
            actual=$(cd "$tree" && content_hash)
            [ "$actual" = "$content" ] || {
              echo "contract-verify: the tree fetched at $rev is not the tree $user signed (content $actual, signed $content)" >&2
              exit ${toString treeNotSigned}
            }
          fi
          printf '%s %s %s %s %s\n' "$serial" "$rev" "$content" "''${good##* }" "$governed"
        '';
      };
      # contract-publish <private-key>: bring every user's published revision up to date with
      # main. Run in a clone of the users repo — the publisher's own, from CI or a service — it
      # fetches `origin`'s main and publishes each CHANGED USER: one whose rendered index, or the
      # derivation of any home their index publishes (every system, every mode), differs from
      # those at their published revision — the homes judged with every member's PUBLISH FILES set
      # aside (`judged_of`) — or whose published revision is not in main's history, or who has
      # none. Everyone else is left where they were. It publishes what main says now rather than
      # what a push said, so a run after any gap catches up, a missed run costs nothing, and a
      # second run publishes nothing: a run's own commits change only publish files.
      #
      # For each changed user it evaluates their homes under the Tier-1 posture (`contract-sign`'s
      # IFD check), renders their index, and signs the head revision for them; then it commits
      # every user's `contract.*` files at once and pushes to main. A rendered index that differs
      # from main's is committed first, and THAT commit is the one signed: a follower reads the
      # index out of the revision it builds, so the signed tree must hold it. A changed user whose
      # home does not evaluate, or whose signing fails, is left on their last published revision
      # and named; the others still publish. The publishing happens in a worktree of its own, so
      # the clone's own checkout is never touched.
      #
      # The users repo is read through two flake outputs, the ones `mkContractFleet` emits:
      # `published.<user>`, a member's rendered index, and
      # `contractUsers.<system>.<user>.contractPackages.<mode>`, the homes. The members are the names
      # under `published`.
      #
      # Prints one line per member on stdout, `<user> published|unchanged|failed`, and what it did
      # and why on stderr. Exits:
      #
      #   0  every user is up to date with main: some published, or none needed to.
      #   1  a user failed (named), and every other changed user was published; or main itself
      #      renders no index, and nobody was.
      #   2  cannot publish here: a usage error, not a clone of the users repo, or main refused the
      #      push.
      #   3  `origin` cannot be reached: nothing was published. Run again when it can be.
      #   4  main moved while it ran: nothing was published. Run again, from the new head.
      publish = pkgs.writeShellApplication {
        name = "contract-publish";
        runtimeInputs = runtimeInputs ++ [
          pkgs.nix
          pkgs.jq
          # `cmp`, which judges whether an index or a home changed. Without it every member looks
          # changed, and every run republishes everyone.
          pkgs.diffutils
          sign
        ];
        text = ''
          [ "$#" -eq 1 ] || { echo "usage: contract-publish <private-key>" >&2; exit 2; }
          say() { echo "contract-publish: $*" >&2; }
          [ -r "$1" ] || { say "cannot read the publishing key $1"; exit 2; }
          key=$(readlink -f "$1")
          materialize() { ${materializeScript} }
          ${posture.shellFunctions}
          top=$(git rev-parse --show-toplevel 2>/dev/null) || {
            say "$PWD is not in a clone of the users repo"
            exit 2
          }
          cd "$top"
          git fetch -q origin main || {
            say "cannot reach origin: nothing published; run again when it can be reached"
            exit 3
          }
          base=$(git rev-parse --verify "FETCH_HEAD^{commit}")
          work=$(mktemp -d)
          git worktree prune
          trap 'git worktree remove --force "$work/tree" 2>/dev/null || true; rm -rf "$work"' EXIT
          git worktree add -q --detach "$work/tree" "$base"
          mkdir "$work/trees"

          # The tree of a commit as a follower fetches it, written out once per commit.
          tree_of() {
            [ -d "$work/trees/$1" ] || { mkdir "$work/trees/$1" && materialize "$1" "$work/trees/$1"; }
            echo "$work/trees/$1"
          }
          # evaluate <tree> <output> [<apply>]: a flake output of `tree` as JSON, evaluated under the
          # Tier-1 posture a follower evaluates it under. Nix's complaint is left in $work/err.
          evaluate() {
            local conf
            conf=$(posture_config tier1 "$1" 2>"$work/err") || return 1
            NIX_CONFIG="$conf" nix ${nixArgs} eval --json "path:$1#$2" \
              ''${3:+--apply "$3"} 2>"$work/err" | jq -S .
          }
          # The tree of a commit as a CHANGED USER is judged on: the tree a follower fetches, with
          # the PUBLISH FILES set aside — every member's `contract.*` files dropped, and every
          # member's index taken from main's head. A home whose derivation carries the whole source
          # (a path into it, `self`) changes with any file; a publish changes only publish files, so
          # a publish alone never makes anybody a changed user, and a second run publishes nothing.
          # Whether a user's own index changed is asked of the index itself, below.
          judged_of() {
            local d="$work/judged/$1" f
            if [ ! -d "$d" ]; then
              mkdir -p "$d"
              cp -a "$(tree_of "$1")/." "$d"
              for f in ${lib.escapeShellArgs publishFileNames}; do
                find "$d/${membersDir}" -mindepth 2 -maxdepth 2 -name "$f" -delete 2>/dev/null || true
              done
              (cd "$head" && find ${membersDir} -mindepth 2 -maxdepth 2 -name ${publishedFileName} -print0 2>/dev/null) |
                while IFS= read -r -d "" f; do cp "$head/$f" "$d/$f"; done
            fi
            echo "$d"
          }
          # The derivation of every home `user` publishes in `tree`: forcing it forces the whole
          # home, so an IFD anywhere in it fails here, as in `contract-sign`.
          homes() { # <tree> <user>
            evaluate "$1" contractUsers "systems: builtins.mapAttrs (_: users:
              if users ? \"$2\" then builtins.mapAttrs (_: home: home.drvPath) users.\"$2\".contractPackages
              else null) systems"
          }
          complain() { sed 's/^/    /' "$work/err" | tail -n 15 >&2; }

          head=$(tree_of "$base")
          members=$(evaluate "$head" published builtins.attrNames | jq -r '.[]') || {
            say "main ($base) renders no published indexes:"
            complain
            exit 1
          }
          declare -A status
          changed=()
          for u in $members; do
            case "$u" in "" | *[!a-z0-9_-]*) say "'$u' is not a user name"; status[$u]=failed; continue ;; esac
            if ! evaluate "$head" "published.$u" > "$work/index-$u"; then
              say "$u FAILED: their index does not render, so they stay on their published revision:"
              complain; status[$u]=failed; continue
            fi
            if ! homes "$(judged_of "$base")" "$u" > "$work/homes-$u"; then
              say "$u FAILED: a home does not evaluate with import-from-derivation off — a follower could not build it — so they stay on their published revision:"
              complain; status[$u]=failed; continue
            fi
            why=
            if ! named=$(git show "$base:${revisionOf "$u"}" 2>/dev/null); then
              why="they have never published"
            else
              read -r old _ <<<"$named"
              if ! git merge-base --is-ancestor "$old" "$base" 2>/dev/null; then
                why="their published revision $old is not in main's history"
              elif ! git show "$old:${publishedIndexOf "$u"}" 2>/dev/null | jq -S . | cmp -s - "$work/index-$u"; then
                why="their index changed"
              elif ! homes "$(judged_of "$old")" "$u" | cmp -s - "$work/homes-$u"; then
                why="their homes changed"
              fi
            fi
            if [ -n "$why" ]; then
              say "$u changed since their published revision: $why"
              changed+=("$u")
            else
              status[$u]=unchanged
            fi
          done

          cd "$work/tree"
          commit() {
            git -c user.name="$(git config user.name || echo contract-publish)" \
              -c user.email="$(git config user.email || echo contract-publish@localhost)" \
              commit -q -m "$1"
          }
          if [ "''${#changed[@]}" -gt 0 ]; then
            for u in "''${changed[@]}"; do cp "$work/index-$u" "${publishedIndexOf "$u"}"; done
            git add -- "''${changed[@]/#/${membersDir}/}"
            git diff --cached --quiet || commit "publish: render the index of ''${changed[*]}"
            rev=$(git rev-parse HEAD)
            for u in "''${changed[@]}"; do
              if contract-sign "$u" "$key" "$rev" 2>"$work/err"; then
                status[$u]=published
              else
                say "$u FAILED: signing $rev failed, so they stay on their published revision:"
                complain; status[$u]=failed
                # Their index goes back to what it was, so main does not describe a home they
                # never published.
                if git cat-file -e "$base:${publishedIndexOf "$u"}" 2>/dev/null; then
                  git checkout -q "$base" -- "${publishedIndexOf "$u"}"
                else
                  git rm -q -- "${publishedIndexOf "$u"}"
                fi
              fi
            done
          fi
          published=()
          for u in $members; do [ "''${status[$u]}" != published ] || published+=("$u"); done
          if [ "''${#published[@]}" -gt 0 ]; then
            git add -- "''${changed[@]/#/${membersDir}/}"
            commit "publish: ''${published[*]}"
            git push -q origin HEAD:refs/heads/main || {
              git fetch -q origin main || {
                say "cannot reach origin to push: nothing published; run again when it can be reached"
                exit 3
              }
              now=$(git rev-parse FETCH_HEAD)
              if [ "$now" != "$base" ]; then
                say "main moved to $now while publishing: nothing published; run again from the new head"
                exit 4
              fi
              say "origin refused the push to main: nothing published"
              exit 2
            }
            say "published ''${published[*]} at $rev"
          fi
          failed=()
          for u in $members; do
            echo "$u ''${status[$u]}"
            [ "''${status[$u]}" != failed ] || failed+=("$u")
          done
          if [ "''${#failed[@]}" -gt 0 ]; then
            say "failed: ''${failed[*]} — each stays on their last published revision"
            exit 1
          fi
          [ "''${#published[@]}" -gt 0 ] || say "nothing to publish: every user is up to date with main ($base)"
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
    rec {
      # contract-fetch-source <url> <attempts> [<rev>]: fetch the source AS DATA — no flake output
      # is evaluated — and print `{"path": <store path>, "rev": <rev>}`. Fails with `fetchFailed` once
      # `attempts` fetches have failed, five seconds apart, and with 1 for a URL it will not fetch.
      # With `rev`, the source is fetched at that commit rather than at its head — a user's PUBLISHED
      # REVISION — and a source with no commits to name (a `path:` or a tarball) is refused: nothing
      # in it can be published.
      #
      # A fresh fetcher cache per run: Nix answers an unreachable git remote it has cached with the
      # cached ref, a warning and exit 0, so a cached fetch would quietly hand back an old tree and
      # call it current. With nothing cached there is nothing to fall back to; the cost is one full
      # fetch of the source each time. `prefetch`, not `metadata`: with lazy trees the path
      # `metadata` reports is never copied into the store, and every step after this reads the tree
      # as files.
      fetch = pkgs.writeShellApplication {
        name = "contract-fetch-source";
        # `openssh`: git runs `ssh` — or the GIT_SSH_COMMAND a host sets, which names it — for a
        # `git+ssh:` source, and a service's PATH holds none. A walk-up's fetch still never reaches
        # it: the greeter points GIT_SSH_COMMAND at a refusal, which git takes over any `ssh`.
        runtimeInputs = [
          pkgs.nix
          pkgs.git
          pkgs.openssh
          pkgs.jq
          pkgs.coreutils
        ];
        text = ''
          url=$1
          attempts=$2
          rev=''${3:-}
          is_revision() { ${isRevisionScript} }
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
          if [ -n "$rev" ]; then
            is_revision "$rev" || { echo "'$rev' is not a revision" >&2; exit 1; }
            # The same source, at the commit: Nix's own reading of the URL, so a query it carries
            # (`dir=`, say) survives, and a branch it names gives way to the commit.
            url=$(CONTRACT_URL=$url CONTRACT_REV=$rev nix ${nixArgs} eval --impure --raw --expr '
              let r = builtins.parseFlakeRef (builtins.getEnv "CONTRACT_URL"); in
              if builtins.elem r.type [ "git" "github" "gitlab" "sourcehut" ] then
                builtins.flakeRefToString (removeAttrs r [ "ref" ] // { rev = builtins.getEnv "CONTRACT_REV"; })
              else ""') || { echo "cannot read $1 as a source" >&2; exit 1; }
            [ -n "$url" ] || { echo "$1 has no revisions to publish: give a git source's URL" >&2; exit 1; }
          fi
          # A bound on connecting, so an attempt at an unreachable `git+ssh:` host fails in seconds
          # rather than at the kernel's TCP timeout (about two minutes), and `attempts` stays a
          # bound on time. Only when the host sets no ssh command of its own: one it sets is
          # used as it is, so it carries its own ConnectTimeout.
          export GIT_SSH_COMMAND="''${GIT_SSH_COMMAND:-ssh -o ConnectTimeout=15}"
          cache=$(mktemp -d)
          trap 'rm -rf "$cache"' EXIT
          attempt=1
          until meta=$(XDG_CACHE_HOME=$cache nix ${nixArgs} flake prefetch --json --refresh "$url"); do
            if [ "$attempt" -ge "$attempts" ]; then
              echo "cannot reach $url after $attempt attempts" >&2
              exit ${toString fetchFailed}
            fi
            attempt=$((attempt + 1))
            sleep ${toString followPlan.fetchPause}
          done
          src=$(jq -r .storePath <<<"$meta")
          [ -d "$src" ] || { echo "fetched $url but $src is not in the store" >&2; exit 1; }
          got=$(jq -r '.locked.rev // "unknown"' <<<"$meta")
          [ -z "$rev" ] || [ "$got" = "$rev" ] || { echo "fetched $url at $got, not $rev" >&2; exit 1; }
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
      # Exits with `fetchFailed` when the inputs could not be fetched, and 1 for any other refusal —
      # whatever status the host's builder failed with.
      build = pkgs.writeShellApplication {
        name = "contract-build-home";
        # `openssh`: `flake archive` fetches the inputs the source's lock names, `git+ssh:` ones too.
        runtimeInputs = [
          pkgs.nix
          pkgs.git
          pkgs.openssh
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
          nix ${nixArgs} flake archive "$src" >/dev/null || {
            # The same command fails on a source that is no flake at all, or whose lock is incomplete,
            # which fetching again would not change. Asked offline, Nix reads the flake and its lock and
            # fetches nothing, so it tells the two apart.
            nix ${nixArgs} flake metadata --offline "$src" >/dev/null || {
              echo "$src is not a flake with every input locked" >&2
              exit 1
            }
            echo "cannot fetch the inputs $src locks" >&2
            exit ${toString fetchFailed}
          }
          # The posture is ADDED to the caller's NIX_CONFIG, never put in its place, and after it, so
          # the caller cannot loosen it. A caller that withholds the host's credentials — a greeter's
          # walk-up: no netrc, no access tokens — withholds them from this evaluation too, where a
          # `fetchTree` on a scheme the lock allows would otherwise present them.
          caller=''${NIX_CONFIG:-}
          pkg=$(env NIX_CONFIG="$caller"$'\n'"$conf" ${builder} "$src" "$user" "$mode") || exit 1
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

      # contract-activate-home [<user>] <package>: activate a built home and mark the home as
      # running it (`contract-mark-home`) — as the CALLER, or, given a `user`, as that user in a
      # login session (home-manager needs one), which only root can ask. A file a settings app
      # replaced is moved aside rather than failing the activation, and every later one with it.
      # One program for the route's activation and a user's own (`contract-activate-local`), so the
      # two cannot differ in what they run or in the mark they leave.
      activate = pkgs.writeShellApplication {
        name = "contract-activate-home";
        runtimeInputs = [
          pkgs.util-linux
          mark
        ];
        text = ''
          case "$#" in
            2) exec runuser -l "$1" -c "$(printf %q "$0") $(printf %q "$2")" ;;
            1) ;;
            *) echo "usage: contract-activate-home [<user>] <package>" >&2; exit 2 ;;
          esac
          HOME_MANAGER_BACKUP_EXT=contract-backup "$1/activate"
          contract-mark-home "$1"
        '';
      };

      # contract-mark-home [<user>] <package>: say, in the account's home, that it runs `package` —
      # a link at `~/${activeMark}`, made as the caller or, given a `user`, as that user. It is the
      # ACTIVE HOME's one signal, the contract's own: whoever activates a contractPackage through
      # the contract leaves it — the route, activating a home or finding it active already, and a
      # user's local activation (`contract-activate-local`). A home without it has nothing
      # activated in it — wiped, say, on a host whose /home is tmpfs — and a follow restores the
      # last home it rooted.
      mark = pkgs.writeShellApplication {
        name = "contract-mark-home";
        runtimeInputs = [
          pkgs.util-linux
          pkgs.coreutils
        ];
        text = ''
          case "$#" in
            2) exec runuser -l "$1" -c "$(printf %q "$0") $(printf %q "$2")" ;;
            1) ;;
            *) echo "usage: contract-mark-home [<user>] <package>" >&2; exit 2 ;;
          esac
          mkdir -p "$HOME/${builtins.dirOf activeMark}"
          ln -sfn "$1" "$HOME/${activeMark}"
        '';
      };

      # contract-is-active-home <user> <package>: is `package` the account's ACTIVE HOME — the home
      # it runs now, whoever activated it: a follow, a greeter login, or the user themselves through
      # `contract-activate-local`? The active home is the package the contract's mark names
      # (`~/${activeMark}`), and two builds of one home carry the same `activate`, which names its
      # generation — so the package is the active home when the two `activate`s are the same
      # program. Exit 0 if so, 1 if not, or if nothing activated through the contract runs there.
      isActive = pkgs.writeShellApplication {
        name = "contract-is-active-home";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.diffutils
          pkgs.getent
        ];
        text = ''
          home=$(getent passwd "$1" | cut -d: -f6) || exit 1
          active=$(readlink -e "$home/${activeMark}") || exit 1
          cmp -s "$2/activate" "$active/activate"
        '';
      };

      # contract-activate-local <package>: a LOCAL ACTIVATION — the calling user activates a
      # contractPackage they built themselves (`nix build .#contractUsers.<system>.<user>
      # .contractPackages.<mode>`, say, from a users repo's `just live`), before it is published.
      # It runs the package's activation as them and leaves the contract's mark, so a follow that
      # later builds the same home from their publish finds it active already and activates
      # nothing over it. A package whose manifest names another user is refused.
      activateLocal = pkgs.writeShellApplication {
        name = "contract-activate-local";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.jq
          readManifest
          activate
        ];
        text = ''
          [ "$#" -eq 1 ] || { echo "usage: contract-activate-local <package>" >&2; exit 2; }
          pkg=$(readlink -f "$1")
          me=$(id -un)
          [ "$(id -u)" != 0 ] || { echo "contract-activate-local: run it as the user whose home it is, not root" >&2; exit 2; }
          [ -x "$pkg/activate" ] || { echo "contract-activate-local: $1 is not a contractPackage: it has no activate" >&2; exit 1; }
          manifest=$(contract-read-manifest "$pkg/${manifestFileName}") || {
            echo "contract-activate-local: $1 carries no manifest this contract can read" >&2
            exit 1
          }
          owner=$(jq -r .username <<<"$manifest")
          [ "$owner" = "$me" ] || { echo "contract-activate-local: $1 is $owner's home, not $me's" >&2; exit 1; }
          contract-activate-home "$pkg"
          echo "contract-activate-local: $me runs $pkg — a follow of the same home will not activate it again" >&2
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
  #   contract-home-arrival [--stage] <source> <user> <mode> <signers> <tier> <fetch-attempts> [<gate>]
  #   contract-home-arrival --activate-staged <user>
  #
  #   --stage         STAGE the home rather than activate it: build it, root it as the name's
  #                   STAGED HOME beside the one it runs, and record it under `staged/` with its own
  #                   provenance. A follow asked at a login, where a session is about to use the
  #                   home; never with a gate. `--activate-staged` activates it later — the caller
  #                   says when: a moment no session is using the home (ADR-0011).
  #   source          the URL of a git source, fetched as data: main's head for what the user
  #                   published, then the PUBLISHED REVISION it names, which is what is built.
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
  #                   person is waiting at a prompt, whose caller tells them before it tries again.
  #   gate            a program that ADMITS a person whose account the route does not own yet — a
  #                   greeter's. The route asks `<gate> admit <src> <user>` (handing it the route's
  #                   own stdin, which nothing else reads) once the published revision is verified
  #                   and the plan would not refuse it, before anything is built; and `<gate>
  #                   provision <src> <user> <mode>` once the home is built, before it is activated.
  #                   A follow has none: the host's pin realized its account.
  #
  # A staged home is spent once the account runs something at least as new: activating it, or any
  # later activation, removes it, and so does a follow that finds the account already following.
  #
  # The route: [restore the last rooted home, for a follow whose home holds nothing activated] →
  # resolve (fetch the head → verify the published revision → fetch it → check
  # its content hash) → decide, by the plan (./follow-plan.nix: never an older serial than
  # the name was given, never another key than it was pinned to, edge-triggered, the mode still
  # published) → [admit] → build under the tier's posture → GC root → [provision] → activate as the
  # user → program scope → provenance. Every way it declines keeps the home the account has and
  # exits 1, saying why — or `fetchFailed`, when all that failed is a fetch, which a caller may try
  # again; exit 0 means the account runs the user's published revision, newly activated or already. What it remembers per NAME — the serial, the pinned key, the edge key, the
  # GC root, the profile, the provenance — lives under `<stateDir>/<user>`, root's, and outlives the
  # account. The CALLER names that directory, so a follow's state and a greeter's walk-up records
  # (ADR-0031) never share one: a seat that both follows a declared account and greets walk-ups
  # keeps the two apart. With a gate, the serial and pinned key are recorded the moment the gate
  # admits the person — before anything about the account can change — and nothing at all is written
  # for a name the gate does not admit.
  #
  # The derivation carries the route's own resolve step (`passthru.resolve`), for a caller that must
  # look at the published revision before handing the source over — a greeter selecting a mode —
  # so it verifies exactly as the route does, without a second copy of the step.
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
      # contract-resolve-published <url> <user> <signers> <attempts>: the route's first step, and
      # the one a greeter takes before it selects a mode — so the two verify the same way. Fetches
      # main's head as data, verifies `user`'s published revision against `signers`, fetches the
      # source at the published revision it names, and checks that tree is the one signed. Prints
      # `{"path", "rev", "serial", "content", "signer", "governed"}` — the tree at the published
      # revision, and what `contract-verify` answered. Otherwise prints why not, on stdout, for the
      # caller to say in its own words, and exits `fetchFailed` when a fetch is what failed,
      # `treeNotSigned`, `noTrustedSignature`, or 1 for a source it will not fetch.
      resolve = pkgs.writeShellApplication {
        name = "contract-resolve-published";
        runtimeInputs = [
          pkgs.jq
          pkgs.coreutils
          pkgs.findutils
          pkgs.gnused
          tools.verify
          home.fetch
        ];
        text = ''
          url=$1
          user=$2
          signers=$3
          attempts=$4
          head=$(contract-fetch-source "$url" "$attempts") || {
            status=$?
            echo "cannot reach $url"
            exit "$status"
          }
          headPath=$(jq -r .path <<<"$head")
          headRev=$(jq -r .rev <<<"$head")
          verified=$(contract-verify "$headPath" "$user" "$signers") || {
            echo "$headRev carries no signature by a key trusted for $user"
            exit ${toString noTrustedSignature}
          }
          read -r serial rev content signer governed <<<"$verified"
          tree=$(contract-fetch-source "$url" "$attempts" "$rev") || {
            status=$?
            echo "cannot fetch $user's published revision $rev from $url"
            exit "$status"
          }
          path=$(jq -r .path <<<"$tree")
          # The signature was verified above, over this content hash; the tree fetched at the
          # revision is checked against it by the hash's one owner, rather than by verifying again.
          content_hash() { ${contentHashScript} }
          [ "$(cd "$path" && content_hash)" = "$content" ] || {
            echo "$user's published revision $rev is not the tree $user signed"
            exit ${toString treeNotSigned}
          }
          jq -nc --arg path "$path" --arg rev "$rev" --argjson serial "$serial" --arg content "$content" \
            --arg signer "$signer" --arg governed "$governed" '{ $path, $rev, $serial, $content, $signer, $governed }'
        '';
      };
      # The programs the host allows that its nixpkgs has a package for: an unknown name is dropped.
      programs = lib.filter (n: pkgs ? ${n}) allowedPrograms;
      # Program scope's policy, as data the route reads after each build: the host's OWN package
      # for every program it allows. Intersected with the home's manifest at runtime, because the
      # manifest is only known once the home is built.
      policy = pkgs.writeText "contract-policy.json" (
        builtins.toJSON (lib.genAttrs programs (n: "${pkgs.${n}}"))
      );
      # This host's TERMS, as far as they are fixed when the route is built: its builder and the
      # programs its policy allows, as SETTINGS (./follow-plan.nix, the edge key). The posture joins
      # them at runtime, once the arrival's tier is known. No store path of the route's own tools
      # or the policy's packages is among them, so a nixpkgs bump leaves them as they were; a
      # builder the host supplies is named by its own path, which is the host's to keep still.
      terms = {
        builder = if homeBuilder == null then "default" else "${homeBuilder}";
        inherit programs;
      };
      # The STAGES the route reports (`progress <stage>`, CONTRACT_REPORT_FD), each with what a
      # person waiting on it reads while it runs. The one list: the route reports from it, and a
      # greeter's broker shows it (../greeter/bind.nix, ../greeter.nix).
      stages = {
        verifying = "verifying your publish";
        building = "building your home";
        provisioning = "setting up your account";
        activating = "activating your home";
      };
      # A stage's name, as the script reports it: one the list carries, or an eval error.
      stage =
        name:
        assert lib.assertMsg (stages ? ${name}) "follow: no route stage '${name}'";
        name;
      # …and why it declines, as one of the causes a follow's status has words for.
      inherit (followStatus) cause;
    in
    pkgs.writeShellApplication {
      name = "contract-home-arrival";
      passthru = { inherit resolve terms stages; };
      runtimeInputs = [
        pkgs.nix
        pkgs.jq
        pkgs.coreutils
        pkgs.findutils
        pkgs.util-linux
        pkgs.getent
        resolve
        (published.mkIndexReader pkgs)
        (followPlan.mkPlanner pkgs)
        home.build
        home.activate
        home.isActive
        home.mark
      ];
      text = ''
        usage() {
          echo "usage: contract-home-arrival [--stage] <source> <user> <mode> <signers> <tier> <fetch-attempts> [<gate>]" >&2
          echo "       contract-home-arrival --activate-staged <user>" >&2
          exit 2
        }
        say() { echo ${lib.escapeShellArg logName}"[$user]: $*" >&2; }
        # What the route REPORTS, for a caller that asked to hear it on a descriptor of its own (a
        # greeter's bind helper, whose broker shows it to the person waiting): `progress <stage>` as
        # each stage begins, and `cause <cause>` (./follow-status.nix) then `refused <reason>` once,
        # when it declines; and to a follow, `applied` once it has activated a staged home, and
        # `first-home` once it has activated an account's first home. The journal still gets the whole
        # story, through `say`.
        report() {
          if [ -n "''${CONTRACT_REPORT_FD:-}" ]; then
            { echo "$*" >&"$CONTRACT_REPORT_FD"; } 2>/dev/null || true
          fi
        }
        progress() { report progress "$1"; }
        # The name becomes a state path, and a greeter's walk-up typed it: a plain name or none.
        named() {
          case "$user" in
            "" | .* | -* | *[!A-Za-z0-9._-]*)
              say "'$user' is not an account name a home can arrive for"
              report refused "'$user' is not an account name a home can arrive for"
              exit 2
              ;;
          esac
          state=${lib.escapeShellArg stateDir}/$user
        }
        # PROVENANCE: what a home is, one record per home — the active home's at `$state/provenance`,
        # a staged home's at `$state/staged/provenance` — as `rev=`, `mode=` and `package=` lines.
        # One writer and one reader, so the two cannot disagree on the format.
        write_provenance() { # <file> <rev> <mode> <package>
          printf 'rev=%s\nmode=%s\npackage=%s\n' "$2" "$3" "$4" > "$1"
        }
        read_provenance() { # <file>: sets rev, mode and pkg
          local field value
          while IFS='=' read -r field value; do
            case "$field" in
              rev) rev=$value ;;
              mode) mode=$value ;;
              package) pkg=$value ;;
            esac
          done < "$1"
        }
        # Until a gate has admitted the person, a refusal is a refusal of THEM: nothing about them
        # was checked, provisioned or built.
        admitted=
        decline() { # <status> <cause> <why>
          local status=$1 cause=$2
          shift 2
          if [ "$admitted" = no ]; then
            say "$* — refusing $user before admitting them"
          else
            say "$* — keeping the current home"
          fi
          report cause "$cause"
          report refused "$*"
          exit "$status"
        }
        keep() { decline 1 "$@"; } # <cause> <why>

        # 6. PROGRAM SCOPE (ADR-0016): when the host allows a set, the profile is the plan's — the
        #    host's own packages for the programs the home `$1` declares AND the host allows.
        #    Applied after every activation, and again whenever the account already runs the home:
        #    the edge key holds the programs the policy allows, not the store paths of the host's
        #    packages for them, so a host that moved its nixpkgs re-activates nothing, and this is
        #    where its new packages reach the account.
        scope_profile() {
          scope=$(contract-follow-plan scope ${policy} "$1/${manifestFileName}") ||
            keep ${cause "error"} "cannot read the manifest of $1"
          if [ "$scope" != null ]; then
            rm -rf "$state/profile" && mkdir -p "$state/profile/bin"
            while read -r p; do
              [ -n "$p" ] || continue
              for b in "$p"/bin/*; do [ -e "$b" ] && ln -sf "$b" "$state/profile/bin/"; done
            done < <(jq -r '.[]' <<<"$scope")
            runuser -l "$user" -c "ln -sfn $state/profile \$HOME/.nix-profile"
          fi
        }

        # ACTIVATE a built home — steps 5 to 7, the same for a home built now and one staged before:
        # root it as the account's home, activate it as the user unless it is the account's active
        # home already, apply program scope, and record what the account runs. Whatever was staged
        # for the name is spent: the account runs something at least as new.
        activate() {
          local pkg=$1 key=$2 rev=$3 mode=$4 already=
          mkdir -p "$state"
          nix-store --realise "$pkg" --add-root "$state/${rootedHome}" >/dev/null

          # 5. ACTIVATE as the user — unless the package is the account's ACTIVE HOME already: the
          #    user activated the same home themselves before publishing it, or only this host's
          #    terms or the edge key's spelling moved and the build came out the same. Activating it
          #    again would change nothing the account runs.
          if contract-is-active-home "$user" "$pkg"; then
            already=1
            contract-mark-home "$user" "$pkg"
          else
            contract-activate-home "$user" "$pkg" || keep ${cause "activate"} "the activation of $rev failed"
          fi

          scope_profile "$pkg"

          # 7. PROVENANCE — the replacement for what the host's lock used to say about a home.
          printf '%s' "$key" > "$state/${activatedKey}"
          write_provenance "$state/provenance" "$rev" "$mode" "$pkg"
          rm -rf "$state/staged"
          if [ -n "$already" ]; then
            say "already following $rev ($mode): $pkg is the active home"
          else
            say "activated $rev ($mode): $pkg"
          fi
        }

        # --activate-staged <user>: activate the home a login staged for `user`, if there is one —
        # nothing is fetched, verified or built: that was done when it was staged. The caller says
        # when (ADR-0011): a moment no session is using the home.
        if [ "''${1:-}" = --activate-staged ]; then
          [ "$#" -eq 2 ] || usage
          user=$2
          named
          if [ ! -e "$state/staged/key" ]; then
            say "nothing staged"
            exit 0
          fi
          progress ${stage "activating"}
          read_provenance "$state/staged/provenance"
          activate "$pkg" "$(cat "$state/staged/key")" "$rev" "$mode"
          report applied
          exit 0
        fi

        # --stage: a login's arrival, which builds and roots the home and STAGES it rather than
        # activating it under the session that is starting (ADR-0011).
        stage=false
        if [ "''${1:-}" = --stage ]; then
          stage=true
          shift
        fi
        [ "$#" -eq 6 ] || [ "$#" -eq 7 ] || usage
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
        # Nothing is written under the name's state until the name is admitted: read, not created.
        named
        admitted=''${gate:+no}
        # A greeter's arrival never stages: the person is at the prompt, and no session runs yet.
        [ -z "$gate" ] || [ "$stage" = false ] || usage

        homeDir=$(getent passwd "$user" | cut -d: -f6 || true)
        active() { [ -n "$homeDir" ] && [ -L "$homeDir/${activeMark}" ]; }

        # 0. RESTORE, for a follow: an account whose home has no active-home mark — nothing
        #    activated in it: a /home on tmpfs, after a reboot — gets back the home the route last
        #    ROOTED for the name, before and whatever the fetch below does, so an offline boot or an
        #    unreachable source still leaves the user their last home. The follow then goes on as
        #    ever, and a newer published
        #    revision replaces it. With no state for the name — the host did not persist the state
        #    directory — there is nothing to restore, and the home stays empty until a follow
        #    succeeds. A greeter's walk-up gets no restore: nobody is admitted until the fetched tree
        #    says who they are, and a seat that greets walk-ups persists their homes. A login's follow
        #    restores too, though it stages what it builds: a home with nothing activated in it holds
        #    nothing a starting session could be using. A home that was rooted and never activated is
        #    no last home: it is this follow's to build and activate, as the account's first.
        has_home() { ${hasHome "$homeDir" "$state"}; }
        if [ -z "$gate" ] && [ -n "$homeDir" ] && ! active && has_home && [ -x "$state/${rootedHome}/activate" ]; then
          last=$(readlink -f "$state/${rootedHome}")
          if contract-activate-home "$user" "$last"; then
            if [ -d "$state/profile" ]; then
              runuser -l "$user" -c "ln -sfn $state/profile \$HOME/.nix-profile"
            fi
            say "restored the last rooted home $last"
          else
            say "could not restore the last rooted home $last"
          fi
        fi

        # Everything ON THIS HOST that decides what is built from a verified tree, as settings: the
        # builder, the programs the program-scope policy allows, and the posture of the tier this
        # arrival is given (./posture.nix). Part of the edge key, so a host that changes any of them
        # rebuilds the home under the new terms rather than keeping one built under the old — and a
        # host that only moves its nixpkgs does not. A tier with no posture builds nothing, so it
        # is refused here, before anything is fetched.
        settings=$(posture_settings "$tier") || keep ${cause "error"} "$tier is not a tier a home is built at"
        terms=$(jq -c --arg posture "$settings" '. + { $posture }' <<<${lib.escapeShellArg (builtins.toJSON terms)})

        # 1. RESOLVE the user's published revision: fetch main's head as data, verify the user's
        #    published revision against the keys that govern this name, fetch the source at the
        #    revision it names, and check that tree is the one that was signed — each at most
        #    `attempts` times; the next try is the caller's. A commit nobody signed publishes
        #    nothing, so it never fails this; an unsigned publish, or a tree other than the one
        #    signed, is never built.
        progress ${stage "verifying"}
        resolved=$(contract-resolve-published "$url" "$user" "$signers" "$attempts") || {
          case "$?" in
            ${toString fetchFailed}) decline ${toString fetchFailed} ${cause "fetch"} "$resolved" ;;
            ${toString treeNotSigned}) keep ${cause "tampered"} "$resolved" ;;
            ${toString noTrustedSignature}) keep ${cause "unsigned"} "$resolved" ;;
            *) keep ${cause "error"} "$resolved" ;;
          esac
        }
        src=$(jq -r .path <<<"$resolved")
        rev=$(jq -r .rev <<<"$resolved")
        serial=$(jq -r .serial <<<"$resolved")
        content=$(jq -r .content <<<"$resolved")
        signer=$(jq -r .signer <<<"$resolved")
        governed=$(jq -r .governed <<<"$resolved")

        # 3. DECIDE. Whether this arrival activates, is already current, or keeps the home — and
        #    why — is the plan's (./follow-plan.nix), a pure function of what was gathered here:
        #    what was signed, its serial and who signed it, the mode, this host's terms, what the
        #    name was given before, and whether the tree still publishes the mode, asked of the
        #    index through its owner (./published.nix) so the version gate a host puts on its
        #    pinned index holds for a fetched one too. An account that does not exist — a walk-up
        #    not provisioned yet, or deleted since — runs no home, whatever was activated for the
        #    name before; the serial and key it was given stand. Nor does one whose home has nothing
        #    activated in it, which no restore above gave back. And an account with no home here at
        #    all (`hasHome`) is getting its FIRST one.
        activated=$(cat "$state/${activatedKey}" 2>/dev/null || true)
        id -u "$user" >/dev/null 2>&1 || activated=
        active || activated=
        firstHome=true
        if has_home; then firstHome=false; fi
        noHome=$(contract-index-publishes "$src/${publishedIndexOf "$user"}" "$system" "$mode" 2>&1) && noHome=
        plan=$(jq -n \
          --arg user "$user" --arg mode "$mode" --arg content "$content" --argjson serial "$serial" \
          --arg signer "$signer" --arg governed "$governed" \
          --argjson terms "$terms" \
          --argjson recordedSerial "$(cat "$state/serial" 2>/dev/null || echo 0)" \
          --arg activated "$activated" \
          --arg recordedKey "$(cat "$state/key" 2>/dev/null || true)" \
          --arg staged "$(cat "$state/staged/key" 2>/dev/null || true)" \
          --argjson stage "$stage" \
          --argjson firstHome "$firstHome" \
          --arg noHome "$noHome" \
          '{ $user, $mode, $content, $serial, $signer, $governed, $terms, $stage, $firstHome,
             recorded: {
               serial: $recordedSerial,
               activated: (if $activated == "" then null else $activated end),
               key: (if $recordedKey == "" then null else $recordedKey end),
               staged: (if $staged == "" then null else $staged end) },
             noHome: (if $noHome == "" then null else $noHome end) }' |
          contract-follow-plan decide) || keep ${cause "error"} "cannot decide on $rev"
        key=$(jq -r .key <<<"$plan")
        action=$(jq -r .action <<<"$plan")
        [ "$action" != keep ] || keep "$(jq -r .cause <<<"$plan")" "$rev $(jq -r .reason <<<"$plan")"
        # What the name is held to from now on (ADR-0031): the serial it was given, and the key it is
        # pinned to. Recorded before anything about the account can change — with a gate, as soon
        # as it admits the person; without one, once the home is activated or staged: a staged
        # publish is one the host has seen, so nothing older is built after it.
        record() {
          mkdir -p "$state"
          printf '%s\n' "$serial" > "$state/serial"
          p=$(jq -r '.pin // empty' <<<"$plan")
          if [ -n "$p" ]; then printf '%s\n' "$p" > "$state/key"; fi
        }

        # PROVISION, when there is a gate: realize the account the home is activated into. Once per
        # arrival, whichever way it goes on from here: the account already runs the published
        # revision, or a home was just built for it.
        provision() {
          if [ -n "$gate" ]; then
            progress ${stage "provisioning"}
            "$gate" provision "$src" "$user" "$mode" || keep ${cause "error"} "cannot provision $user"
          fi
        }

        # 3b. ADMIT, when there is a gate: the tree is published, by a key the name may be held to,
        #     and no older than the name has had — only now is the person asked who they are, and
        #     still before any of their Nix is built.
        if [ -n "$gate" ]; then
          "$gate" admit "$src" "$user" <&3 || {
            say "$rev: $user is not admitted"
            report refused "$user is not admitted"
            exit 1
          }
          admitted=yes
          record
        fi
        exec 3<&-

        if [ "$action" = following ]; then
          provision
          if [ -e "$state/${rootedHome}" ]; then scope_profile "$state/${rootedHome}"; fi
          record
          # The account runs the published revision: a home staged before it is stale, never to be
          # activated over it.
          rm -rf "$state/staged"
          say "already following $rev ($mode)"
          exit 0
        fi
        if [ "$action" = staged ]; then
          say "already staged $rev ($mode)"
          exit 0
        fi

        # 4. BUILD under the tier's posture, and root the home against garbage collection: as the
        #    account's home, or — at a login — as its STAGED home, beside the one it runs.
        progress ${stage "building"}
        pkg=$(contract-build-home "$src" "$user" "$mode" "$tier") || {
          [ "$?" = ${toString fetchFailed} ] || keep ${cause "build"} "the build of $rev failed"
          decline ${toString fetchFailed} ${cause "inputs"} "cannot fetch the inputs $rev locks"
        }
        # A first home is one until the account has another: the user may have activated one
        # themselves while this was building, and then a session may be using it.
        if [ "$firstHome" = true ] && active; then
          firstHome=false
          if [ "$stage" = true ]; then action=stage; fi
        fi
        # A home the account already runs is not staged: there is nothing to activate later, and
        # the activation below records it without activating it.
        if [ "$action" = stage ] && ! contract-is-active-home "$user" "$pkg"; then
          rm -rf "$state/staged"
          mkdir -p "$state/staged"
          nix-store --realise "$pkg" --add-root "$state/staged/home" >/dev/null
          # The staged home's own provenance, where the active home's is not: staged is not active.
          write_provenance "$state/staged/provenance" "$rev" "$mode" "$pkg"
          # Last, so a staged home is never half-recorded: this is what says one is staged.
          printf '%s' "$key" > "$state/staged/key"
          record
          say "staged $rev ($mode): $pkg — it is activated when no session is using the home"
          exit 0
        fi
        mkdir -p "$state"
        nix-store --realise "$pkg" --add-root "$state/${rootedHome}" >/dev/null

        # 4b. PROVISION, when there is a gate: the account the home is activated into, realized
        #     only once there is a home to activate, so a failed build leaves it as it was.
        provision

        # 5–7. ACTIVATE, apply program scope, record provenance — and what the name is held to from
        #      now on.
        progress ${stage "activating"}
        activate "$pkg" "$key" "$rev" "$mode"
        record
        if [ -z "$gate" ] && [ "$firstHome" = true ]; then report first-home; fi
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
      # Whether a greeter on this host shows how far along a first home is, and so needs Nix's log.
      logProgress,
      # Whether the account's desktop is told what a follow of its home is doing.
      notify,
    }:
    let
      unit = unitOf "stage" username;
      # The other two moments' units: the user's own `contract-follow`, and the last logout.
      nowUnit = unitOf "now" username;
      logoutUnit = unitOf "logout" username;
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
      # What it adds is WHEN the home is activated (ADR-0011), by the moment it is asked at:
      #
      #   stage   boot and login: build and stage the published home, or activate it at once when it
      #           is the account's FIRST (./follow-plan.nix); then activate the staged home
      #           if no session of the user's is open — so at boot, and after a login that has
      #           already ended. When the follow fails — the source unreachable at boot, say — a home
      #           staged before is activated all the same: it was verified when it was staged.
      #   now     `contract-follow`: the user asked, so the home is activated now, session or not —
      #           and when the follow fails, the home staged before is, which is still a failed follow:
      #           there may be a newer one.
      #   logout  a session closed: activate the staged home if it was the last one.
      #
      # The three share the follow's state, so they run one at a time, in the order they were asked.
      # Each says what it is doing in the account's one status record (./follow-status.nix), once it
      # has the lock; `settle <moment>`, every unit's ExecStopPost, finishes the record of one that was
      # killed, and takes no lock: the next follow may already hold it. A logout begins no record with
      # nothing staged, nor while a failed fetch waits to be tried again: that is still what there is
      # to say of the account's home. It leaves the last follow's standing.
      #
      # A `stage` whose FETCH failed is tried again, because nobody is there to ask again: a machine
      # that booted before its network would otherwise keep an old home until the next boot or login.
      # systemd does it — the unit is restarted on `fetchFailed` and nothing else, on the schedule of
      # ./follow-plan.nix — so nothing holds the lock meanwhile, and a login's start during a wait
      # runs at once. The script keeps the bound, since systemd's own (`StartLimit*`) would count and
      # refuse logins too: at the last restart it says it gave up and exits 1. `now` never retries:
      # the user asked, so they are told, and ask again.
      follow = pkgs.writeShellApplication {
        name = unit;
        runtimeInputs = [
          (mkHomeArrival pkgs {
            inherit homeBuilder allowedPrograms;
            logName = "contract-follow";
            inherit stateDir;
          })
          status.recorder
          status.reader
          pkgs.systemd
          pkgs.util-linux
          pkgs.coreutils
          pkgs.getent
        ];
        text = ''
          args=(${
            lib.escapeShellArgs [
              url
              username
              mode
              "${signersFile}"
              "tier1"
              (toString fetchAttempts)
            ]
          })
          user=${lib.escapeShellArg username}
          state=${stateDir}/$user
          say() { echo "contract-follow[$user]: $*" >&2; }
          # A status nobody could write never costs the follow.
          record() { contract-follow-record "$user" "$@" || say "could not record the follow's status"; }
          if [ "''${1:-}" = settle ]; then
            record settle
            [ "''${2:-}" != stage ] || rm -f "$state/${progressLog}"
            exit 0
          fi
          mkdir -p ${runDir}
          exec 9>"${runDir}/$user.lock"
          flock 9
          # Is a session of the user's open — one they log in to? Not their manager's own (the
          # account lingers, so it is up from boot), nor one that is closing.
          in_session() {
            local s
            for s in $(loginctl show-user "$user" -p Sessions --value 2>/dev/null || true); do
              case "$(loginctl show-session "$s" -p Class --value 2>/dev/null || true)" in
                user*) [ "$(loginctl show-session "$s" -p State --value 2>/dev/null || true)" = closing ] || return 0 ;;
              esac
            done
            return 1
          }
          # arrive <args>: run the route, recording what it reports as it goes. Told when the route is
          # over rather than waiting for the pipe to close, which a service the home started may hold.
          arrive() {
            local status=0 recorder
            exec 8> >(
              while read -r what arg; do
                case "$what" in
                  progress) record stage "$arg" ;;
                  cause) record cause "$arg" ;;
                  applied) record applied ;;
                  first-home) if in_session; then record in-session; fi ;;
                  over) break ;;
                esac
              done
            )
            recorder=$!
            CONTRACT_REPORT_FD=8 contract-home-arrival "$@" 9>&- || status=$?
            echo over >&8 || true
            exec 8>&-
            wait "$recorder" || true
            return "$status"
          }
          finish() { # <status> [<how it ended, when it failed>]
            if [ "$1" = 0 ]; then record end "done"; else record end "''${2:-failed}"; fi
            exit "$1"
          }
          status=0
          case "''${1:-}" in
            now)
              record begin
              arrive "''${args[@]}" || status=$?
              if [ "$status" != 0 ] && [ -e "$state/staged/key" ]; then
                arrive --activate-staged "$user" || say "the staged home could not be activated"
              fi
              # What the user asked for is not tried again, but a boot's or a login's follow may be.
              if [ "$status" = ${toString fetchFailed} ] &&
                [ "$(systemctl show -P SubState ${unit}.service)" = auto-restart ]; then
                finish "$status" retrying
              fi
              finish "$status"
              ;;
            stage)
              record begin
              ${lib.optionalString logProgress ''
                # A FIRST home is one somebody may be waiting for at the greeter, which reads how far
                # along it is from Nix's log. Any other follow keeps none: a build may say a great deal.
                home=$(getent passwd "$user" | cut -d: -f6)
                if ! ${hasHome "$home" "$state"}; then
                  mkdir -p "$state"
                  install -m 600 /dev/null "$state/${progressLog}"
                  export NIX_CONFIG="''${NIX_CONFIG:-}"$'\n'"json-log-path = $state/${progressLog}"
                fi
              ''}
              arrive --stage "''${args[@]}" || status=$?
              rm -f "$state/${progressLog}"
              # A staged home that would not activate fails the follow, but never hides that the fetch
              # failed first: that is what is tried again.
              if ! in_session; then
                arrive --activate-staged "$user" || [ "$status" != 0 ] || status=1
              fi
              [ "$status" = ${toString fetchFailed} ] || finish "$status"
              # Which try this was: 0 for the first of a boot's or a login's, one more for each since.
              retries=$(systemctl show -P NRestarts ${unit}.service)
              if [ "$retries" -ge "$CONTRACT_FOLLOW_RETRIES" ]; then
                say "the fetch still fails after $retries retries — gave up until the next boot, login or contract-follow"
                finish 1
              fi
              case "$retries" in
                0) say "the fetch failed — trying again now" ;;
                1) say "the fetch failed again — still trying, less and less often, without saying so each time" ;;
              esac
              finish "$status" retrying
              ;;
            logout)
              # The session that closed may take a moment to say so.
              for _ in 1 2 3 4 5; do
                if ! in_session; then
                  if [ -e "$state/staged/key" ] && ! contract-follow-status --retrying "$user"; then
                    record begin
                  fi
                  arrive --activate-staged "$user" || status=$?
                  finish "$status"
                fi
                sleep 1
              done
              say "a session is still open — the staged home waits for the last one to close"
              ;;
            *)
              echo "usage: ${unit} stage|now|logout|settle <moment>" >&2
              exit 2
              ;;
          esac
        '';
      };
      # One unit per moment, each a oneshot that runs `follow` for it.
      followUnit = description: moment: {
        inherit description;
        restartIfChanged = false;
        # Every start is somebody asking — boot, a login, a logout, a user's `contract-follow` — or a
        # retry, which the follow bounds itself. systemd's start rate limit counts both alike: left
        # on, a user who asks a few times in quick succession, or logs in while a follow is being
        # retried, would find the unit refusing to start.
        startLimitIntervalSec = 0;
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${lib.getExe follow} ${moment}";
          # However the follow ended, killed included; and never what fails it.
          ExecStopPost = "-${lib.getExe follow} settle ${moment}";
          # A follow CANNOT HANG: a start joins the one running, and the moments wait on each other,
          # so a fetch that never answers or an evaluation that never ends would hold every later
          # follow behind it. Long enough for a first build of a whole home from source; past it the
          # follow is killed and is a failed follow, like any other.
          TimeoutStartSec = followTimeout;
        };
      };
      status = followStatus.mkStatus pkgs {
        inherit runDir stateDir;
        unitPrefix = unitPrefix.stage;
      };
      # `contract-follow [user]`: follow now, and activate what was published. A user may start
      # their OWN follow (the polkit rule below), so seeing a published change needs neither sudo
      # nor a logout. When it fails it says why, from the status that very run recorded — systemd's
      # own message only names the unit — or passes on what systemd said, when nothing ran.
      #
      # `contract-follow --status [user]`: what the last follow did or is doing, and whether a home is
      # staged. It works in any session.
      cli = pkgs.writeShellApplication {
        name = "contract-follow";
        runtimeInputs = [
          pkgs.systemd
          pkgs.coreutils
          status.reader
        ];
        text = ''
          case "''${1:-}" in
            --status) exec contract-follow-status "''${2:-$(id -un)}" ;;
            -*)
              echo "usage: contract-follow [--status] [<user>]" >&2
              exit 2
              ;;
          esac
          user=''${1:-$(id -un)}
          unit=${unitPrefix.now}-$user.service
          run() { systemctl show -P InvocationID "$unit" 2>/dev/null || true; }
          # The run to hear about: a new one, or the one already under way, which this start joins.
          before=
          [ "$(systemctl show -P ActiveState "$unit" 2>/dev/null || true)" = activating ] || before=$(run)
          said=$(systemctl start "$unit" 2>&1) && exit 0
          after=$(run)
          why=
          if [ "$after" != "$before" ]; then
            why=$(contract-follow-status --failure "$after" "$user" 2>/dev/null || true)
          fi
          echo "contract-follow: ''${why:-$said}" >&2
          exit 1
        '';
      };
    in
    {
      # BOOT and LOGIN stage the home, and activate it when nobody is using it. Nothing waits on the
      # boot follow, so a slow build never holds up the machine. LOGIN's trigger is `loginTrigger`
      # below, a PAM session hook: the lingering manager is up from boot, so nothing about the
      # user's own manager marks a login.
      #
      # The one unit that RETRIES a failed fetch, in systemd's default restart mode, so that the boot
      # is released at the first failure and a start during a wait runs at once rather than joining it.
      systemd.services.${unit} =
        let
          inherit (followPlan) retrySchedule retryLimit;
        in
        lib.recursiveUpdate (followUnit "Follow ${username}'s published home" "stage") {
          wants = [ "network-online.target" ];
          after = [ "network-online.target" ];
          wantedBy = [ "multi-user.target" ];
          environment.CONTRACT_FOLLOW_RETRIES = toString (retryLimit retrySchedule);
          serviceConfig = {
            RestartForceExitStatus = fetchFailed;
            RestartSec = retrySchedule.firstSec;
            RestartSteps = retrySchedule.steps;
            RestartMaxDelaySec = retrySchedule.maxSec;
          };
        };
      # The LAST LOGOUT activates what a login staged; `loginTrigger` asks at every session close.
      systemd.services.${logoutUnit} =
        followUnit "Activate ${username}'s staged home once no session uses it" "logout";
      # ON DEMAND activates now, and a user may ask for themselves and nobody else. polkit is what
      # lets an unprivileged user start one unit and no other (ADR-0011).
      systemd.services.${nowUnit} = followUnit "Follow ${username}'s published home now" "now" // {
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
      };
      security.polkit.enable = lib.mkDefault true;
      security.polkit.extraConfig = ''
        polkit.addRule(function (action, subject) {
          if (action.id == "org.freedesktop.systemd1.manage-units" &&
              action.lookup("unit") == "${nowUnit}.service" &&
              action.lookup("verb") == "start" &&
              subject.user == "${username}") {
            return polkit.Result.YES;
          }
        });
      '';
      environment.systemPackages = [ cli ];
      # Where the follow says what it is doing, there before the first one so it can be watched.
      systemd.tmpfiles.rules = [
        "d ${runDir} 0755 root root -"
        "d ${runDir}/${username} 0755 root root -"
      ];
      # The DESKTOP is told by a service of the user's own that starts with their graphical session,
      # rather than by the follow, which often starts before anything can show a notification. It
      # only reads the status, so nothing waits on it and nothing depends on it.
      systemd.user.services = lib.mkIf notify {
        "contract-follow-notify-${username}" = {
          description = "Say what is happening to ${username}'s published home";
          wantedBy = [ "graphical-session.target" ];
          partOf = [ "graphical-session.target" ];
          after = [ "graphical-session.target" ];
          # Every user's manager has the unit; one account is told.
          unitConfig.ConditionUser = username;
          serviceConfig.ExecStart = lib.getExe status.notifier;
        };
      };
      # The home's user services must outlive the activation's login session, which a follow at boot
      # opens with nobody logged in (ADR-0011).
      users.users.${username}.linger = true;
    };

  # LOGIN and LOGOUT, two of the follow's moments (ADR-0011): a NixOS module that asks for an
  # account's follow each time a session opens for it — which stages the home — and asks for its
  # staged home to be activated each time one closes, which happens once the last one has. A module
  # rather than part of `followConfig` because it extends every PAM service's options — which only a
  # module can declare — so that it reaches whatever opens a session: SSH, a console login, a
  # display manager.
  #
  # The hook is TWO PAM session rules per service, for every followed account on the host: every
  # bind imports this module, and its `key` makes the module system keep one copy. They sit on every
  # service that opens a systemd session (`startSession`), `optional` so they can never refuse a
  # login, and they only ENQUEUE a unit (`--no-block`): a session never waits on a fetch, a build or
  # an activation. Both run once logind knows the session — opened, or released — so the logout's
  # unit sees the session closing. Not the user's own manager: the account lingers
  # (`followConfig`), so its manager is up from boot and a later login never starts it.
  loginTrigger = {
    key = "host-user-contract/follow/login-trigger";
    imports = [
      (
        { config, pkgs, ... }:
        let
          followed = followedOf config;
          pamExec = "${config.security.pam.package}/lib/security/pam_exec.so";
          # ask <unit prefix>: enqueue `<prefix>-$PAM_USER` for a followed account.
          #
          # A LOGIN'S FOLLOW STARTS THE RETRIES AFRESH: it says that it tries again, and does so at
          # once. systemd counts a start that cuts a wait short as one more retry, on the schedule
          # already under way, but a `restart` of a unit that waits — nothing is running, so nothing
          # is stopped — as the first try of a new one. A follow already running is joined, never
          # stopped, and only its count is reset.
          ask = pkgs.writeShellApplication {
            name = "contract-follow-session";
            runtimeInputs = [ pkgs.systemd ];
            text = ''
              case "''${PAM_USER:-}" in
                ${lib.concatMapStringsSep " | " lib.escapeShellArg followed}) ;;
                *) exit 0 ;;
              esac
              unit=$1-$PAM_USER.service
              verb=start
              if [ "$1" = ${unitPrefix.stage} ]; then
                if [ "$(systemctl show -P SubState "$unit" || true)" = auto-restart ]; then
                  verb=restart
                else
                  systemctl --no-ask-password reset-failed "$unit" || true
                fi
              fi
              exec systemctl --no-ask-password "$verb" --no-block "$unit"
            '';
          };
          rule = config: type: prefix: offset: {
            control = "optional";
            modulePath = pamExec;
            args = [
              "quiet"
              "type=${type}"
              (lib.getExe ask)
              prefix
            ];
            # Once the session is registered with logind, and once it is released.
            order = config.rules.session.systemd.order + offset;
          };
        in
        {
          options.security.pam.services = lib.mkOption {
            type = lib.types.attrsOf (
              lib.types.submodule (
                { config, ... }:
                {
                  config.rules.session = lib.mkIf (config.startSession && followed != [ ]) {
                    contract-follow = rule config "open_session" unitPrefix.stage 10;
                    contract-follow-logout = rule config "close_session" unitPrefix.logout 11;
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
    fetchFailed
    followedOf
    ;
  inherit (followPlan) fetchPause;
  # What a greeter needs to wait for a declared account's first home (./greeter/first_home.py): the
  # unit that brings it, what it reports and the words for that, where to look, and how long a failed
  # fetch is left alone.
  firstHome = {
    inherit
      runDir
      stateDir
      progressLog
      activeMark
      rootedHome
      activatedKey
      ;
    unitPrefix = unitPrefix.stage;
    inherit (followPlan) fetchPause;
    inherit (followStatus) causes ends;
  };
}
