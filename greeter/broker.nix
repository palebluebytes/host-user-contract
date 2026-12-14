# The greeter's two Python programs (ADR-0032), standard library only, each a file of its own so the
# Python linter reads it:
#
#   - the BROKER (./broker.py), which greetd runs as its default session as the unprivileged
#     `greeter` user. It runs the seat's front end with GREETD_SOCK pointing at itself and speaks
#     greetd's protocol to it: a declared account's conversation passes through to greetd, a
#     walk-up's is held here until the bind helper has realized the account. It chooses the session
#     the front end asked for among the seat's own (`contract-desktop <name>` markers).
#   - the bind socket's SERVER (./bind_serve.py), root, one instance per connection: the framing in
#     front of the bind helper's line-oriented CLI (./bind.nix), so the helper itself stays a plain
#     program to drive from a shell.
{
  pkgs,
  # { declared = { <user> = "<desktop or empty>"; }; desktops = [ <name> ]; session = <launcher>;
  #   bindSocket = <path>; frontEnd = <command>; sessions = <XDG_DATA_DIRS for the front end>; }
  seatFile,
  # The bind helper, `contract-greeter-bind`.
  bindScript,
}:
let
  python = name: file: replacements: {
    inherit name;
    destination = "/bin/${name}";
    executable = true;
    text =
      "#!${pkgs.python3}/bin/python3\n"
      + builtins.replaceStrings (builtins.attrNames replacements) (builtins.attrValues replacements) (
        builtins.readFile file
      );
    meta.mainProgram = name;
  };
in
{
  broker = pkgs.writeTextFile (
    python "contract-greeter-broker" ./broker.py { "@seatFile@" = "${seatFile}"; }
  );
  bindServe = pkgs.writeTextFile (
    python "contract-greeter-bind-serve" ./bind_serve.py {
      "@bind@" = pkgs.lib.getExe bindScript;
    }
  );
}
