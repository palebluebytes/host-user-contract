# `contract-bind-client`: the greeter's bind socket spoken as the broker speaks it (./bind_client.py),
# for the VM tests that ask the root helper directly rather than through a front end.
{ pkgs }:
pkgs.writeTextFile {
  name = "contract-bind-client";
  destination = "/bin/contract-bind-client";
  executable = true;
  text = "#!${pkgs.python3}/bin/python3\n" + builtins.readFile ./bind_client.py;
  meta.mainProgram = "contract-bind-client";
}
