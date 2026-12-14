"""contract-greeter: log in a declared account, or bind a walk-up one, through greetd."""

import getpass
import json
import os
import pwd
import socket
import struct
import sys

# What the seat offers, frozen to store JSON by greeter.nix, which writes its path in place of the
# placeholder when it installs this program.
with open("@seatFile@") as f:
    SEAT = json.load(f)


class Greetd:
    """greetd's IPC: native-endian u32 length, then a JSON message, each way."""

    def __init__(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.connect(os.environ["GREETD_SOCK"])

    def _read(self, n):
        buf = b""
        while len(buf) < n:
            chunk = self.sock.recv(n - len(buf))
            if not chunk:
                raise ConnectionError("greetd closed the connection")
            buf += chunk
        return buf

    def request(self, msg):
        body = json.dumps(msg).encode()
        self.sock.sendall(struct.pack("=I", len(body)) + body)
        (n,) = struct.unpack("=I", self._read(4))
        return json.loads(self._read(n))


def walk_up(url, username, password):
    """Ask the root helper to realize a walk-up account; the desktop on success, else None."""
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        sock.connect(SEAT["bindSocket"])
    except OSError as e:
        print(f"greeter: the bind helper is not reachable ({e})")
        return None
    sock.sendall(f"{url}\n{username}\n{password}\n".encode())
    sock.shutdown(socket.SHUT_WR)
    last = None
    with sock.makefile("r", errors="replace") as answer:
        for line in answer:
            line = line.rstrip("\n")
            if last is not None:
                print(last)
            last = line
    if last is not None and (last == "ok" or last.startswith("ok ")):
        return last[3:]
    if last is not None:
        print(last)
    print("greeter: login failed")
    return None


def login(username, password, desktop):
    """Authenticate through greetd's PAM and start the session; True once it has started.

    greetd makes no promise about how many questions PAM asks (greetd-ipc(7)): the first secret one
    is the password already typed, and every later one — a one-time code, say — is the person's to
    answer. A wrong answer is greetd's error reply, never another question."""
    greetd = Greetd()
    reply = greetd.request({"type": "create_session", "username": username})
    password_sent = False
    while reply["type"] == "auth_message":
        kind = reply["auth_message_type"]
        message = reply["auth_message"]
        if kind == "secret" and not password_sent:
            password_sent = True
            response = password
        elif kind == "secret":
            response = getpass.getpass(message)
        elif kind == "visible":
            response = input(message)
        else:
            print(message)
            response = None
        reply = greetd.request(
            {"type": "post_auth_message_response", "response": response}
        )
    if reply["type"] != "success":
        greetd.request({"type": "cancel_session"})
        print(f"greeter: login failed: {reply.get('description', reply)}")
        return False
    home = pwd.getpwnam(username).pw_dir
    cmd = [SEAT["session"], username, home] + ([desktop] if desktop else [])
    reply = greetd.request({"type": "start_session", "cmd": cmd, "env": []})
    if reply["type"] != "success":
        greetd.request({"type": "cancel_session"})
        print(f"greeter: the session did not start: {reply.get('description', reply)}")
        return False
    return True


def main():
    host = socket.gethostname()
    while True:
        try:
            print()
            username = input(f"{host} login: ").strip()
            if not username:
                continue
            if username in SEAT["declared"]:
                desktop = SEAT["declared"][username]
                password = getpass.getpass("password: ")
            else:
                url = input("flake URL: ").strip()
                password = getpass.getpass("password: ")
                print(f"greeter: binding {username} from {url} ...")
                desktop = walk_up(url, username, password)
                if desktop is None:
                    continue
            if login(username, password, desktop):
                return 0
        except EOFError:
            return 1
        except (ConnectionError, OSError) as e:
            print(f"greeter: {e}")


sys.exit(main())
