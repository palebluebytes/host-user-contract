"""contract-greeter-first-home: a declared account's first home, waited for at the login prompt.

One connection on the first-home socket, framed as greetd frames its own and handed over by systemd
as this program's stdin (ADR-0032). The broker opens it once greetd has accepted the account's
password, and asks {"type": "first-home", "username"}. The answer is any number of {"type":
"progress", "stage"} and {"type": "notice", "text"} messages, then exactly one:

  {"type": "ok"}                  the account has a home, or gets its last one back in a moment (the
                                  follow restores it): nothing to wait for, or no longer
  {"type": "refused", "reason"}   it does not, and the session starts without: a line saying so

It runs as root, because the broker holds no power, and this is all it does with it: start the one
unit that brings a FOLLOWED account's home (../follow.nix) — the one a login starts anyway — and read
that follow's status record (../follow-status.nix) and the counts in its Nix log. It names a stage
and a cause in the seat's own words, so nothing the home's Nix says reaches the login screen, and a
name the seat does not follow is told nothing.

A source that cannot be reached is tried once more, as a walk-up's is; the follow goes on trying
afterwards on its own. The wait ends after the seat's limit, or when the login is abandoned; the
follow is systemd's, and ends for neither.
"""

import json
import os
import pwd
import socket
import subprocess
import sys
import time

from greetd_framing import Peer
from nix_log import Tail
from progress import Stage

SYSTEMCTL = "@systemctl@"

with open("@seatFile@") as f:
    SEAT = json.load(f)

STAGES = SEAT["stages"]
INTERVAL = SEAT["progressInterval"]
FIRST_HOME = SEAT["firstHome"]
CAUSES = FIRST_HOME["causes"]

WITHOUT = FIRST_HOME["without"]
TOO_LONG = "your home is taking long, starting without it: it comes when ready"

# How often the record is looked at, and systemd asked whether the follow still runs, in seconds.
LOOK = 0.5
ASK = 2
# How long after a failed fetch the follow is asked for again: what a fetch leaves between attempts.
RETRY = 5
# How a follow ends, in its record; before that it is in one of the route's stages.
ENDS = ("done", "failed", "retrying")


def journal(message):
    print(f"greeter: {message}", file=sys.stderr, flush=True)


class Follow:
    """The follow of one account: its unit, its record and its log."""

    def __init__(self, user):
        self.unit = f"{FIRST_HOME['unitPrefix']}-{user}.service"
        self.status = os.path.join(FIRST_HOME["runDir"], user, "status")
        self.state = os.path.join(FIRST_HOME["stateDir"], user)
        self.mark = os.path.join(pwd.getpwnam(user).pw_dir, FIRST_HOME["activeMark"])

    def has_home(self):
        """Is a home active, or rooted for the follow to restore? The follow's own two questions."""
        return os.path.islink(self.mark) or os.path.exists(
            os.path.join(self.state, "home")
        )

    def log(self):
        return Tail(os.path.join(self.state, FIRST_HOME["progressLog"]))

    def record(self):
        try:
            with open(self.status) as f:
                record = json.load(f)
            known = record["state"] in ENDS or record["state"] in STAGES
            return record if known and isinstance(record["run"], str) else None
        except (OSError, ValueError, LookupError, TypeError):
            return None

    def start(self):
        self._systemctl("start", "--no-block", self.unit)

    def over(self):
        """Is the unit neither running, nor waiting to?"""
        shown = self._systemctl("show", "-p", "ActiveState,Job", self.unit)
        props = dict(p.split("=", 1) for p in shown.splitlines() if "=" in p)
        return props.get("ActiveState") in ("inactive", "failed") and not props.get(
            "Job"
        )

    @staticmethod
    def _systemctl(*args):
        return subprocess.run(
            [SYSTEMCTL, *args],
            check=True,
            timeout=10,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            text=True,
        ).stdout


class Wait:
    """What a follow's record comes to, as the broker's messages."""

    def __init__(self, peer, follow):
        self.peer = peer
        self.follow = follow
        self.until = time.monotonic() + FIRST_HOME["limit"]
        # What the record said before this login asked: an earlier follow's end is not an answer.
        self.before = follow.record()
        if self.before is not None and self.before["state"] not in ENDS:
            self.before = None
        self.run = None
        self.name = None
        self.stage = Stage("", time.monotonic())
        self.log = None
        self.announced = set()
        self.said = time.monotonic()
        # The runs that could not fetch, and when the follow is asked for again.
        self.failed = set()
        self.again = None

    def answer(self):
        """The one message that ends the wait, or None when nobody is left to read it."""
        self.follow.start()
        ask, over = time.monotonic() + ASK, False
        while not self.peer.hung_up():
            now = time.monotonic()
            if now >= self.until:
                return TOO_LONG
            record = self.follow.record()
            if record is not None and record != self.before:
                end = self._heard(record)
                if end is not None:
                    return end
            if self.again is not None and now >= self.again:
                self.again = None
                self.follow.start()
            elif now >= ask:
                # Twice in a row with nothing recorded in between: it ended and did not say how.
                was_over, over = over, self.again is None and self.follow.over()
                if was_over and over and self.follow.record() == record:
                    journal(f"{self.follow.unit} ended without saying how")
                    return WITHOUT
                ask = now + ASK
            self._update()
            time.sleep(LOOK)
        journal("the login was abandoned; the follow goes on")
        return None

    def _heard(self, record):
        """What `record` says that was not said yet; how the wait ends, if it does: "" for a home."""
        state = record["state"]
        if state == "done":
            return "" if self.follow.has_home() else WITHOUT
        if state in ENDS:
            cause = record.get("cause")
            why = CAUSES[cause if cause in CAUSES else "error"]
            if state == "retrying" and record["run"] not in self.failed:
                self.failed.add(record["run"])
                if len(self.failed) == 1:
                    self._say(f"{why}, trying again")
                    self.name = None
                    self.again = time.monotonic() + RETRY
                    return None
            elif state == "retrying":
                return None
            return f"{WITHOUT}: {why}"
        if (record["run"], state) != (self.run, self.name):
            self._begin(record["run"], state)
        return None

    def _begin(self, run, name):
        self._read()
        if run != self.run:
            # Each run writes a log of its own.
            self.log = None if INTERVAL is None else self.follow.log()
        self.run, self.name = run, name
        self.stage = self.stage.then(STAGES[name], time.monotonic())
        # A retry goes through its stages again; each is announced once.
        if name not in self.announced:
            self.announced.add(name)
            self.peer.send({"type": "progress", "stage": name})
            self.said = time.monotonic()

    def _say(self, text):
        self.peer.send({"type": "notice", "text": text})
        self.said = time.monotonic()

    def _update(self):
        now = time.monotonic()
        if INTERVAL is None or self.name is None or now < self.said + INTERVAL:
            return
        self._read()
        self.peer.update(self.stage.line(now))
        self.said = now

    def _read(self):
        try:
            for line in self.log.read() if self.log is not None else ():
                self.stage.feed(line)
        except OSError as e:
            # A line for the eye never costs the login.
            journal(f"cannot read Nix's log, so only the time is shown: {e}")


def answer(peer):
    request = peer.read(limit=4096)
    user = request["username"]
    if request["type"] != "first-home" or user not in FIRST_HOME["accounts"]:
        journal("asked for the first home of an account this seat does not follow")
        return WITHOUT
    follow = Follow(user)
    if follow.has_home():
        return ""
    journal(f"'{user}' has no home here yet: waiting for the first one")
    return Wait(peer, follow).answer()


def main():
    peer = Peer(socket.socket(fileno=sys.stdin.fileno()))
    try:
        end = answer(peer)
    except Exception as e:  # noqa: BLE001 — whatever it is, the session opens
        journal(f"cannot wait for a first home: {type(e).__name__}: {e}")
        end = WITHOUT
    if end is not None:
        peer.send({"type": "refused", "reason": end} if end else {"type": "ok"})
    return 0


sys.exit(main())
