"""contract-greeter-broker: greetd's protocol, brokered between greetd and the seat's front end.

greetd runs this as its default session. It runs the host's front end with GREETD_SOCK pointing at
a socket of its own, so the front end speaks greetd's protocol to the broker and cannot tell the
difference (ADR-0032). A declared account's conversation passes through to greetd unchanged; a
walk-up's is held here (flake URL, password, the bind helper's progress) until the helper has
realized the account, and then greetd's own conversation takes over. Whatever session the front end
asks for, the broker starts the seat's session launcher: a front end's command never runs.

A FIRST HOME is the one thing a declared account waits for, and only once greetd has let the person
in: an account this seat follows that has no home here yet is shown its home arriving, and is told
of greetd's success when it is there. Another helper starts the follow and says how it goes
(./first_home.py). Whatever happens to that helper, the person is told so and the session opens: the
wait is never a way to be locked out.

A STRAY REPLY is one nobody gave to the question it would answer. A front end acknowledges each info
message at once, with null, and ReGreet leaves its Login button live meanwhile: pressing Enter there
sends an empty answer and starts a second run of acknowledgements, so from then on there is always
one reply too many, and the one after the last message lands on whatever is asked next. The broker
asks the question again instead of passing such a reply on (`Conversation._stray`).
"""

import enum
import json
import os
import pwd
import shlex
import shutil
import socket
import subprocess
import sys
import syslog
import tempfile
import threading
import time

from greetd_framing import Framed, connect

# What the seat offers, frozen to store JSON by greeter.nix, which writes its path in place of the
# placeholder when it installs this program.
with open("@seatFile@") as f:
    SEAT = json.load(f)

# The marker command every entry of the seat's session list runs, and the entry that means "the
# user's published desktop" — both spelled by greeter.nix alone.
MARKER = SEAT["marker"]
DEFAULT = SEAT["defaultEntry"]
# Where a front end looks for sessions under each of its data dirs: the seat's list alone has them.
SESSION_LISTS = ("wayland-sessions", "xsessions")

# What the person reads while the bind helper works, one line per stage it reports: the helper's
# own list (greeter/bind.nix and the route's in follow.nix), carried in the seat file.
STAGES = SEAT["stages"]

# The wait for a declared account's first home: the accounts this seat follows, the socket that tells
# of one, how long the helper behind it may take, and what the person reads when there is no home.
FIRST_HOME = SEAT["firstHome"]
# How much longer than its limit the helper is given to say so itself, in seconds.
GRACE = 10
# How long a line stays up that the session would otherwise wipe at once, in seconds.
READING = 4

# What greetd's protocol asks the person, and what it only tells them.
QUESTIONS = ("visible", "secret")

# How soon after a question an empty answer is too soon to be the person's own, in seconds.
TOO_SOON = 1


class Step(enum.Enum):
    """Where a conversation is, between a create_session and the session it starts or abandons."""

    # greetd holds the conversation: a declared account's, or a walk-up's once the helper is done.
    GREETD = enum.auto()
    # A walk-up's, held by the broker: asking the flake URL, then the password; waiting on the bind
    # helper; and, once it refused, the reply that ends the login.
    URL = enum.auto()
    PASSWORD = enum.auto()
    BINDING = enum.auto()
    REFUSED = enum.auto()


# The broker's stdio is greetd's: the seat's VT, which nothing keeps. So what it has to say goes to
# the journal as well, under its own name, where a failed login can be read afterwards.
syslog.openlog("contract-greeter-broker", 0, syslog.LOG_AUTH)


def warn(message):
    print(f"greeter: {message}", file=sys.stderr, flush=True)
    syslog.syslog(syslog.LOG_WARNING, message)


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
        self.home = None
        # How the last login ended, if badly: what a reply that comes after it is told again.
        self.ended = None
        self._reset()

    def _reset(self):
        self.username = None
        # The desktop the user publishes (a walk-up's, from the bind helper) or the seat's config
        # says (a declared account's): what Default, and anything that is not a marker, starts.
        self.published = ""
        # None while no session is being created; otherwise where it is (`Step`).
        self.step = None
        self.url = None
        self.password = None
        self.reason = None
        # The message the front end is to reply to and when it was sent, and whether the person was
        # only told things since they last answered.
        self.asked = None
        self.asked_at = 0
        self.told = False
        # greetd has let the person in: nothing is left to answer.
        self.ready = False
        # When the wait for a first home is given up, and until when its last line is to be read.
        self.home_until = 0
        self.reading_until = 0

    def _drop_helpers(self):
        # Closing a connection stops neither a bind, which runs to completion (ADR-0032), nor a
        # follow, which is a unit of its own.
        for helper in (self.bind, self.home):
            if helper is not None:
                helper.close()
        self.bind = self.home = None

    def _drop_greetd(self):
        if self.greetd is not None:
            try:
                self.greetd.request({"type": "cancel_session"})
            except (OSError, ValueError):
                pass
            self.greetd.close()
            self.greetd = None

    def close(self):
        self._drop_helpers()
        if self.step is Step.GREETD:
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
                if reply.get("type") == "auth_message":
                    self.asked, self.asked_at = reply, time.monotonic()
                    self.told = self.told or not self._is_question(reply)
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
            warn(f"{kind or 'a request'} failed: {e}")
            self._drop_helpers()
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
            self.ended = reply
        return reply

    def _in_or_not(self, reply):
        """greetd's reply to an attempt to log in: a success is the end of the questions, though a
        first home may still be on its way."""
        self.ready = reply.get("type") == "success"
        if self.ready and self.username in FIRST_HOME["accounts"]:
            return self._first_home()
        return self._greetd_reply(reply)

    # -- a declared account's first home, once greetd has let the person in ------------------------

    def _first_home(self):
        self.home_until = time.monotonic() + FIRST_HOME["limit"] + GRACE
        try:
            self.home = connect(FIRST_HOME["socket"])
            self.home.sock.settimeout(GRACE)
            self.home.write({"type": "first-home", "username": self.username})
        except OSError as e:
            return self._without_home(FIRST_HOME["without"], f"no helper ({e})")
        return self._next_from_home()

    def _next_from_home(self):
        """The helper's next message, shown as info, or greetd's success once the home is there. A
        helper that fails in any way is no reason to keep the person out."""
        try:
            left = self.home_until - time.monotonic()
            if left <= 0:
                raise TimeoutError("still not done past its limit")
            self.home.sock.settimeout(left)
            msg = self.home.read()
            kind = msg["type"]
            if kind == "ok":
                self._drop_helpers()
                return SUCCESS
            if kind == "progress":
                return auth_message("info", STAGES[msg["stage"]])
            if kind == "notice":
                return auth_message("info", msg["text"])
            if kind == "refused":
                return self._without_home(msg["reason"], msg["reason"])
            why = f"the helper said '{kind}'"
        except (OSError, ValueError, LookupError, TypeError) as e:
            why = f"the helper failed ({e or type(e).__name__})"
        return self._without_home(FIRST_HOME["without"], why)

    def _without_home(self, line, why):
        warn(f"{self.username} logs in without a first home: {why}")
        self._drop_helpers()
        self.reading_until = time.monotonic() + READING
        return auth_message("info", line)

    def _let_in(self):
        """The reply to anything said once greetd let the person in: what is left of the wait for
        their first home, then the success."""
        if self.home is not None:
            return self._next_from_home()
        time.sleep(max(0, self.reading_until - time.monotonic()))
        return SUCCESS

    # -- the login ---------------------------------------------------------------------------------

    def create_session(self, username):
        self._drop_helpers()
        self._drop_greetd()
        self._reset()
        self.ended = None
        self.username = username
        if username in SEAT["declared"]:
            self.step = Step.GREETD
            self.published = SEAT["declared"][username]
            return self._in_or_not(
                self._greetd({"type": "create_session", "username": username})
            )
        # A WALK-UP: a name the seat does not declare. The broker holds the conversation.
        self.step = Step.URL
        return auth_message("visible", "flake URL: ")

    @staticmethod
    def _is_question(message):
        return message.get("auth_message_type") in QUESTIONS

    def _stray(self, response):
        """Is `response` no answer to the question asked? Null never is: it only acknowledges a
        message, and greetd fails the login over it. An empty one may be — PAM may ask for a touch
        `or Enter` — so it is passed on, unless it comes right after the question AND the person was
        last being told things, not asked: then it was sent before they could read what it would
        answer."""
        if response is None:
            return True
        too_soon = time.monotonic() - self.asked_at < TOO_SOON
        return response == "" and self.told and too_soon

    def respond(self, response):
        if self.ready:
            return self._let_in()
        if self.step is None:
            return self.ended or error("no session is being created", "error")
        if self._is_question(self.asked):
            if self._stray(response):
                return self.asked
            self.told = False
        elif self.step is Step.GREETD:
            # A message is acknowledged, whatever a front end acknowledges it with: greetd takes
            # nothing but null.
            response = None
        if self.step is Step.GREETD:
            return self._in_or_not(
                self._greetd(
                    {"type": "post_auth_message_response", "response": response}
                )
            )
        if self.step is Step.URL:
            self.url = response.strip()
            self.step = Step.PASSWORD
            return auth_message("secret", "password: ")
        if self.step is Step.PASSWORD:
            self.password = response
            self.step = Step.BINDING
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
        if self.step is Step.BINDING:
            return self._next_from_bind()
        # Step.REFUSED: the refusal was shown as an error message; now the reply that ends the login.
        self.ended = error(self.reason)
        self._reset()
        return self.ended

    def _refuse(self, reason):
        warn(f"walk-up refused: {reason}")
        self._drop_helpers()
        self.step = Step.REFUSED
        self.reason = reason
        return auth_message("error", reason)

    def _next_from_bind(self):
        """The helper's next message, as the front end's next question: a stage and a notice are
        shown as info, a refusal as an error, and an ok opens the real greetd session."""
        try:
            msg = self.bind.read()
        except (ConnectionError, OSError, ValueError):
            return self._refuse("the bind helper stopped without an answer")
        kind = msg.get("type")
        if kind == "progress":
            stage = msg.get("stage", "")
            return auth_message("info", STAGES.get(stage, stage))
        if kind == "notice":
            return auth_message("info", msg.get("text", ""))
        if kind == "refused":
            return self._refuse(msg.get("reason") or "the bind was refused")
        if kind != "ok":
            return self._refuse(f"the bind helper said '{kind}'")
        self._drop_helpers()
        self.published = msg.get("desktop") or ""
        self.step = Step.GREETD
        # The walk-up typed their password already: it answers PAM's first secret question, however
        # many messages come before it, and every other question is theirs to answer.
        return self._in_or_not(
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
        if self.step is not Step.GREETD or self.greetd is None:
            return error("no authenticated session to start", "error")
        self._drop_helpers()
        desktop = self._desktop(cmd)
        home = pwd.getpwnam(self.username).pw_dir
        argv = [SEAT["session"], self.username, home] + ([desktop] if desktop else [])
        # greetd joins the command with spaces and hands it to `sh -c`: every word quoted.
        reply = self._greetd(
            {"type": "start_session", "cmd": [shlex.quote(a) for a in argv], "env": []}
        )
        return self._greetd_reply(reply)

    def cancel_session(self):
        self._drop_helpers()
        if self.step is Step.GREETD and self.greetd is not None:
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
        if status != 0:
            warn(f"the front end exited with status {status}: {SEAT['frontEnd']}")
    finally:
        listener.close()
        shutil.rmtree(rundir, ignore_errors=True)
    # The front end is done — a session started, or it gave up — and greetd starts the broker
    # afresh when it needs a greeter again.
    return status


sys.exit(main())
