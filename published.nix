# The PUBLISHED INDEX and the SIGNED SET — the single owner of what a published source carries and
# which of its files a signature covers (ADR-0011). Like ./manifest.nix for the contractPackage,
# this module owns the SCHEMA: the producer renders through it, a bind reads through it, and the
# signing tools hash through it, so no consumer spells a field, a filename or the file list itself.
#
# A published source is a users repo whose member directory `users/<user>/` carries two files
# beside `identity.json` and `user.nix`:
#
#   published.json   the binding index as DATA — per system, the modes the user runs in, their
#                    parameters, what the user excluded there, and which homes the repo publishes.
#                    A host binds the ACCOUNT from it without evaluating a line of the user's Nix.
#   contract.sig     an SSH signature (namespace `contract`, principal = the username) over the
#                    signed set below. What a follower verifies before it builds anything.
#
# The index holds no store path. A home is never named by it: a follower builds the home from the
# signed tree it verified, so publishing builds nothing and the index cannot disagree with a home.
{ lib, manifest }:
let
  inherit (manifest) contractVersion versionsCompatible;

  fileName = "published.json";
  sigFileName = "contract.sig";

  # The member directory of `user` inside a published source, relative to its root. A source is
  # laid out as `mkMembers` reads it, so a host finds a person where the producer found them.
  memberDirOf = user: "users/${user}";
in
{
  publishedFileName = fileName;
  inherit memberDirOf;
  # Where `user`'s index and signature sit in a source, relative to its root — the two paths every
  # reader of a published source needs, so none of them assembles one from the parts.
  publishedIndexOf = user: "${memberDirOf user}/${fileName}";
  signatureOf = user: "${memberDirOf user}/${sigFileName}";

  # THE SIGNED SET, as the shell fragment that lists it — NUL-separated paths relative to the
  # source root, sorted. A user vouches for their own directory and for the two root files that
  # decide how it builds (the flake and its lock), and for nothing else: another member's
  # directory is theirs to sign. Shared verbatim by the signer and the verifier, which is the whole
  # reason it is here — two spellings of the list would be two signatures that never verify.
  #
  # `$1` is the username. Run from the source root.
  signedSetScript = ''
    {
      printf '%s\0' flake.nix flake.lock
      find "users/$1" -type f ! -path "users/$1/${sigFileName}" -print0
    } | sort -z | xargs -0 sha256sum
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
