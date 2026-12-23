# Conformance domain: the greeter's Python programs (../greeter/python.nix), each at its own seam and
# with nothing else of a seat running, so what a VM can only show happening once is covered here case
# by case (ADR-0032):
#
#   progress     the line a person reads while their home arrives — a pure function of Nix's log
#   nix-log      reading that log while Nix writes it
#   bind-serve   the bind socket's server, against a stand-in bind helper
#   first-home   the first-home socket's server, against a follow the test plays
#   broker       the broker, between a stand-in greetd and front ends that behave as real ones do
#
# The programs are the shipped ones, packaged as a seat packages them; only what they talk to is the
# test's. Each reads the seat file from its working directory, where the test writes it.
{ pkgs }:
let
  python = import ../greeter/python.nix { inherit pkgs; };
  # The bind helper's stand-in: Python code each test hands over.
  bindScript = pkgs.writeShellScriptBin "contract-greeter-bind" ''
    exec ${python.interpreter} -c "$HELPER"
  '';
  # systemd's: it notes what it is asked to start, and says of the unit what the test wrote.
  systemctl = pkgs.writeShellScript "systemctl" ''
    [ ! -e broken ] || exit 1
    case "$1" in
      start) echo "$*" >> starts ;;
      show) cat unit ;;
    esac
  '';
  programs = import ../greeter/broker.nix {
    inherit pkgs bindScript;
    systemctl = "${systemctl}";
    seatFile = "seat.json";
  };
  test =
    name: file:
    pkgs.runCommand "contract-greeter-${name}-test"
      {
        BROKER = pkgs.lib.getExe programs.broker;
        BIND_SERVE = pkgs.lib.getExe programs.bindServe;
        FIRST_HOME = pkgs.lib.getExe programs.firstHome;
      }
      ''
        ${python.interpreter} ${file} -v
        touch $out
      '';
in
{
  drvs = {
    greeterProgress = test "progress" ./progress_test.py;
    greeterNixLog = test "nix-log" ./nix_log_test.py;
    greeterBroker = test "broker" ./broker_test.py;
    greeterFirstHome = test "first-home" ./first_home_test.py;
    greeterBindServe = test "bind-serve" ./bind_serve_test.py;
  };
  assertions = [ ];
}
