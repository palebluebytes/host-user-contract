# (3) the eval-free auth: jq over the inert identity.json, zero lines of user Nix.
# Usage: contract-greeter-auth <src> <username>   (password on stdin)
# The CANONICAL, mandatory mechanism (ADR-0017 condition 1). It reads only data (`jq`) and
# re-hashes the password with libc crypt (via perl, which covers yescrypt/sha512crypt exactly
# as /etc/shadow does) — it never evaluates the user's flake.
#
# It authenticates the PERSON, and only that. Whether the tree is published — signed by a key the
# host trusts for this name, no older than this seat has seen, by the key it first saw for the name
# (ADR-0031) — is the home-arrival route's verify step (../follow.nix), which runs before the route
# asks the greeter to admit anyone: a tree the seat must refuse never has its password compared.
#
# It reads the member's OWN directory (`users/<u>/`), the layout a declarative bind reads and a
# publish signs (ADR-0011), so one source serves a seat's pin and a walk-up login alike.
{
  pkgs,
  identityFields,
  # `users/<u>/identity.json`, single-sourced from ./published.nix — applied to the shell's
  # "$username".
  identityOf,
}:
pkgs.writeShellApplication {
  name = "contract-greeter-auth";
  runtimeInputs = [
    pkgs.jq
    pkgs.perl
    pkgs.coreutils
  ];
  text = ''
    [ "$#" -eq 2 ] || {
      echo "usage: contract-greeter-auth <src> <username>" >&2
      exit 1
    }
    src=$1
    username=$2
    identity="$src/${identityOf "$username"}"

    [ -f "$identity" ] || { echo "auth: no ${identityOf "<username>"} in repo source" >&2; exit 1; }

    # The username the caller logs in as must be the one the repo claims (no impersonation). The
    # field names come from `identityFields` (projected from identity.nix, issue #31) — not a
    # hardcoded `.username`/`.hashedPassword` that could drift from the single identity source.
    claimed=$(jq -r '.${identityFields.username} // empty' "$identity")
    [ "$claimed" = "$username" ] || { echo "auth: username mismatch (repo claims '$claimed')" >&2; exit 1; }
    stored=$(jq -r '.${identityFields.hashedPassword} // empty' "$identity")
    [ -n "$stored" ] || { echo "auth: identity.json has no hashedPassword" >&2; exit 1; }

    # Password: verify against identity.json's credential field with libc crypt — eval-free.
    read -r password
    computed=$(perl -e 'print crypt($ARGV[0], $ARGV[1])' "$password" "$stored")
    [ "$computed" = "$stored" ] || { echo "auth: password mismatch" >&2; exit 1; }

    echo "auth: $username authenticated, zero user Nix evaluated" >&2
  '';
}
