# The login UI greetd runs on the seat's console — the replaceable half (ADR-0017), and the only part
# of the greeter that faces the person at the keyboard. It runs as greetd's unprivileged `greeter`
# user, so it holds no power of its own; it asks for one of two things, and greetd and the bind
# helper do the rest:
#
#   - a DECLARED account (one this seat's own config defines, bound or not): username and password
#     only. greetd authenticates it through PAM; its home is the one the seat already follows, so
#     nothing is fetched or built at the prompt.
#   - anyone else, the WALK-UP: flake URL, username, password, handed over the bind socket to the
#     root helper (./bind.nix), which fetches, authenticates, selects, builds and provisions, then
#     answers with the desktop to launch. The account it realized carries the identity's password,
#     so greetd's PAM login with the same password succeeds.
#
# Either way the SESSION is greetd's: `start_session` opens it through PAM as the user, so it is a
# real logind session — its own seat, runtime dir and user manager — and the launcher
# (`contract-greeter-session`) renders the desktop inside it.
#
# The program itself is ./ui.py, a file of its own so the Python linter reads it.
{
  pkgs,
  # { declared = { <user> = "<desktop or empty>"; }; session = <launcher>; bindSocket = <path>; }
  seatFile,
}:
pkgs.writeTextFile {
  name = "contract-greeter";
  destination = "/bin/contract-greeter";
  executable = true;
  text =
    "#!${pkgs.python3}/bin/python3\n"
    + builtins.replaceStrings [ "@seatFile@" ] [ "${seatFile}" ] (builtins.readFile ./ui.py);
  meta.mainProgram = "contract-greeter";
}
