# What the VMs that TYPE AT THE GREETER share (./bind-loop-vm.nix, ./first-home-vm.nix): each boots
# ./seat-vm.nix's live greeter, with agreety on tty1, and starts a stand-in desktop that says which
# session it is in.
let
  # Where a stand-in desktop says what it is, in its user's home (`sessionMarker`).
  sessionFile = ".seat-session";
in
{
  inherit sessionFile;

  # A stand-in desktop's command: it records who it runs as, in which logind session, and `name`, one
  # word the shell may work out, then stays up, so the session can be inspected while it is live.
  sessionMarker =
    name: ''echo "$(id -un) $XDG_SESSION_ID ${name}" > "$HOME/${sessionFile}"; exec sleep infinity'';

  # testScript lines for a LIVE GREETER: reading tty1 as the person at it does, and the session a login
  # opened, whose desktop is a `sessionMarker`.
  script = ''
    import re

    session_file = "${sessionFile}"

    def session_of(user):
        """The live session a login opened: who its desktop runs as, the logind session it is in, and
        which desktop it is."""
        machine.wait_for_file(f"/home/{user}/{session_file}", timeout=600)
        who, sid, desktop = machine.succeed(f"cat /home/{user}/{session_file}").split()
        assert who == user, f"the desktop runs as {who}, not {user}"
        show = lambda p: machine.succeed(f"loginctl show-session {sid} -p {p} --value").strip()
        assert show("Name") == user, show("Name")
        assert show("Class") == "user", show("Class")
        assert show("Seat") == "seat0", show("Seat")
        machine.wait_for_unit(f"user@{machine.succeed(f'id -u {user}').strip()}.service")
        return sid, desktop

    def end_session(user, sid):
        """Log out, and wait for the seat to be the greeter's again."""
        machine.succeed(f"loginctl terminate-session {sid}")
        machine.succeed(f"rm -f /home/{user}/{session_file}")
        greeter_waiting()

    def greeter_waiting():
        machine.wait_until_succeeds("pgrep -u greeter -f bin/contract-greeter-broker")
        machine.wait_until_succeeds("pgrep -u greeter -x agreety")

    def tty_lines():
        return [l.rstrip() for l in machine.get_tty_text("1").splitlines() if l.strip()]

    def screen():
        """tty1 with every blank removed, so a line the console wrapped still reads whole."""
        return "".join(machine.get_tty_text("1").split())

    def tty_at(prompt):
        """Wait until tty1's last line ends with `prompt`: the question asked NOW, not one on the
        screen that was already answered."""
        retry(lambda _: (lines := tty_lines()) != [] and lines[-1].endswith(prompt), 600)

    def shown_until(done):
        """Everything tty1 showed until `done()`: the session clears the screen when it starts."""
        seen = ""
        for _ in range(3000):
            # Asked before the look, so the look that ends the wait is kept: what `done` waits for
            # can arrive together with the last thing shown before it.
            finished = done()
            seen += screen()
            if finished:
                return seen
        raise Exception("the login never got there")
  '';
}
