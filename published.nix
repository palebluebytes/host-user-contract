# The PUBLISHED INDEX and the PUBLISHED REVISION — the single owner of what a published source
# carries and what a signature covers (ADR-0011, ADR-0019). Like ./manifest.nix for the
# contractPackage, this module owns the SCHEMA: the producer renders through it, a bind reads
# through it, and the signing tools hash through it, so no consumer spells a field, a filename or
# the content hash itself.
#
# A published source is a users repo whose member directory `users/<user>/` carries, on main, four
# files beside `identity.json` and `user.nix`:
#
#   published.json     the binding index as DATA — per system, the modes the user runs in, their
#                      parameters, what the user excluded there, and which homes the repo
#                      publishes. A host binds the ACCOUNT from it without evaluating a line of the
#                      user's Nix.
#   contract.revision  the user's PUBLISHED REVISION: the commit a follower builds, and the content
#                      hash of the tree at that commit, `<rev> <content-hash>` on one line.
#   contract.serial    the publish's serial: an integer that only grows, one per publish of this
#                      user.
#   contract.sig       an SSH signature (namespace `contract`, principal = the username) over the
#                      user, the serial, the revision and its content hash. What a follower verifies
#                      before it fetches the revision; the serial is what lets it refuse an OLDER
#                      publish.
#
# The last three NAME the published revision: they live on main's head, and they change only when
# this user publishes. A commit nobody signed leaves every user's published revision where it was,
# and one user's publish leaves every other user's.
#
# The index holds no store path. A home is never named by it: a follower builds the home from the
# published revision it verified, so publishing builds nothing and the index cannot disagree with
# a home.
{
  lib,
  manifest,
  # The mode registry (./modes.nix), whose `options` are a mode's parameters and their defaults.
  modeRegistry,
  # The identity file's name, from its owner (./identity-json.nix).
  identityFile,
}:
let
  inherit (manifest) contractVersion versionsCompatible;

  fileName = "published.json";
  sigFileName = "contract.sig";
  serialFileName = "contract.serial";
  revisionFileName = "contract.revision";

  # The directory the member directories lie in, and the member directory of `user`, both relative
  # to a published source's root. A source is laid out as `mkMembers` reads it, so a host finds a
  # person where the producer found them.
  membersDir = "users";
  memberDirOf = user: "${membersDir}/${user}";

  # The PUBLISH FILES: what a publish writes in a member's directory, and nothing else does. A
  # publisher never counts a change to them as a change to a user (`contract-publish`).
  publishFileNames = [
    fileName
    revisionFileName
    serialFileName
    sigFileName
  ];

  # THE VERSION GATE, as the message it refuses with — or null when `raw` is on this contract's
  # line. One spelling for the eval-time read (`readPublished`) and the runtime one (`whyNoHome`),
  # so a host refuses a pinned index and a followed one in the same words.
  versionProblem =
    raw:
    if raw ? version && versionsCompatible raw.version contractVersion then
      null
    else
      "contract: ${fileName} declares version ${
        builtins.toJSON (raw.version or null)
      }, which is not compatible with this contract's version ${builtins.toJSON contractVersion}. Republish the source with this host's contract, or pin the host to a release on the index's line.";

  # whyNoHome: what stops the parsed index `raw` publishing a home for `mode` on `system` — null
  # when nothing does. An index on another compatibility line answers nothing else: its fields are
  # in a shape this reader does not speak, so even a `homes` list naming the mode is not believed.
  whyNoHome =
    raw: system: mode:
    let
      problem = versionProblem raw;
    in
    if problem != null then
      problem
    else if lib.elem mode (raw.systems.${system}.homes or [ ]) then
      null
    else
      "publishes no ${mode} home for ${system}";

  # Every other runtime question refuses an index on another line outright (by the same message):
  # its fields are in a shape this reader does not speak, so no answer read off them is believed.
  gated =
    raw: answer:
    let
      problem = versionProblem raw;
    in
    assert lib.assertMsg (problem == null) problem;
    answer;

  # modeParamsIn: the PARAMETERS of `mode` on `system` — the index's own, projected onto the mode
  # registry's parameter set, so a parameter the index does not carry takes the registry's default
  # and one no mode declares is dropped (ADR-0030). The declarative bind and the greeter both read
  # a mode's parameters through this, so the two cannot disagree on a default.
  modeParamsIn =
    raw: system: mode:
    let
      defaults = lib.mapAttrs (_: o: o.default) (modeRegistry.${mode}.options or { });
    in
    gated raw (
      defaults // lib.intersectAttrs defaults (raw.systems.${system}.modeParams.${mode} or { })
    );

  # homesIn: every home the index publishes, as `{ system; mode; }` pairs — what a producer checks
  # before signing, since each is a home some follower will build.
  homesIn =
    raw:
    gated raw (
      lib.concatLists (
        lib.mapAttrsToList (system: e: map (mode: { inherit system mode; }) (e.homes or [ ])) (
          raw.systems or { }
        )
      )
    );
in
{
  publishedFileName = fileName;
  inherit membersDir memberDirOf publishFileNames;
  # Where `user`'s files sit in a source, relative to its root — the paths every reader of a
  # published source needs, so none of them assembles one from the parts.
  publishedIndexOf = user: "${memberDirOf user}/${fileName}";
  signatureOf = user: "${memberDirOf user}/${sigFileName}";
  serialOf = user: "${memberDirOf user}/${serialFileName}";
  revisionOf = user: "${memberDirOf user}/${revisionFileName}";
  identityOf = user: "${memberDirOf user}/${identityFile}";

  # THE CONTENT HASH of a tree, as the shell fragment that prints it: the sha256 of a listing of
  # every file in the tree, one line each, sorted by path — a regular file by its sha256 and whether
  # it is executable, a symlink by its target, since repointing a link changes what a build reads as
  # surely as editing a file. THE WHOLE TREE, because a home's build can read any of it — a shared
  # module, an overlay, another member's directory through `mkMembers` — and a file it reads that
  # nobody signed is a way in for whoever can push (ADR-0019). Shared verbatim by the signer and the
  # verifier, which is the whole reason it is here: two spellings would be two hashes that never
  # agree.
  #
  # Run from the root of a tree with no `.git`: a fetched revision, or one `materialize` wrote out.
  # Nothing is left out — the `contract.*` files the tree carries from earlier publishes are content
  # like any other, and a later publish moves them only on a later commit.
  contentHashScript = ''
    find . \( -type f -o -type l \) -print0 | sed -z 's|^\./||' |
      while IFS= read -r -d "" f; do
        if [ -L "$f" ]; then
          printf 'link %s %s\n' "$(readlink "$f")" "$f"
        elif [ -f "$f" ]; then
          if [ -x "$f" ]; then kind="exec"; else kind="file"; fi
          printf '%s %s %s\n' "$kind" "$(sha256sum <"$f" | cut -d' ' -f1)" "$f"
        fi
      done | LC_ALL=C sort -k3 | sha256sum | cut -d' ' -f1
  '';

  # MATERIALIZE, as the shell function body `materialize <rev> <dir>`: write the tree of commit
  # `rev` of the git repository at $PWD into the empty directory `dir`, exactly as a fetch of that
  # revision hands it to a follower — each blob's raw bytes, with no checkout filter, line-ending
  # conversion or export attribute applied (Nix applies none), the executable bit and symlinks as
  # committed, and a submodule left out (Nix fetches none). Works from any work tree of the repo,
  # a linked worktree included, and nothing untracked or ignored in it can reach `dir`.
  materializeScript = ''
    git ls-tree -r -z --full-tree "$1" | while IFS= read -r -d "" entry; do
      path=''${entry#*$'\t'}
      read -r mode _ object <<<"''${entry%%$'\t'*}"
      case "$mode" in
        100644 | 100755 | 120000) mkdir -p "$2/$(dirname "$path")" ;;
        *) continue ;;
      esac
      case "$mode" in
        120000) ln -s "$(git cat-file blob "$object")" "$2/$path" ;;
        *) git cat-file blob "$object" >"$2/$path" ;;
      esac
      if [ "$mode" = 100755 ]; then chmod +x "$2/$path"; else :; fi
    done
  '';

  # A REVISION, as the shell function body `is_revision <rev>`: a full git commit id — 40 hex digits
  # (SHA-1) or 64 (SHA-256) — and nothing else. The one test of what may name a published revision,
  # for the verifier reading `contract.revision` and the fetcher handed one alike.
  isRevisionScript = ''
    case "$1" in "" | *[!0-9a-f]*) return 1 ;; esac
    [ "''${#1}" -eq 40 ] || [ "''${#1}" -eq 64 ]
  '';

  # THE SIGNED PAYLOAD, as the shell function body `payload <user> <serial> <rev> <content>`: what
  # a signature covers. The user, so a signature copied into another member's directory signs
  # nothing there; the serial, so an older publish is told apart; the published revision and the
  # content hash of its tree, so the follower builds exactly what was signed.
  payloadScript = ''
    printf 'contract-user %s\ncontract-serial %s\ncontract-revision %s\ncontract-content %s\n' "$1" "$2" "$3" "$4"
  '';

  # renderPublished: the index for ONE member, from the producer's own per-system binding entries
  # (`contractUsers.<system>.<user>`). Plain data — attribute NAMES of the built packages, never the
  # packages themselves — so rendering it forces no home.
  renderPublished = entriesBySystem: {
    version = contractVersion;
    systems = lib.mapAttrs (_: e: {
      inherit (e) modes;
      modeParams = e.modeParams or { };
      excludedModes = e.excludedModes or [ ];
      homes = lib.attrNames e.contractPackages;
    }) entriesBySystem;
  };

  # readPublished: parse a member's index out of a pinned source. The source is a FETCHED input —
  # already a store path before evaluation begins — so this is a plain `importJSON`, not IFD.
  # Version-gated by the same compatibility line as the manifest.
  readPublished =
    file:
    let
      raw = lib.importJSON file;
    in
    assert lib.assertMsg (versionProblem raw == null) (versionProblem raw);
    raw;

  inherit whyNoHome modeParamsIn homesIn;

  # mkIndexReader pkgs: the RUNTIME reader of a published index — the questions above, executed
  # rather than re-spelled in jq, as a built home's manifest is read through `readManifest`
  # (./follow.nix). So no shell program outside this file names a field of the index. Three
  # programs, each version-gated by the same message `readPublished` refuses with:
  #
  #   contract-index-publishes <published.json> <system> <mode>
  #       exits 0 when the index publishes that home; otherwise prints why not and exits non-zero.
  #   contract-index-mode-params <published.json> <system> <mode>
  #       prints the mode's parameters as a JSON object, registry defaults filled (`modeParamsIn`).
  #   contract-index-homes <published.json>
  #       prints every home the index publishes, one `<system> <mode>` per line (`homesIn`).
  #
  # Contract code over a file the caller already verified (or, for the producer, rendered) — no
  # user Nix — so it runs unrestricted, as the greeter's runtime evaluators do
  # (./greeter/mode-select-eval.nix).
  mkIndexReader =
    pkgs:
    let
      exprFile = pkgs.writeText "contract-index-reader.nix" ''
        let
          lib = import ${pkgs.path}/lib;
          kit = import ${import ./greeter/contract-source.nix { inherit pkgs; }}/kit.nix { inherit lib; };
          inherit (kit.internal) published;
          raw = lib.importJSON (builtins.getEnv "CONTRACT_PUBLISHED");
          system = builtins.getEnv "CONTRACT_SYSTEM";
          mode = builtins.getEnv "CONTRACT_MODE";
          answers = {
            publishes = let why = published.whyNoHome raw system mode; in if why == null then "" else why;
            mode-params = builtins.toJSON (published.modeParamsIn raw system mode);
            homes = lib.concatMapStrings (h: "''${h.system} ''${h.mode}\n") (published.homesIn raw);
          };
        in
        answers.''${builtins.getEnv "CONTRACT_QUERY"}
      '';
      # One program per question: `args` names its arguments after the index, in order.
      program =
        query: args: body:
        pkgs.writeShellApplication {
          name = "contract-index-${query}";
          runtimeInputs = [
            pkgs.nix
            pkgs.coreutils
          ];
          text = ''
            if [ "$#" -ne ${toString (1 + builtins.length args)} ]; then
              echo "usage: contract-index-${query} <published.json>${
                lib.concatMapStrings (a: " <${a}>") args
              }" >&2
              exit 2
            fi
            [ -r "$1" ] || { echo "cannot read the published index '$1'" >&2; exit 2; }
            ask() {
              CONTRACT_QUERY=${query} CONTRACT_PUBLISHED=$(readlink -f "$1") \
                CONTRACT_SYSTEM=''${2:-} CONTRACT_MODE=''${3:-} \
                nix eval --impure --raw --extra-experimental-features nix-command -f ${exprFile}
            }
            ${body}
          '';
        };
    in
    pkgs.symlinkJoin {
      name = "contract-index-reader";
      paths = [
        (program "publishes" [ "system" "mode" ] ''
          why=$(ask "$@")
          [ -z "$why" ] || { echo "$why" >&2; exit 1; }
        '')
        (program "mode-params" [ "system" "mode" ] ''
          params=$(ask "$@")
          echo "$params"
        '')
        (program "homes" [ ] ''
          homes=$(ask "$@")
          [ -z "$homes" ] || echo "$homes"
        '')
      ];
    };
}
