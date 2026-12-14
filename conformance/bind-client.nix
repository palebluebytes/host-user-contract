# `contract-bind-client`: the greeter's bind socket spoken as the broker speaks it (./bind_client.py),
# for the VM tests that ask the root helper directly rather than through a front end. Packaged as the
# greeter's own Python programs are, with the same framing module (../greeter/python.nix).
{ pkgs }:
(import ../greeter/python.nix { inherit pkgs; }).program "contract-bind-client" ./bind_client.py { }
