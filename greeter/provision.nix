# (7) the privileged runtime-provisioning helper: the shell-side realization.nix (ADR-0020).
# Usage: contract-greeter-provision <username> <identity.json> <mode>
# NixOS users are declarative, and a greeter user is never built into the system (ADR-0018), so
# realization.nix never runs for them — this IS their realization, run at login. It materializes
# the (Tier-1 persisted) account and FULLY realizes it from identity.json + the SELECTED MODE:
# password (the same hash auth verified ⇒ PAM works), authorizedKeys, GECOS, and the groups its
# session shape needs, plus the greeter-seat baseline. Runs as root, as the home-arrival route's
# `provision` gate (./gate.nix): the route has built the home under the seat's tier — the one place
# a tier is checked, so a tier with no posture never reaches here — and activates it once this
# returns. The session is secret-free: the contract handles no secrets beyond the login credential.
#
# It is the RUNTIME ADAPTER over accountPlan and a PURE RENDERER owning NO account-combining logic
# (ADR-0020): it EVALUATES `accountPlan` via the `contract-account-plan` tool, then writes what
# comes back. So what remains here is strictly RENDER — GECOS, the password, authorizedKeys, and
# the groups (the record's groups ∪ the greeter-seat groups: the baseline plus the `greeter-users`
# seat MARKER, which is seat infrastructure layered on top of the portable account rather than part
# of it, ADR-0018). The rule's own guarantees — the clamp, the empty-sshKey drop — are proven
# without a boot in conformance/account-plan.nix.
{
  pkgs,
  lib,
  accountPlanEval,
  # What a greeter seat affords (the safe set) and the seat's enrolled groups, both frozen to store
  # JSON by greeter.nix. `provision` hands the grant to the evaluator and unions the seat groups
  # (baseline ∪ the `greeter-users` marker) into the record's groups before enrolling.
  greeterGrantsFile,
  seatGroupsFile,
  # The seat's MARKER group, which every account this helper provisions carries: how it tells a
  # returning walk-up from an account it must never touch.
  markerGroup,
}:
pkgs.writeShellApplication {
  name = "contract-greeter-provision";
  runtimeInputs = [
    pkgs.jq
    pkgs.shadow
    pkgs.coreutils
    pkgs.util-linux
    # `getent`, which asks whether a group exists before enrolling into it, and the `grep` that
    # reads the marker group: neither is in the bind helper unit's PATH.
    pkgs.getent
    pkgs.gnugrep
    accountPlanEval
  ];
  text = ''
    # ARITY IS THE INTERFACE: three positional args, in a fixed order. Check it explicitly so a
    # drifted caller gets a NAMED error naming the usage line, rather than the bare
    # `$3: unbound variable` that `set -u` raises a line down — or, the other way, an argument
    # silently ignored.
    [ "$#" -eq 3 ] || {
      echo "provision: expected 3 arguments, got $#" >&2
      echo "usage: contract-greeter-provision <username> <identity.json> <mode>" >&2
      exit 1
    }

    username=$1
    identity=$2
    mode=$3

    [ "$(id -u)" = 0 ] || { echo "provision: must run as root" >&2; exit 1; }
    [ -f "$identity" ] || { echo "provision: no identity.json at '$identity'" >&2; exit 1; }

    # An account that already exists is one of TWO kinds, and only one is this helper's: a walk-up
    # this seat provisioned before (it carries the seat's marker group), returning. Any other —
    # root, a service account, an account the host declares — is never rewritten from a stranger's
    # repo, whatever name the repo claims: its password, groups and keys are the host's.
    home="/home/$username"
    if id -u "$username" >/dev/null 2>&1; then
      id -nG "$username" | tr ' ' '\n' | grep -qx ${lib.escapeShellArg markerGroup} || {
        echo "provision: '$username' is an account this seat did not provision — refusing to touch it" >&2
        exit 1
      }
    else
      useradd --create-home --home-dir "$home" --shell /run/current-system/sw/bin/bash \
        --user-group "$username"
    fi

    # --- runtime adapter over accountPlan (ADR-0020): evaluate, then render ---
    # Compute the account record from the ONE shared accountPlan (identity + the safe-set grant),
    # via the contract's own evaluator — no combining logic is reproduced here. Fail-CLOSED: if the
    # evaluation fails (a malformed identity that slipped past auth, a contract bug), abort before
    # touching the account rather than realize a half-account.
    if ! record=$(contract-account-plan "$identity" ${greeterGrantsFile} "$mode"); then
      echo "provision: account-plan evaluation failed for '$username'" >&2
      exit 1
    fi

    # GECOS = the record's description.
    name=$(jq -r '.description // empty' <<<"$record")
    [ -n "$name" ] && usermod -c "$name" "$username"

    # Password = the record's hashedPassword (the same value auth verified) ⇒ PAM works.
    hash=$(jq -r '.hashedPassword // empty' <<<"$record")
    [ -n "$hash" ] && printf '%s:%s\n' "$username" "$hash" | chpasswd -e

    # Groups = the record's (mode ∪ granted) groups ∪ the greeter-seat groups (the baseline plus
    # the `greeter-users` marker), restricted to groups that exist on the seat (the baseline is
    # pre-realized declaratively; a stray name is skipped, not created). The clamp already happened
    # inside accountPlan — a privileged group declared in identity.json is absent from the record.
    readarray -t want < <(jq -r '.extraGroups[]?' <<<"$record")
    readarray -t seat < <(jq -r '.[]?' ${seatGroupsFile})
    add=()
    for g in "''${want[@]}" "''${seat[@]}"; do
      getent group "$g" >/dev/null 2>&1 && add+=("$g")
    done
    [ "''${#add[@]}" -gt 0 ] && usermod -aG "$(IFS=,; echo "''${add[*]}")" "$username"

    # authorizedKeys = the record's SSH login keys (sshKey + trustedKeys).
    ssh_dir="$home/.ssh"
    install -d -o "$username" -g "$username" -m 700 "$ssh_dir"
    jq -r '.authorizedKeys[]?' <<<"$record" > "$ssh_dir/authorized_keys"
    chown "$username:$username" "$ssh_dir/authorized_keys"
    chmod 600 "$ssh_dir/authorized_keys"

    install -d -o "$username" -g "$username" "$home"

    # The home is the route's to activate, as it activates a followed one.
    echo "provision: $username realized in mode $mode" >&2
  '';
}
