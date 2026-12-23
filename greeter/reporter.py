"""What the broker is told of a home on its way: each stage as it begins, and how far along it is.

The bind socket's server (./bind_serve.py) and the first-home socket's (./first_home.py) both follow
an arrival's stages and Nix's log beside them, each from a source of its own. This is the half they
share (ADR-0032): a stage is one {"type": "progress"} message, sent once however often a retry goes
through it, and within it a {"type": "notice"} line every `interval` seconds.
"""

import sys
import time

from progress import Stage


class Reporter:
    def __init__(self, peer, stages, interval, log=None):
        self.peer = peer
        # What the person reads for each stage, and the seconds between lines within one, or None.
        self.stages = stages
        self.interval = interval
        # Nix's log (`nix_log.Tail`), or None when there is none to read.
        self.log = log
        # The stage under way: None before the first and while waiting for the next (`wait`).
        self.name = None
        self.stage = None
        self.announced = set()
        self.said = time.monotonic()

    def begin(self, name):
        """The stage `name` began."""
        words, now = self.stages.get(name, name), time.monotonic()
        if self.name is None:
            self.stage = Stage(words, now)
        else:
            self._read()
            self.stage = self.stage.then(words, now)
        self.name = name
        if name not in self.announced:
            self.announced.add(name)
            self.peer.send({"type": "progress", "stage": name})
            self.said = time.monotonic()

    def wait(self, words, first=None):
        """No stage is under way, and one is to come: `words` say so, and how long it takes, after the
        line `first` if there is something else to say first."""
        self.name = None
        self.stage = Stage(words, time.monotonic())
        self.say(first or words)

    def say(self, text):
        self.peer.send({"type": "notice", "text": text})
        self.said = time.monotonic()

    def due(self):
        """How many seconds until the person is to hear how far along it is, or None for never."""
        if self.interval is None or self.stage is None:
            return None
        return max(0, self.said + self.interval - time.monotonic())

    def update(self):
        """How far along it is, now."""
        if self.name is not None:
            self._read()
        now = time.monotonic()
        self.peer.update(self.stage.line(now))
        self.said = now

    def _read(self):
        """What Nix logged since the last time, for the stage under way."""
        try:
            for line in self.log.read() if self.log is not None else ():
                self.stage.feed(line)
        except OSError as e:
            # A line for the eye never costs the login.
            print(
                f"greeter: cannot read Nix's log, so only the time is shown: {e}",
                file=sys.stderr,
                flush=True,
            )
