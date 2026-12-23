"""contract-greeter-bind-serve: one connection on the bind socket, framed as greetd frames its own.

The connection is this program's stdin (systemd hands it over, one instance per connection). It
reads one request — {"type": "request", "url", "username", "password"} — runs the bind helper on it,
and answers with any number of {"type": "progress", "stage"} messages, one per stage, and
{"type": "notice", "text"} ones, then exactly one {"type": "refused", "reason"} or
{"type": "ok", "desktop"} (ADR-0032). Each message is a native-endian u32 length, then the JSON.

A NOTICE is a line for the person waiting: that a fetch failed and is tried once more, and, every
`contract.greeter.progressInterval` seconds within a stage, how far along it is. The numbers come
from Nix's own log, which the helper's Nix writes to the file CONTRACT_PROGRESS_LOG names, in a
directory only root opens and which goes when the bind ends. Only counts are read from it and only
our own words are sent (./progress.py): its text is the walk-up's, whom nobody has met yet. With no
interval there is no log.

A connection that drops does not stop the bind: the helper runs to completion, and only the
answers nobody is left to read are lost. The helper answers on stdout, a line each — `progress
<stage>`, `retrying`, `refused <reason>`, `ok <desktop>` — and everything it says on stderr goes to
the journal.
"""

import json
import os
import queue
import re
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
from urllib.parse import parse_qs, urlsplit

from greetd_framing import Peer
from nix_log import Tail
from progress import Stage

BIND = "@bind@"
FIELDS = ("url", "username", "password")

with open("@seatFile@") as f:
    SEAT = json.load(f)

# What the person reads for each stage, and how often a stage says how far along it is, or None.
STAGES = SEAT["stages"]
INTERVAL = SEAT["progressInterval"]


def journal(message):
    print(f"greeter: {message}", file=sys.stderr, flush=True)


# The forges a source may name by a scheme of their own, and the host each means.
FORGES = {"github": "github.com", "gitlab": "gitlab.com", "sourcehut": "git.sr.ht"}


def _host(url):
    """The host a source's URL names, never the credentials beside it; None if not a plain one."""
    try:
        parts = urlsplit(url)
        if parts.scheme in FORGES:
            host = parse_qs(parts.query).get("host", [FORGES[parts.scheme]])[0]
        else:
            host = parts.hostname or ""
    except ValueError:
        return None
    return host if re.fullmatch(r"[A-Za-z0-9.-]{1,40}", host) else None


def retry_line(url, inputs):
    """What the person reads when a fetch failed and is tried once more: their source at `url`, or,
    when `inputs`, something that source names in turn."""
    if inputs:
        return "can't fetch your home's sources, trying again"
    return f"can't reach {_host(url) or 'your source'}, trying again"


class Relay:
    """What the helper says, as the broker's messages, and how far along it is in between."""

    def __init__(self, peer, url, log):
        self.peer = peer
        self.url = url
        # Nix's log (`Tail`), or None when nobody asked for progress within a stage.
        self.log = log
        self.name = None
        self.stage = Stage("", time.monotonic())
        self.announced = set()
        self.said = time.monotonic()
        self.desktop = None
        self.reason = None

    def run(self, stdout):
        lines = queue.SimpleQueue()

        def read():
            for line in stdout:
                lines.put(line.rstrip("\n"))
            lines.put(None)

        threading.Thread(target=read, daemon=True).start()
        while True:
            try:
                line = lines.get(timeout=self._until_update())
            except queue.Empty:
                self._update()
                continue
            if line is None:
                return
            self._heard(line)

    def _until_update(self):
        if self.log is None or self.name is None:
            return None
        return max(0, self.said + INTERVAL - time.monotonic())

    def _update(self):
        self._read()
        self.peer.update(self.stage.line(time.monotonic()))
        self.said = time.monotonic()

    def _read(self):
        """What Nix logged since the last time, for the stage under way."""
        try:
            for line in self.log.read() if self.log is not None else ():
                self.stage.feed(line)
        except OSError as e:
            # A line for the eye never costs the login.
            journal(f"cannot read Nix's log, so only the time is shown: {e}")

    def _heard(self, line):
        if line.startswith("progress "):
            self._begin(line[len("progress ") :])
        elif line == "retrying":
            # The refusal that led to this is not the login's answer.
            self.reason = None
            text = retry_line(self.url, inputs=self.name == "building")
            self.peer.send({"type": "notice", "text": text})
            self.said = time.monotonic()
        elif line.startswith("refused ") and self.reason is None:
            self.reason = line[len("refused ") :]
        elif line == "ok" or line.startswith("ok "):
            self.desktop = line[3:]

    def _begin(self, name):
        self._read()
        self.name = name
        self.stage = self.stage.then(STAGES.get(name, name), time.monotonic())
        # A retry goes through its stages again; each is announced once.
        if name not in self.announced:
            self.announced.add(name)
            self.peer.send({"type": "progress", "stage": name})
            self.said = time.monotonic()


def bind(peer, fields, log):
    """Run the bind helper on `fields`, its Nix logging to `log` if that is a path."""
    env = dict(os.environ)
    env.pop("CONTRACT_PROGRESS_LOG", None)
    if log is not None:
        env["CONTRACT_PROGRESS_LOG"] = log
    helper = subprocess.Popen(
        [BIND],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        errors="replace",
        env=env,
    )

    def to_journal():
        for line in helper.stderr:
            sys.stderr.write(line)
            sys.stderr.flush()

    reader = threading.Thread(target=to_journal, daemon=True)
    reader.start()
    helper.stdin.write("".join(f + "\n" for f in fields))
    helper.stdin.close()

    relay = Relay(peer, fields[0], None if log is None else Tail(log))
    relay.run(helper.stdout)
    status = helper.wait()
    reader.join()
    return status, relay


def main():
    # Stopped by systemd, it still takes the log with it.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))
    peer = Peer(socket.socket(fileno=sys.stdin.fileno()))
    try:
        request = peer.read(limit=65536)
        fields = [request[k] for k in FIELDS]
        if request.get("type") != "request" or not all(
            isinstance(f, str) for f in fields
        ):
            raise ValueError("not a bind request")
    except (ConnectionError, OSError, ValueError, KeyError, TypeError) as e:
        journal(f"a malformed bind request ({e})")
        peer.send({"type": "refused", "reason": "a malformed bind request"})
        return 1
    if any("\n" in f for f in fields):
        peer.send(
            {"type": "refused", "reason": "a line break in the URL, name or password"}
        )
        return 1

    if INTERVAL is None:
        status, relay = bind(peer, fields, None)
    else:
        with tempfile.TemporaryDirectory(prefix="contract-greeter-") as private:
            log = os.path.join(private, "nix-log")
            os.close(os.open(log, os.O_CREAT | os.O_EXCL, 0o600))
            status, relay = bind(peer, fields, log)

    if peer.gone:
        journal("the broker's connection dropped; the bind ran to completion")
    if status == 0 and relay.desktop is not None:
        peer.send({"type": "ok", "desktop": relay.desktop})
        return 0
    peer.send(
        {
            "type": "refused",
            "reason": relay.reason or "the bind failed; the seat's journal says why",
        }
    )
    return 1


sys.exit(main())
