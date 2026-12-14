"""contract-greeter-bind-serve: one connection on the bind socket, framed as greetd frames its own.

The connection is this program's stdin (systemd hands it over, one instance per connection). It
reads one request — {"type": "request", "url", "username", "password"} — runs the bind helper on it,
and answers with any number of {"type": "progress", "stage"} messages, then exactly one
{"type": "refused", "reason"} or {"type": "ok", "desktop"} (ADR-0032). Each message is a
native-endian u32 length, then the JSON.

A connection that drops does not stop the bind: the helper runs to completion, and only the
answers nobody is left to read are lost. Everything the helper says goes to the journal.
"""

import json
import socket
import struct
import subprocess
import sys
import threading

BIND = "@bind@"
FIELDS = ("url", "username", "password")


class Peer:
    """The broker's end of the connection; writes to it fail quietly once it has gone."""

    def __init__(self, sock):
        self.sock = sock
        self.gone = False

    def _read(self, n):
        buf = b""
        while len(buf) < n:
            chunk = self.sock.recv(n - len(buf))
            if not chunk:
                raise ConnectionError("the connection closed before the request")
            buf += chunk
        return buf

    def read(self):
        (n,) = struct.unpack("=I", self._read(4))
        if n > 65536:
            raise ValueError("the request is too long")
        return json.loads(self._read(n))

    def send(self, msg):
        if self.gone:
            return
        body = json.dumps(msg).encode()
        try:
            self.sock.sendall(struct.pack("=I", len(body)) + body)
        except OSError:
            self.gone = True
            print(
                "greeter: the broker's connection dropped; the bind runs to completion",
                file=sys.stderr,
                flush=True,
            )


def reason_of(lines):
    """Why the bind failed, in the helper's own words: its last verdict, or its last line."""
    for line in reversed(lines):
        text = line.strip()
        if text.startswith("greeter: "):
            return text[len("greeter: ") :]
        if text.startswith("contract-greeter[") and "]: " in text:
            return text.split("]: ", 1)[1]
    for line in reversed(lines):
        if line.strip():
            return line.strip()
    return "the bind failed"


def main():
    peer = Peer(socket.socket(fileno=sys.stdin.fileno()))
    try:
        request = peer.read()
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
    said = []

    def journal():
        for line in helper.stderr:
            sys.stderr.write(line)
            sys.stderr.flush()
            said.append(line)

    reader = threading.Thread(target=journal)
    reader.start()
    helper.stdin.write("".join(f + "\n" for f in fields))
    helper.stdin.close()

    desktop = None
    for line in helper.stdout:
        line = line.rstrip("\n")
        if line.startswith("progress "):
            peer.send({"type": "progress", "stage": line[len("progress ") :]})
        elif line == "ok" or line.startswith("ok "):
            desktop = line[3:]
    status = helper.wait()
    reader.join()

    if status == 0 and desktop is not None:
        peer.send({"type": "ok", "desktop": desktop})
        return 0
    peer.send({"type": "refused", "reason": reason_of(said)})
    return 1


sys.exit(main())
