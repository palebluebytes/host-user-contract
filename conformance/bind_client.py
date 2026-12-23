"""contract-bind-client: speak the greeter's bind socket as the broker does, for the VM tests.

Usage: contract-bind-client [--drop-after <stage>] <url> <username> <password>

Prints each message the helper sends, one per line — `progress <stage>`, `notice <text>`,
`refused <reason>`, `ok <desktop>` — and exits 0 on ok, 1 on a refusal. With --drop-after, it hangs up as soon as the
helper reports that stage, as a broker whose front end crashed would (exit 3).
"""

import sys

from greetd_framing import connect

SOCKET = "/run/contract-greeter/bind.sock"


def main(argv):
    drop_after = None
    if argv[:1] == ["--drop-after"]:
        drop_after, argv = argv[1], argv[2:]
    url, username, password = argv
    bind = connect(SOCKET)
    bind.write(
        {"type": "request", "url": url, "username": username, "password": password}
    )
    while True:
        try:
            msg = bind.read()
        except (ConnectionError, ValueError):
            print("closed without an answer", flush=True)
            return 2
        kind = msg["type"]
        if kind == "progress":
            print(f"progress {msg['stage']}", flush=True)
            if msg["stage"] == drop_after:
                bind.close()
                return 3
        elif kind == "notice":
            print(f"notice {msg['text']}", flush=True)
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
