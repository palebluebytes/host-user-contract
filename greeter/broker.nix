# The greeter's three Python programs (ADR-0032), packaged by ./python.nix, all speaking greetd's
# framing through ./greetd_framing.py:
#
#   - the BROKER (./broker.py), which greetd runs as its default session as the unprivileged
#     `greeter` user. It runs the seat's front end with GREETD_SOCK pointing at itself and speaks
#     greetd's protocol to it: a declared account's conversation passes through to greetd, a
#     walk-up's is held here until the bind helper has realized the account. It chooses the session
#     the front end asked for among the seat's own (`contract-desktop <name>` markers).
#   - the bind socket's SERVER (./bind_serve.py), root, one instance per connection: the framing in
#     front of the bind helper's line-oriented CLI (./bind.nix), so the helper itself stays a plain
#     program to drive from a shell.
#   - the first-home socket's SERVER (./first_home.py), root, one instance per connection: it starts
#     the follow of a declared account that has no home here yet, and says how it goes.
{
  pkgs,
  # { declared = { <user> = "<desktop or empty>"; }; desktops = [ <name> ]; session = <launcher>;
  #   bindSocket = <path>; frontEnd = <command>; sessions = <the session list's data dir>;
  #   marker = <the marker command>; defaultEntry = <the published desktop's entry>;
  #   stages = { <stage> = <what the person reads>; };
  #   progressInterval = <seconds between updates within a stage, or null>;
  #   firstHome = { socket = <path>; accounts = [ <followed> ]; limit = <seconds to wait>;
  #     without = <what the person reads when there is no home>; } // <../follow.nix's `firstHome`>; }
  seatFile,
  # The bind helper, `contract-greeter-bind`.
  bindScript,
  systemctl ? "${pkgs.systemd}/bin/systemctl",
}:
let
  inherit (import ./python.nix { inherit pkgs; }) program;
in
{
  broker = program "contract-greeter-broker" ./broker.py { "@seatFile@" = "${seatFile}"; };
  bindServe = program "contract-greeter-bind-serve" ./bind_serve.py {
    "@bind@" = pkgs.lib.getExe bindScript;
    "@seatFile@" = "${seatFile}";
  };
  firstHome = program "contract-greeter-first-home" ./first_home.py {
    "@systemctl@" = systemctl;
    "@seatFile@" = "${seatFile}";
  };
}
