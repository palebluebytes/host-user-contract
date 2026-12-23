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
from reporter import Reporter

SYSTEMCTL = "@systemctl@"

with open("@seatFile@") as f:
    SEAT = json.load(f)

STAGES = SEAT["stages"]
INTERVAL = SEAT["progressInterval"]
FIRST_HOME = SEAT["firstHome"]
CAUSES = FIRST_HOME["causes"]

WITHOUT = FIRST_HOME["without"]
WAITING = "waiting for your home"
TOO_LONG = "your home is taking long, starting without it: it comes when ready"

# How often the record is looked at, and systemd asked whether the follow still runs, in seconds.
LOOK = 0.5
ASK = 2
# How long after a failed fetch the follow is asked for again.
RETRY = FIRST_HOME["fetchPause"]
# How a follow ends, in its record; before that it is in one of the route's stages.
ENDS = FIRST_HOME["ends"]

# The two messages a wait can end with.
OK = {"type": "ok"}


def refused(reason):
    return {"type": "refused", "reason": reason}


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
        """Was a home successfully activated for the account here, and is it there or restored in a
        moment? The follow's own question (`hasHome`, ../follow.nix): one that is only rooted, its
        activation under way or failed, is none."""
        return os.path.islink(self.mark) or all(
            os.path.exists(os.path.join(self.state, FIRST_HOME[name]))
            for name in ("activatedKey", "rootedHome")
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
        self.waiting = self.before is None or self.before["state"] in ENDS
        if not self.waiting:
            self.before = None
        self.run = None
        self.report = Reporter(peer, STAGES, INTERVAL)
        # The runs that could not fetch, and when the follow is asked for again.
        self.failed = set()
        self.again = None

    def answer(self):
        """The one message that ends the wait, or None when nobody is left to read it."""
        self.follow.start()
        if self.waiting:
            # It may be a while before the follow says anything: it starts once the network is up, and
            # runs once any other follow of the account's is over.
            self.report.wait(WAITING)
        ask, over = time.monotonic() + ASK, False
        while not self.peer.hung_up():
            now = time.monotonic()
            if now >= self.until:
                return refused(TOO_LONG)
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
                    return refused(WITHOUT)
                ask = now + ASK
            if self.report.due() == 0:
                self.report.update()
            time.sleep(LOOK)
        journal("the login was abandoned; the follow goes on")
        return None

    def _heard(self, record):
        """Say what `record` says that was not said yet; the message that ends the wait, if it does."""
        state = record["state"]
        if state in ENDS and self.follow.has_home():
            return OK
        if state == "done":
            return refused(WITHOUT)
        if state in ENDS:
            cause = record.get("cause")
            why = CAUSES[cause if cause in CAUSES else "error"]
            if state == "retrying" and record["run"] not in self.failed:
                self.failed.add(record["run"])
                if len(self.failed) == 1:
                    self.report.wait(WAITING, first=f"{why}, trying again")
                    self.again = time.monotonic() + RETRY
                    return None
            elif state == "retrying":
                return None
            return refused(f"{WITHOUT}: {why}")
        if (record["run"], state) != (self.run, self.report.name):
            if record["run"] != self.run and INTERVAL is not None:
                # Each run writes a log of its own.
                self.report.log = self.follow.log()
            self.run = record["run"]
            self.report.begin(state)
        return None


def answer(peer):
    """The one message that ends the connection, or None when nobody is left to read it."""
    request = peer.read(limit=4096)
    user = request["username"]
    if request["type"] != "first-home" or user not in FIRST_HOME["accounts"]:
        journal("asked for the first home of an account this seat does not follow")
        return refused(WITHOUT)
    follow = Follow(user)
    if follow.has_home():
        return OK
    journal(f"'{user}' has no home here yet: waiting for the first one")
    return Wait(peer, follow).answer()


def main():
    peer = Peer(socket.socket(fileno=sys.stdin.fileno()))
    try:
        end = answer(peer)
    except Exception as e:  # noqa: BLE001 — whatever it is, the session opens
        journal(f"cannot wait for a first home: {type(e).__name__}: {e}")
        end = refused(WITHOUT)
    if end is not None:
        peer.send(end)
    return 0


sys.exit(main())
