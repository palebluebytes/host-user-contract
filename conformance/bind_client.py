"""contract-bind-client: speak the greeter's bind socket as the broker does, for the VM tests.

Usage: contract-bind-client [--drop-after <stage>] <url> <username> <password>

Prints each message the helper sends, one per line — `progress <stage>`, `refused <reason>`,
`ok <desktop>` — and exits 0 on ok, 1 on a refusal. With --drop-after, it hangs up as soon as the
helper reports that stage, as a broker whose front end crashed would (exit 3).
"""

import json
import socket
import struct
import sys

SOCKET = "/run/contract-greeter/bind.sock"


def main(argv):
    drop_after = None
    if argv[:1] == ["--drop-after"]:
        drop_after, argv = argv[1], argv[2:]
    url, username, password = argv
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.connect(SOCKET)
    body = json.dumps(
        {"type": "request", "url": url, "username": username, "password": password}
    ).encode()
    sock.sendall(struct.pack("=I", len(body)) + body)
    stream = sock.makefile("rb")
    while True:
        head = stream.read(4)
        if len(head) < 4:
            print("closed without an answer", flush=True)
            return 2
        (n,) = struct.unpack("=I", head)
        msg = json.loads(stream.read(n))
        kind = msg["type"]
        if kind == "progress":
            print(f"progress {msg['stage']}", flush=True)
            if msg["stage"] == drop_after:
                stream.close()
                sock.close()
                return 3
        elif kind == "refused":
            print(f"refused {msg['reason']}", flush=True)
            return 1
        elif kind == "ok":
            print(f"ok {msg['desktop']}", flush=True)
            return 0
        else:
            print(f"unexpected {msg}", flush=True)
            return 2


sys.exit(main(sys.argv[1:]))
