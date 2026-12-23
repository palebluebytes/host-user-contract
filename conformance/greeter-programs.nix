# Conformance domain: the greeter's Python programs (../greeter/python.nix), each at its own seam and
# with nothing else of a seat running, so what a VM can only show happening once is covered here case
# by case (ADR-0032):
#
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
  programs = import ../greeter/broker.nix {
    inherit pkgs bindScript;
    seatFile = "seat.json";
  };
  test =
    name: file:
    pkgs.runCommand "contract-greeter-${name}-test"
      {
        BROKER = pkgs.lib.getExe programs.broker;
        BIND_SERVE = pkgs.lib.getExe programs.bindServe;
      }
      ''
        ${python.interpreter} ${file} -v
        touch $out
      '';
in
{
  drvs = {
    greeterBroker = test "broker" ./broker_test.py;
  };
  assertions = [ ];
}
