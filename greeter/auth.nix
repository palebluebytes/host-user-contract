# (3) the eval-free auth: jq over the inert identity.json, zero lines of user Nix.
# Usage: contract-greeter-auth <src> <username> <tier> <allowed-signers-file>  (password on stdin)
# The CANONICAL, mandatory mechanism (ADR-0017 condition 1). It reads only data (`jq`) and
# re-hashes the password with libc crypt (via perl, which covers yescrypt/sha512crypt exactly
# as /etc/shadow does) — it never evaluates the user's flake.
#
# It reads the member's OWN directory (`users/<u>/`), the layout a declarative bind reads and a
# publish signs (ADR-0011), so one source serves a seat's pin and a walk-up login alike.
{
  pkgs,
  identityFile,
  identityFields,
  # `users/<u>`, single-sourced from ./published.nix — applied to the shell's "$username".
  memberDirOf,
  # The shared `contract-verify` (./follow.nix): the one place a signature over a member's signed
  # set is checked, so a follow and a greeter cannot disagree about what was signed.
  verify,
}:
pkgs.writeShellApplication {
  name = "contract-greeter-auth";
  runtimeInputs = [
    pkgs.jq
    pkgs.perl
    verify
  ];
  text = ''
    src=$1
    username=$2
    tier=$3
    signers=$4
    identity="$src/${memberDirOf "$username"}/${identityFile}"

    [ -f "$identity" ] || { echo "auth: no ${memberDirOf "<username>"}/${identityFile} in repo source" >&2; exit 1; }

    # The username the caller logs in as must be the one the repo claims (no impersonation). The
    # field names come from `identityFields` (projected from identity.nix, issue #31) — not a
    # hardcoded `.username`/`.hashedPassword` that could drift from the single identity source.
    claimed=$(jq -r '.${identityFields.username} // empty' "$identity")
    [ "$claimed" = "$username" ] || { echo "auth: username mismatch (repo claims '$claimed')" >&2; exit 1; }

    # Password: verify against identity.json's credential field with libc crypt — eval-free.
    stored=$(jq -r '.${identityFields.hashedPassword} // empty' "$identity")
    [ -n "$stored" ] || { echo "auth: identity.json has no hashedPassword" >&2; exit 1; }
    read -r password
    computed=$(perl -e 'print crypt($ARGV[0], $ARGV[1])' "$password" "$stored")
    [ "$computed" = "$stored" ] || { echo "auth: password mismatch" >&2; exit 1; }

    # Tier 1 (semi-trusted): the member must be PUBLISHED — their signed set (their directory plus
    # the root flake.nix and flake.lock) signed by a HOST-pinned key for this principal (ADR-0019).
    # The host is the SOLE Tier-1 trust anchor — a repo cannot vouch for its own tier. Note
    # identity.json.trustedKeys is SSH LOGIN keys (realization → authorizedKeys), never consulted here.
    if [ "$tier" = tier1 ]; then
      [ -s "$signers" ] || { echo "auth: tier1 requires host-pinned trusted signers" >&2; exit 1; }
      contract-verify "$src" "$username" "$signers" \
        || { echo "auth: tier1 signature verification failed — '$username' is not published by a pinned key" >&2; exit 1; }
    fi

    echo "auth: $username authenticated (tier=$tier), zero user Nix evaluated" >&2
  '';
}
