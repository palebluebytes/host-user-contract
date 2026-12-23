"""greetd's framing, the one copy: a native-endian u32 length, then a JSON message, each way.

greetd frames its protocol so, and the greeter frames its two helper sockets, bind and first-home,
the same way (ADR-0032). The broker, the server behind each socket and the tests' bind client all
speak it through this module.
"""

import json
import select
import socket
import struct


class Framed:
    """One end of a framed connection: read a message, write one, or ask and wait for the answer."""

    def __init__(self, sock):
        self.sock = sock

    def _read(self, n):
        buf = b""
        while len(buf) < n:
            chunk = self.sock.recv(n - len(buf))
            if not chunk:
                raise ConnectionError("the connection closed")
            buf += chunk
        return buf

    def read(self, limit=None):
        """The next message; a ValueError if it is longer than `limit` bytes."""
        (n,) = struct.unpack("=I", self._read(4))
        if limit is not None and n > limit:
            raise ValueError("the message is too long")
        return json.loads(self._read(n))

    def write(self, msg):
        body = json.dumps(msg).encode()
        self.sock.sendall(struct.pack("=I", len(body)) + body)

    def request(self, msg):
        self.write(msg)
        return self.read()

    def close(self):
        self.sock.close()


class Peer(Framed):
    """The broker's end, as a helper on one of the greeter's sockets holds it: a broker that has gone
    stops nothing, and what is said to it then is lost."""

    gone = False

    def send(self, msg):
        if self.gone:
            return
        try:
            self.write(msg)
        except OSError:
            self.gone = True

    def update(self, text):
        """A line that is worth sending only now: skipped while the broker is not reading, so a
        front end that stopped asking never holds the helper."""
        if not self.gone and select.select([], [self.sock], [], 0)[1]:
            self.send({"type": "notice", "text": text})

    def hung_up(self):
        """Has the broker closed its end? It says nothing after its request, so there is nothing else
        to read."""
        try:
            if not self.gone and select.select([self.sock], [], [], 0)[0]:
                self.gone = self.sock.recv(1, socket.MSG_PEEK) == b""
        except OSError:
            self.gone = True
        return self.gone


def connect(path):
    """A framed connection to the Unix socket at `path`."""
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        sock.connect(path)
    except OSError:
        sock.close()
        raise
    return Framed(sock)
