# The greeter's GATE on the home-arrival route (../follow.nix `mkHomeArrival`): what a walk-up seat
# adds to the route, because it has no pin to have realized the account in advance.
# Usage: contract-greeter-gate admit     <src> <username>          (password on stdin)
#        contract-greeter-gate provision <src> <username> <mode>
#
# The route asks `admit` once the tree is verified and held to the seat's walk-up record, before
# anything is built or written for the name. A name is admitted only if it is a WALK-UP's: no account
# yet, or one this seat provisioned (it carries the seat's marker group). Any other account — root,
# a service account, one the host declares and may well follow — is refused before its password is
# compared, so a stranger's tree gets no record, GC root or provenance for it. Then the eval-free
# password check (./auth.nix). It asks `provision` once the home
# is built, before activating it — the runtime realization of the account (./provision.nix). The
# route owns everything else: fetch, verify, the walk-up record, build, GC root, activation, program
# scope and provenance.
{
  pkgs,
  lib,
  authScript,
  provisionScript,
  # `users/<u>/identity.json`, single-sourced from ../published.nix.
  identityOf,
  # The seat's MARKER group, which every account it provisions carries (./provision.nix).
  markerGroup,
}:
pkgs.writeShellApplication {
  name = "contract-greeter-gate";
  runtimeInputs = [
    pkgs.coreutils
    pkgs.gnugrep
    authScript
    provisionScript
  ];
  text = ''
    case "''${1:-}:$#" in
      admit:3)
        if id -u "$3" >/dev/null 2>&1 &&
          ! id -nG "$3" | tr ' ' '\n' | grep -qx ${lib.escapeShellArg markerGroup}; then
          echo "greeter: '$3' is an account this seat did not provision — it is no walk-up's to log in as" >&2
          exit 1
        fi
        exec contract-greeter-auth "$2" "$3"
        ;;
      provision:4) exec contract-greeter-provision "$3" "$2/${identityOf "$3"}" "$4" ;;
      *)
        echo "usage: contract-greeter-gate admit <src> <username> | provision <src> <username> <mode>" >&2
        exit 2
        ;;
    esac
  '';
}
