# The PUBLISHED INDEX and the SIGNED SET — the single owner of what a published source carries and
# which of its files a signature covers (ADR-0011). Like ./manifest.nix for the contractPackage,
# this module owns the SCHEMA: the producer renders through it, a bind reads through it, and the
# signing tools hash through it, so no consumer spells a field, a filename or the file list itself.
#
# A published source is a users repo whose member directory `users/<user>/` carries three files
# beside `identity.json` and `user.nix`:
#
#   published.json   the binding index as DATA — per system, the modes the user runs in, their
#                    parameters, what the user excluded there, and which homes the repo publishes.
#                    A host binds the ACCOUNT from it without evaluating a line of the user's Nix.
#   contract.serial  the publish's serial: an integer that only grows, one per publish of this user.
#   contract.sig     an SSH signature (namespace `contract`, principal = the username) over the
#                    serial and the signed set below. What a follower verifies before it builds
#                    anything; the serial is what lets it refuse an OLDER signed tree.
#
# The index holds no store path. A home is never named by it: a follower builds the home from the
# signed tree it verified, so publishing builds nothing and the index cannot disagree with a home.
{
  lib,
  manifest,
  # The identity file's name, from its owner (./identity-json.nix).
  identityFile,
}:
let
  inherit (manifest) contractVersion versionsCompatible;

  fileName = "published.json";
  sigFileName = "contract.sig";
  serialFileName = "contract.serial";

  # The member directory of `user` inside a published source, relative to its root. A source is
  # laid out as `mkMembers` reads it, so a host finds a person where the producer found them.
  memberDirOf = user: "users/${user}";
in
{
  publishedFileName = fileName;
  inherit memberDirOf;
  # Where `user`'s files sit in a source, relative to its root — the paths every reader of a
  # published source needs, so none of them assembles one from the parts.
  publishedIndexOf = user: "${memberDirOf user}/${fileName}";
  signatureOf = user: "${memberDirOf user}/${sigFileName}";
  serialOf = user: "${memberDirOf user}/${serialFileName}";
  identityOf = user: "${memberDirOf user}/${identityFile}";

  # THE SIGNED SET, as the shell fragment that lists it: every file in the source but the members'
  # signatures and serials, one line each, sorted by path — a regular file by its sha256 and whether
  # it is executable, a symlink by its target, since repointing a link changes what a build reads
  # as surely as editing a file. THE WHOLE TREE, because a home's
  # build can read any of it — a shared module, an overlay, another member's directory through
  # `mkMembers` — and a file it reads that nobody signed is a way in for whoever can push. The cost:
  # any commit changes every member's signed set, so a repo with several members signs each of
  # them on every publish. Shared verbatim by the signer and the verifier, which is the whole reason
  # it is here — two spellings of the list would be two signatures that never verify.
  #
  # Run from the source root. In a git working tree (the producer's) it lists what a commit of the
  # tree would hold — tracked files plus untracked ones git does not ignore, which is what `git add
  # -A` commits — so an ignored build result or editor file is not signed into a tree the follower
  # never fetches. A fetched source has no `.git`, and every file in it is listed.
  signedSetScript = ''
    {
      if [ -d .git ]; then
        git ls-files -z --cached --others --exclude-standard
      else
        find . \( -type f -o -type l \) -print0 | sed -z 's|^\./||'
      fi
    } | while IFS= read -r -d "" f; do
      case "$f" in
        .git/* | ${sigFileName} | */${sigFileName} | ${serialFileName} | */${serialFileName}) continue ;;
      esac
      if [ -L "$f" ]; then
        printf 'link %s %s\n' "$(readlink "$f")" "$f"
      elif [ -f "$f" ]; then
        if [ -x "$f" ]; then kind="exec"; else kind="file"; fi
        printf '%s %s %s\n' "$kind" "$(sha256sum <"$f" | cut -d' ' -f1)" "$f"
      fi
    done | LC_ALL=C sort -k3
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
    assert lib.assertMsg (raw ? version && versionsCompatible raw.version contractVersion)
      "contract: ${fileName} declares version ${
        builtins.toJSON (raw.version or null)
      }, which is not compatible with this contract's version ${builtins.toJSON contractVersion}. Republish the source with this host's contract, or pin the host to a release on the index's line.";
    raw;
}
