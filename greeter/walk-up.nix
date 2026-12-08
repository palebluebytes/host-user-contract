# A SEAT REMEMBERS ITS WALK-UPS (ADR-0031): the walk-up record, the one piece of seat state a walk-up
# login reads before it trusts a tree.
# Usage: contract-greeter-walk-up check  <records-dir> <username> <serial> <key>
#        contract-greeter-walk-up record <records-dir> <username> <serial> <key>
#
# A walk-up's account persists on the seat, and every login re-provisions it from the tree the login
# fetched. Without memory, ANY tree that verifies would do: an older one the person has since
# republished past (their old password), or one signed for their name by a different key the seat
# trusts for any name. So the seat keeps, per walk-up name, the newest publish serial it accepted
# and — for a name no host pin governs — the fingerprint of the key that first published it.
#
# `<key>` is that fingerprint, or `-` for a name the host pins keys for (`contract.trustedSigners.<u>`):
# the host's pin governs which key may sign it, so the seat records no key of its own, but the
# serial still holds.
#
# `check` reads and refuses; it never writes, so a login that later fails changes nothing. `record`
# is the bind's last step, once the account is provisioned. Nothing here ever deletes a record —
# not even when the account goes: a deleted walk-up's name stays pinned, and freeing it is the
# seat operator's deliberate act (`rm <records-dir>/<username>`).
{ pkgs }:
pkgs.writeShellApplication {
  name = "contract-greeter-walk-up";
  runtimeInputs = [
    pkgs.jq
    pkgs.coreutils
  ];
  text = ''
    [ "$#" -eq 5 ] || {
      echo "usage: contract-greeter-walk-up check|record <records-dir> <username> <serial> <key>" >&2
      exit 1
    }
    action=$1
    dir=$2
    username=$3
    serial=$4
    key=$5

    # The name becomes a path, and a stranger typed it: refuse anything that is not a plain name.
    case "$username" in
      "" | .* | -* | *[!A-Za-z0-9._-]*)
        echo "walk-up: '$username' is not a name this seat keeps a record for" >&2
        exit 1
        ;;
    esac
    case "$serial" in "" | *[!0-9]*) echo "walk-up: '$serial' is not a serial" >&2; exit 1 ;; esac
    record="$dir/$username"

    # A record is `{ serial, key }`; `key` is null for a name only a host pin has ever governed.
    seen=0
    pinned=""
    if [ -f "$record" ]; then
      seen=$(jq -r '.serial' "$record")
      pinned=$(jq -r '.key // ""' "$record")
    fi

    case "$action" in
      check)
        # No record — a first login, or a walk-up provisioned before seats kept records — accepts
        # any serial and any key the seat trusts.
        [ -f "$record" ] || exit 0
        [ "$serial" -ge "$seen" ] || {
          echo "walk-up: publish $serial is older than publish $seen this seat has seen for '$username'" >&2
          exit 1
        }
        if [ "$key" != - ] && [ -n "$pinned" ] && [ "$key" != "$pinned" ]; then
          echo "walk-up: '$username' is signed by a different key than this account was first published with — ask the seat's operator" >&2
          exit 1
        fi
        ;;
      record)
        # The key first seen stays; a name that only a host pin governed until now pins this one.
        if [ -z "$pinned" ] && [ "$key" != - ]; then pinned=$key; fi
        [ "$serial" -gt "$seen" ] || serial=$seen
        install -d -m 700 "$dir"
        tmp=$(mktemp "$dir/.$username.XXXXXX")
        jq -n --argjson serial "$serial" --arg key "$pinned" \
          '{ serial: $serial, key: (if $key == "" then null else $key end) }' > "$tmp"
        mv "$tmp" "$record"
        ;;
      *)
        echo "walk-up: unknown action '$action' (check or record)" >&2
        exit 1
        ;;
    esac
  '';
}
