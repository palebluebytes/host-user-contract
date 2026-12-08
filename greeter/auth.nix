# (3) the eval-free auth: jq over the inert identity.json, zero lines of user Nix.
# Usage: contract-greeter-auth <src> <username> <tier> <allowed-signers-file> <walk-up-records-dir>
#        (password on stdin)
# At tier1 it answers on stdout with what the seat must remember once the login provisions —
# `<serial> <key>`, the key `-` for a name the host pins — and writes nothing itself (ADR-0031).
# The CANONICAL, mandatory mechanism (ADR-0017 condition 1). It reads only data (`jq`) and
# re-hashes the password with libc crypt (via perl, which covers yescrypt/sha512crypt exactly
# as /etc/shadow does) — it never evaluates the user's flake.
#
# It reads the member's OWN directory (`users/<u>/`), the layout a declarative bind reads and a
# publish signs (ADR-0011), so one source serves a seat's pin and a walk-up login alike.
{
  pkgs,
  identityFields,
  # `users/<u>/identity.json`, single-sourced from ./published.nix — applied to the shell's
  # "$username".
  identityOf,
  # The shared `contract-verify` (./follow.nix): the one place a signature over a member's signed
  # set is checked, so a follow and a greeter cannot disagree about what was signed.
  verify,
  # The seat's walk-up record keeper (./walk-up.nix): a returning walk-up is held to the serial and
  # the key this seat recorded for its name.
  walkUp,
}:
pkgs.writeShellApplication {
  name = "contract-greeter-auth";
  runtimeInputs = [
    pkgs.jq
    pkgs.perl
    pkgs.gawk
    pkgs.coreutils
    verify
    walkUp
  ];
  text = ''
    [ "$#" -eq 5 ] || {
      echo "usage: contract-greeter-auth <src> <username> <tier> <allowed-signers-file> <walk-up-records-dir>" >&2
      exit 1
    }
    src=$1
    username=$2
    tier=$3
    signers=$4
    records=$5
    identity="$src/${identityOf "$username"}"

    [ -f "$identity" ] || { echo "auth: no ${identityOf "<username>"} in repo source" >&2; exit 1; }

    # The username the caller logs in as must be the one the repo claims (no impersonation). The
    # field names come from `identityFields` (projected from identity.nix, issue #31) — not a
    # hardcoded `.username`/`.hashedPassword` that could drift from the single identity source.
    claimed=$(jq -r '.${identityFields.username} // empty' "$identity")
    [ "$claimed" = "$username" ] || { echo "auth: username mismatch (repo claims '$claimed')" >&2; exit 1; }
    stored=$(jq -r '.${identityFields.hashedPassword} // empty' "$identity")
    [ -n "$stored" ] || { echo "auth: identity.json has no hashedPassword" >&2; exit 1; }

    # Tier 1 (semi-trusted): the member must be PUBLISHED — the whole source tree, with their
    # serial, signed by a HOST-pinned key for this principal (ADR-0019).
    # The host is the SOLE Tier-1 trust anchor — a repo cannot vouch for its own tier. Note
    # identity.json.trustedKeys is SSH LOGIN keys (realization → authorizedKeys), never consulted here.
    #
    # BEFORE the password: a tree this seat must refuse never has its password compared, let alone
    # provisioned (ADR-0031).
    answer=""
    if [ "$tier" = tier1 ]; then
      [ -s "$signers" ] || { echo "auth: tier1 requires host-pinned trusted signers" >&2; exit 1; }
      # WHICH keys may sign this name. A name the host pins keys for (`contract.trustedSigners.<u>`)
      # is governed by those keys alone — a key trusted for any name does not reach it — and the
      # seat records no key of its own. Any other name may be published by a wildcard key, and the
      # seat pins the first one it sees.
      governing=$(mktemp)
      trap 'rm -f "$governing"' EXIT
      awk -v u="$username" '$1 == u' "$signers" > "$governing"
      if [ -s "$governing" ]; then
        pin=host
      else
        pin=seat
        awk '$1 == "*"' "$signers" > "$governing"
      fi
      verified=$(contract-verify "$src" "$username" "$governing") \
        || { echo "auth: tier1 signature verification failed — '$username' is not published by a pinned key" >&2; exit 1; }
      read -r serial _ key <<<"$verified"
      [ "$pin" = seat ] || key=-

      # A RETURNING walk-up: never an older tree than this seat has accepted for the name (a replay
      # of a publish since superseded), and, for a name the seat pinned, never another key.
      contract-greeter-walk-up check "$records" "$username" "$serial" "$key" \
        || { echo "auth: refusing '$username' before checking the password" >&2; exit 1; }
      answer="$serial $key"
    fi

    # Password: verify against identity.json's credential field with libc crypt — eval-free.
    read -r password
    computed=$(perl -e 'print crypt($ARGV[0], $ARGV[1])' "$password" "$stored")
    [ "$computed" = "$stored" ] || { echo "auth: password mismatch" >&2; exit 1; }

    echo "auth: $username authenticated (tier=$tier), zero user Nix evaluated" >&2
    if [ -n "$answer" ]; then echo "$answer"; fi
  '';
}
