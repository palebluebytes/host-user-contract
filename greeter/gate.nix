# The greeter's GATE on the home-arrival route (../follow.nix `mkHomeArrival`): what a walk-up seat
# adds to the route, because it has no pin to have realized the account in advance.
# Usage: contract-greeter-gate admit     <src> <username>          (password on stdin)
#        contract-greeter-gate provision <src> <username> <mode>
#
# The route asks `admit` once the tree is verified and held to the seat's walk-up record, before
# anything is built — the eval-free password check (./auth.nix). It asks `provision` once the home
# is built, before activating it — the runtime realization of the account (./provision.nix). The
# route owns everything else: fetch, verify, the walk-up record, build, GC root, activation, program
# scope and provenance.
{
  pkgs,
  authScript,
  provisionScript,
  # `users/<u>/identity.json`, single-sourced from ../published.nix.
  identityOf,
}:
pkgs.writeShellApplication {
  name = "contract-greeter-gate";
  runtimeInputs = [
    authScript
    provisionScript
  ];
  text = ''
    case "''${1:-}:$#" in
      admit:3) exec contract-greeter-auth "$2" "$3" ;;
      provision:4) exec contract-greeter-provision "$3" "$2/${identityOf "$3"}" "$4" ;;
      *)
        echo "usage: contract-greeter-gate admit <src> <username> | provision <src> <username> <mode>" >&2
        exit 2
        ;;
    esac
  '';
}
