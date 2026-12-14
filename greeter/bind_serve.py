"""contract-greeter-bind-serve: one connection on the bind socket, framed as greetd frames its own.

The connection is this program's stdin (systemd hands it over, one instance per connection). It
reads one request — {"type": "request", "url", "username", "password"} — runs the bind helper on it,
and answers with any number of {"type": "progress", "stage"} messages, then exactly one
{"type": "refused", "reason"} or {"type": "ok", "desktop"} (ADR-0032). Each message is a
native-endian u32 length, then the JSON.

A connection that drops does not stop the bind: the helper runs to completion, and only the
answers nobody is left to read are lost. The helper answers on stdout, a line each — `progress
<stage>`, `refused <reason>`, `ok <desktop>` — and everything it says on stderr goes to the journal.
"""

import socket
import subprocess
import sys
import threading

from greetd_framing import Framed

BIND = "@bind@"
FIELDS = ("url", "username", "password")


class Peer(Framed):
    """The broker's end of the connection; writes to it fail quietly once it has gone."""

    gone = False

    def send(self, msg):
        if self.gone:
            return
        try:
            self.write(msg)
        except OSError:
            self.gone = True
            print(
                "greeter: the broker's connection dropped; the bind runs to completion",
                file=sys.stderr,
                flush=True,
            )


def main():
    peer = Peer(socket.socket(fileno=sys.stdin.fileno()))
    try:
        request = peer.read(limit=65536)
        fields = [request[k] for k in FIELDS]
        if request.get("type") != "request" or not all(
            isinstance(f, str) for f in fields
        ):
            raise ValueError("not a bind request")
    except (ConnectionError, OSError, ValueError, KeyError, TypeError) as e:
        print(f"greeter: a malformed bind request ({e})", file=sys.stderr, flush=True)
        peer.send({"type": "refused", "reason": "a malformed bind request"})
        return 1
    if any("\n" in f for f in fields):
        peer.send(
            {"type": "refused", "reason": "a line break in the URL, name or password"}
        )
        return 1

    helper = subprocess.Popen(
        [BIND],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        errors="replace",
    )

    def journal():
        for line in helper.stderr:
            sys.stderr.write(line)
            sys.stderr.flush()

    reader = threading.Thread(target=journal)
    reader.start()
    helper.stdin.write("".join(f + "\n" for f in fields))
    helper.stdin.close()

    desktop = None
    reason = None
    for line in helper.stdout:
        line = line.rstrip("\n")
        if line.startswith("progress "):
            peer.send({"type": "progress", "stage": line[len("progress ") :]})
        elif line.startswith("refused ") and reason is None:
            reason = line[len("refused ") :]
        elif line == "ok" or line.startswith("ok "):
            desktop = line[3:]
    status = helper.wait()
    reader.join()

    if status == 0 and desktop is not None:
        peer.send({"type": "ok", "desktop": desktop})
        return 0
    peer.send(
        {
            "type": "refused",
            "reason": reason or "the bind failed; the seat's journal says why",
        }
    )
    return 1


sys.exit(main())
