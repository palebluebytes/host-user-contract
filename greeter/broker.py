"""contract-greeter-broker: greetd's protocol, brokered between greetd and the seat's front end.

greetd runs this as its default session. It runs the host's front end with GREETD_SOCK pointing at
a socket of its own, so the front end speaks greetd's protocol to the broker and cannot tell the
difference (ADR-0032). A declared account's conversation passes through to greetd unchanged; a
walk-up's is held here (flake URL, password, the bind helper's progress) until the helper has
realized the account, and then greetd's own conversation takes over. Whatever session the front end
asks for, the broker starts the seat's session launcher: a front end's command never runs.
"""

import json
import os
import pwd
import shlex
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import threading

# What the seat offers, frozen to store JSON by greeter.nix, which writes its path in place of the
# placeholder when it installs this program.
with open("@seatFile@") as f:
    SEAT = json.load(f)

# The marker command every entry of the seat's session list runs (greeter.nix), and the entry that
# means "the user's published desktop".
MARKER = "contract-desktop"
DEFAULT = "Default"
# Where a front end looks for sessions under each of its data dirs: the seat's list alone has them.
SESSION_LISTS = ("wayland-sessions", "xsessions")

# What the person reads while the bind helper works, one line per stage it reports.
STAGES = {
    "fetching": "fetching your source",
    "verifying": "verifying your publish",
    "building": "building your home",
    "provisioning": "setting up your account",
    "activating": "activating your home",
}


def warn(message):
    print(f"greeter: {message}", file=sys.stderr, flush=True)


class Framed:
    """greetd's framing: a native-endian u32 length, then a JSON message, each way."""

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

    def read(self):
        (n,) = struct.unpack("=I", self._read(4))
        return json.loads(self._read(n))

    def write(self, msg):
        body = json.dumps(msg).encode()
        self.sock.sendall(struct.pack("=I", len(body)) + body)

    def request(self, msg):
        self.write(msg)
        return self.read()

    def close(self):
        self.sock.close()


def connect(path):
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        sock.connect(path)
    except OSError:
        sock.close()
        raise
    return Framed(sock)


def auth_message(kind, message):
    return {"type": "auth_message", "auth_message_type": kind, "auth_message": message}


def error(description, error_type="auth_error"):
    return {"type": "error", "error_type": error_type, "description": description}


SUCCESS = {"type": "success"}


class Conversation:
    """One front-end connection: greetd's request-then-reply protocol, answered by the broker."""

    def __init__(self, sock, greetd_sock):
        self.front = Framed(sock)
        self.greetd_sock = greetd_sock
        self.greetd = None
        self.bind = None
        self._reset()

    def _reset(self):
        self.username = None
        # The desktop the user publishes (a walk-up's, from the bind helper) or the seat's config
        # says (a declared account's): what Default, and anything that is not a marker, starts.
        self.published = ""
        # None while no session is being created; "greetd" once greetd holds the conversation;
        # otherwise the walk-up's step: "url", "password", "binding", "refused".
        self.step = None
        self.url = None
        self.password = None
        self.reason = None

    def _drop_bind(self):
        # Closing the connection does not stop the bind: the helper runs to completion (ADR-0032).
        if self.bind is not None:
            self.bind.close()
            self.bind = None

    def _drop_greetd(self):
        if self.greetd is not None:
            try:
                self.greetd.request({"type": "cancel_session"})
            except (OSError, ValueError):
                pass
            self.greetd.close()
            self.greetd = None

    def close(self):
        self._drop_bind()
        if self.step == "greetd":
            self._drop_greetd()
        elif self.greetd is not None:
            self.greetd.close()
        self.front.close()

    def run(self):
        try:
            while True:
                try:
                    request = self.front.read()
                except (ConnectionError, OSError, ValueError):
                    return
                reply = self.handle(request)
                try:
                    self.front.write(reply)
                except OSError:
                    return
        finally:
            self.close()

    def handle(self, request):
        kind = request.get("type")
        try:
            if kind == "create_session":
                return self.create_session(request.get("username", ""))
            if kind == "post_auth_message_response":
                return self.respond(request.get("response"))
            if kind == "start_session":
                return self.start_session(request.get("cmd") or [])
            if kind == "cancel_session":
                return self.cancel_session()
        except (ConnectionError, OSError, ValueError) as e:
            self._drop_bind()
            self._drop_greetd()
            self._reset()
            return error(f"greeter: {e}", "error")
        return error(f"unknown request type '{kind}'", "error")

    # -- greetd, for a declared account and for a walk-up the helper has realized ----------------

    def _greetd(self, request):
        if self.greetd is None:
            self.greetd = connect(self.greetd_sock)
        reply = self.greetd.request(request)
        # A walk-up's password, typed to the broker before the account existed, answers PAM's first
        # secret question — whatever info or error messages, or visible questions, came first.
        if (
            self.password is not None
            and reply.get("type") == "auth_message"
            and reply.get("auth_message_type") == "secret"
        ):
            password, self.password = self.password, None
            reply = self.greetd.request(
                {"type": "post_auth_message_response", "response": password}
            )
        return reply

    def _greetd_reply(self, reply):
        """greetd's reply, relayed; a failed session is over, so the next request starts afresh."""
        if reply.get("type") == "error":
            self._drop_greetd()
            self._reset()
        return reply

    def create_session(self, username):
        self._drop_bind()
        self._drop_greetd()
        self._reset()
        self.username = username
        if username in SEAT["declared"]:
            self.step = "greetd"
            self.published = SEAT["declared"][username]
            return self._greetd_reply(
                self._greetd({"type": "create_session", "username": username})
            )
        # A WALK-UP: a name the seat does not declare. The broker holds the conversation.
        self.step = "url"
        return auth_message("visible", "flake URL: ")

    def respond(self, response):
        if self.step == "greetd":
            return self._greetd_reply(
                self._greetd(
                    {"type": "post_auth_message_response", "response": response}
                )
            )
        if self.step == "url":
            self.url = (response or "").strip()
            self.step = "password"
            return auth_message("secret", "password: ")
        if self.step == "password":
            self.password = response or ""
            self.step = "binding"
            try:
                self.bind = connect(SEAT["bindSocket"])
                self.bind.write(
                    {
                        "type": "request",
                        "url": self.url,
                        "username": self.username,
                        "password": self.password,
                    }
                )
            except OSError as e:
                return self._refuse(f"the bind helper is not reachable ({e})")
            return self._next_from_bind()
        if self.step == "binding":
            return self._next_from_bind()
        if self.step == "refused":
            # The refusal was shown as an error message; now the reply that ends the login.
            reason = self.reason
            self._reset()
            return error(reason)
        return error("no session is being created", "error")

    def _refuse(self, reason):
        self._drop_bind()
        self.step = "refused"
        self.reason = reason
        return auth_message("error", reason)

    def _next_from_bind(self):
        """The helper's next message, as the front end's next question: a stage is shown as info,
        a refusal as an error, and an ok opens the real greetd session."""
        try:
            msg = self.bind.read()
        except (ConnectionError, OSError, ValueError):
            return self._refuse("the bind helper stopped without an answer")
        kind = msg.get("type")
        if kind == "progress":
            stage = msg.get("stage", "")
            return auth_message("info", STAGES.get(stage, stage))
        if kind == "refused":
            return self._refuse(msg.get("reason") or "the bind was refused")
        if kind != "ok":
            return self._refuse(f"the bind helper said '{kind}'")
        self._drop_bind()
        self.published = msg.get("desktop") or ""
        self.step = "greetd"
        # The walk-up typed their password already: it answers PAM's first secret question, however
        # many messages come before it, and every other question is theirs to answer.
        return self._greetd_reply(
            self._greetd({"type": "create_session", "username": self.username})
        )

    # -- the session -------------------------------------------------------------------------------

    def _desktop(self, cmd):
        """The desktop to start for the front end's `cmd`: a marker's name when the seat offers it,
        and otherwise the user's published desktop. The command itself never runs."""
        try:
            words = shlex.split(" ".join(cmd))
        except ValueError:
            words = []
        if len(words) == 2 and words[0] == MARKER:
            name = words[1]
            if name != DEFAULT and name in SEAT["desktops"]:
                return name
            return self.published
        warn(
            f"'{' '.join(cmd)}' is not a session this seat offers; starting the published desktop"
        )
        return self.published

    def start_session(self, cmd):
        if self.step != "greetd" or self.greetd is None:
            return error("no authenticated session to start", "error")
        desktop = self._desktop(cmd)
        home = pwd.getpwnam(self.username).pw_dir
        argv = [SEAT["session"], self.username, home] + ([desktop] if desktop else [])
        # greetd joins the command with spaces and hands it to `sh -c`: every word quoted.
        reply = self._greetd(
            {"type": "start_session", "cmd": [shlex.quote(a) for a in argv], "env": []}
        )
        return self._greetd_reply(reply)

    def cancel_session(self):
        self._drop_bind()
        if self.step == "greetd" and self.greetd is not None:
            reply = self.greetd.request({"type": "cancel_session"})
            self.greetd.close()
            self.greetd = None
            self._reset()
            return reply
        self._reset()
        return SUCCESS


def serve(listener, greetd_sock):
    while True:
        try:
            conn, _ = listener.accept()
        except OSError:
            return
        conversation = Conversation(conn, greetd_sock)
        threading.Thread(target=conversation.run, daemon=True).start()


def data_dirs(rundir):
    """The front end's XDG_DATA_DIRS: the seat's session list first, then everything else the
    system shares — icon themes, cursors, schemas, which a graphical front end draws with — through
    a copy of each data dir the broker inherited with its session lists left out, so the seat's are
    the only sessions the front end finds (ADR-0032)."""
    dirs = [SEAT["sessions"]]
    inherited = os.environ.get("XDG_DATA_DIRS") or "/run/current-system/sw/share"
    for i, d in enumerate(p for p in inherited.split(":") if p):
        if not os.path.isdir(d):
            continue
        farm = os.path.join(rundir, f"share-{i}")
        os.mkdir(farm)
        for entry in os.listdir(d):
            if entry not in SESSION_LISTS:
                os.symlink(os.path.join(d, entry), os.path.join(farm, entry))
        dirs.append(farm)
    return ":".join(dirs)


def main():
    greetd_sock = os.environ["GREETD_SOCK"]
    rundir = tempfile.mkdtemp(prefix="contract-greeter-")
    path = os.path.join(rundir, "greetd.sock")
    listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    listener.bind(path)
    listener.listen(8)
    threading.Thread(target=serve, args=(listener, greetd_sock), daemon=True).start()

    # The front end sees the broker as greetd, and only the seat's own session list.
    env = dict(os.environ, GREETD_SOCK=path, XDG_DATA_DIRS=data_dirs(rundir))
    try:
        status = subprocess.call(["/bin/sh", "-c", SEAT["frontEnd"]], env=env)
    finally:
        listener.close()
        shutil.rmtree(rundir, ignore_errors=True)
    # The front end is done — a session started, or it gave up — and greetd starts the broker
    # afresh when it needs a greeter again.
    return status


sys.exit(main())
