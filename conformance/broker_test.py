"""The broker (../greeter/broker.py), run as greetd runs it, between stand-ins that behave as the real
ones do: greetd 0.10.3 (a question answered with null, or a message answered with text, fails PAM's
conversation) and ReGreet 0.5.0 (one request at a time over a fair lock; every info acknowledged at
once with null; Enter on its Login button, which stays live meanwhile, sends an empty answer and
starts a second run of acknowledgements)."""

import json
import os
import pwd
import socket
import subprocess
import tempfile
import threading
import time
import unittest
from collections import deque

from greetd_framing import Framed, connect

STAGES = {"fetching": "fetching your source", "building": "building your home"}
# An account this seat declares and follows: a real one, whose home the session starts in.
ME = pwd.getpwuid(os.getuid()).pw_name
WITHOUT = "couldn't get your home, starting without it"
MESSAGES = ("info", "error")
SUCCESS = {"type": "success"}


def message(kind, text):
    return {"type": "auth_message", "auth_message_type": kind, "auth_message": text}


def failed(why, kind="auth_error"):
    return {"type": "error", "error_type": kind, "description": why}


class Greetd:
    """greetd with a PAM stack that says `questions`, in order; `answers` is what PAM was told."""

    # The answer PAM does not take, to a secret question.
    WRONG = "wrong"

    def __init__(self, path, questions):
        self.questions = questions
        self.answers = []
        self.started = 0
        self.listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.listener.bind(path)
        self.listener.listen()
        threading.Thread(target=self.serve, daemon=True).start()

    def serve(self):
        while True:
            try:
                sock, _ = self.listener.accept()
            except OSError:
                return
            peer = Framed(sock)
            left = None
            while True:
                try:
                    request = peer.read()
                except OSError:
                    break
                left, reply = self.answer(left, request)
                peer.write(reply)

    def answer(self, left, request):
        kind = request["type"]
        if kind == "create_session":
            left = deque(self.questions)
        elif kind == "cancel_session":
            return None, SUCCESS
        elif left is None:
            return None, failed("no session under configuration", "error")
        elif kind == "start_session":
            self.started += 1
            return None, SUCCESS
        elif not left:
            return left, failed("session has no pending questions", "error")
        else:
            asked, _ = left.popleft()
            answer = request["response"]
            self.answers.append(answer)
            if (answer is None) != (asked in MESSAGES):
                return None, failed("pam_authenticate: CONV_ERR")
            if answer == self.WRONG:
                return None, failed("pam_authenticate: AUTH_ERR")
        return left, message(*left[0]) if left else SUCCESS


class ReGreet:
    """What ReGreet sends and shows; `queue` is what waits for its lock."""

    def __init__(self, path):
        self.broker = connect(path)
        self.queue = deque()
        self.shown = []

    def _handle(self, reply):
        self.shown.append(reply)
        if reply.get("auth_message_type") in MESSAGES:
            self.queue.append(None)
        return reply

    def create(self, username):
        return self._handle(
            self.broker.request({"type": "create_session", "username": username})
        )

    def answer(self, text):
        """Type `text` and press Enter, whatever is on screen."""
        self.queue.append(text)

    def step(self):
        """The next request to get the lock."""
        return self._handle(
            self.broker.request(
                {"type": "post_auth_message_response", "response": self.queue.popleft()}
            )
        )

    def settle(self):
        """Go on until it waits for the person."""
        while self.queue:
            self.step()
        return self.shown[-1]

    def start(self):
        return self.broker.request(
            {"type": "start_session", "cmd": ["contract-desktop", "Default"], "env": []}
        )


class Broker(unittest.TestCase):
    def seat(self, pam=(("secret", "Password: "),), bind=(), home=None, limit=600):
        """A seat whose PAM asks `pam`, and whose bind helper answers `bind`; a front end on it. It
        follows ME: whoever waits for their first home is answered `home`, by a helper that then hangs
        up — or never does, when `home` ends in None — and is not there at all when `home` is None."""
        dir = tempfile.TemporaryDirectory()
        self.addCleanup(dir.cleanup)
        at = lambda name: os.path.join(dir.name, name)  # noqa: E731
        with open(at("seat.json"), "w") as f:
            json.dump(
                {
                    "declared": {"root": "", ME: ""},
                    "firstHome": {
                        "socket": at("home.sock"),
                        "accounts": [ME],
                        "limit": limit,
                        "without": WITHOUT,
                    },
                    "desktops": [],
                    "marker": "contract-desktop",
                    "defaultEntry": "Default",
                    "stages": STAGES,
                    "session": "/launcher",
                    "bindSocket": at("bind.sock"),
                    "frontEnd": 'printf %s "$GREETD_SOCK" > new; mv new front; exec sleep 600',
                    "sessions": dir.name,
                    "progressInterval": 4,
                },
                f,
            )
        self.greetd = Greetd(at("greetd.sock"), pam)
        self.addCleanup(self.greetd.listener.close)
        helper = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        helper.bind(at("bind.sock"))
        helper.listen()
        self.addCleanup(helper.close)

        def answer_bind():
            peer = Framed(helper.accept()[0])
            peer.read()
            for msg in bind:
                peer.write(msg)

        threading.Thread(target=answer_bind, daemon=True).start()
        self.asked_home = []
        if home is not None:
            follow = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            follow.bind(at("home.sock"))
            follow.listen()
            self.addCleanup(follow.close)

            def answer_home():
                sock, _ = follow.accept()
                peer = Framed(sock)
                self.asked_home.append(peer.read())
                for msg in home:
                    if msg is None:
                        time.sleep(600)
                    elif isinstance(msg, bytes):
                        sock.sendall(msg)
                    else:
                        peer.write(msg)
                peer.close()

            threading.Thread(target=answer_home, daemon=True).start()
        broker = subprocess.Popen(
            [os.environ["BROKER"]],
            cwd=dir.name,
            env=dict(os.environ, GREETD_SOCK=at("greetd.sock"), XDG_DATA_DIRS=dir.name),
            start_new_session=True,
        )
        self.addCleanup(broker.wait)
        self.addCleanup(os.killpg, broker.pid, 9)
        while not os.path.exists(at("front")):
            self.assertIsNone(broker.poll())
            time.sleep(0.01)
        with open(at("front")) as f:
            return ReGreet(f.read())

    def walk_up(self, bind, pam=(("secret", "Password: "),)):
        """A walk-up whose password was just accepted: the first of the helper's messages is shown."""
        front = self.seat(pam, bind)
        self.assertEqual(front.create("nobody"), message("visible", "flake URL: "))
        front.answer("github:me/users")
        self.assertEqual(front.step(), message("secret", "password: "))
        front.answer("pw")
        front.step()
        return front


PROGRESS = (
    {"type": "progress", "stage": "building"},
    {"type": "notice", "text": "building your home, 4s so far"},
    {"type": "notice", "text": "building your home, 8s so far"},
)
OK = {"type": "ok", "desktop": ""}
CODE = message("secret", "One-time code: ")
PAM_WITH_CODE = (("secret", "Password: "), ("secret", "One-time code: "))


class Progress(Broker):
    def test_a_stage_and_what_it_says_are_info(self):
        front = self.walk_up((*PROGRESS, OK))
        self.assertEqual(front.settle(), SUCCESS)
        self.assertEqual(
            front.shown[2:-1],
            [
                message("info", "building your home"),
                message("info", "building your home, 4s so far"),
                message("info", "building your home, 8s so far"),
            ],
        )
        self.assertEqual(front.start(), SUCCESS)


class StrayReplies(Broker):
    def test_enter_during_progress_does_not_answer_the_next_question(self):
        # Pressed at any point: the second run of acknowledgements outlives the last info.
        for before in range(len(PROGRESS)):
            front = self.walk_up((*PROGRESS, OK), PAM_WITH_CODE)
            for _ in range(before):
                front.step()
            front.answer("")
            self.assertEqual(front.settle(), CODE)
            self.assertEqual(self.greetd.answers, ["pw"])
            front.answer("143349")
            self.assertEqual(front.settle(), SUCCESS)
            self.assertEqual(self.greetd.answers, ["pw", "143349"])
            self.assertEqual(front.start(), SUCCESS)

    def test_enter_pressed_over_and_over(self):
        front = self.walk_up((*PROGRESS, OK), PAM_WITH_CODE)
        for _ in range(6):
            front.answer("")
        self.assertEqual(front.settle(), CODE)
        self.assertEqual(self.greetd.answers, ["pw"])

    def test_one_after_success_does_not_undo_it(self):
        front = self.walk_up((*PROGRESS, OK))
        front.answer("")
        self.assertEqual(front.settle(), SUCCESS)
        self.assertEqual(front.shown[-2:], [SUCCESS, SUCCESS])
        self.assertEqual(front.start(), SUCCESS)
        self.assertEqual(self.greetd.started, 1)

    def test_one_after_a_refusal_leaves_the_reason_on_screen(self):
        front = self.walk_up((*PROGRESS, {"type": "refused", "reason": "not signed"}))
        front.answer("")
        self.assertEqual(front.settle(), failed("not signed"))
        self.assertEqual(self.greetd.answers, [])
        # ReGreet cancels a login that failed, and a last acknowledgement may still come after.
        self.assertEqual(front.broker.request({"type": "cancel_session"}), SUCCESS)
        front.answer(None)
        self.assertEqual(front.step(), failed("not signed"))
        # The next login is a new one.
        self.assertEqual(front.create("root"), message("secret", "Password: "))

    def test_null_answers_no_question_of_the_brokers_either(self):
        front = self.seat()
        front.create("nobody")
        front.answer(None)
        self.assertEqual(front.step(), message("visible", "flake URL: "))

    def test_an_empty_acknowledgement_of_a_pam_message_reaches_pam_as_one(self):
        front = self.seat((("info", "Touch the reader"), ("secret", "Password: ")))
        front.create("root")
        front.queue.clear()
        front.answer("")
        self.assertEqual(front.step(), message("secret", "Password: "))
        self.assertEqual(self.greetd.answers, [None])


class EmptyAnswers(Broker):
    """A PAM question may take Enter for an answer: a fingerprint or a security key, or Enter."""

    TOUCH = ("secret", "Touch the key, or press Enter: ")

    def test_enter_at_a_question_no_message_came_before_is_an_answer_at_once(self):
        front = self.seat((self.TOUCH, ("secret", "Password: ")))
        front.create("root")
        front.answer("")
        self.assertEqual(front.settle(), message("secret", "Password: "))
        self.assertEqual(self.greetd.answers, [""])

    def test_enter_after_a_message_is_an_answer_once_the_question_could_be_read(self):
        front = self.seat((("info", "Welcome"), self.TOUCH))
        front.create("root")
        self.assertEqual(front.settle(), message(*self.TOUCH))
        front.answer("")
        self.assertEqual(front.settle(), message(*self.TOUCH))
        time.sleep(1.2)
        front.answer("")
        self.assertEqual(front.settle(), SUCCESS)
        self.assertEqual(self.greetd.answers, [None, ""])


class FirstHome(Broker):
    """A declared account that this seat follows, at its login: the wait for its first home."""

    HERE = {"type": "ok"}
    BUILDING = {"type": "progress", "stage": "building"}
    SO_FAR = {"type": "notice", "text": "building your home, 4s so far"}

    def log_in(self, home, answer="pw", user=ME, **seat):
        front = self.seat(home=home, **seat)
        self.assertEqual(front.create(user), message("secret", "Password: "))
        front.answer(answer)
        return front

    def test_an_account_with_a_home_goes_straight_in(self):
        front = self.log_in((self.HERE,))
        self.assertEqual(front.step(), SUCCESS)
        self.assertEqual(self.asked_home, [{"type": "first-home", "username": ME}])
        self.assertEqual(front.start(), SUCCESS)

    def test_the_wait_is_shown_and_the_session_opens_after_it(self):
        front = self.log_in((self.BUILDING, self.SO_FAR, self.HERE))
        self.assertEqual(front.settle(), SUCCESS)
        self.assertEqual(
            front.shown[1:-1],
            [
                message("info", "building your home"),
                message("info", "building your home, 4s so far"),
            ],
        )
        self.assertEqual(front.start(), SUCCESS)
        self.assertEqual(self.greetd.started, 1)

    def test_a_wrong_password_asks_nobody_about_the_home(self):
        front = self.log_in((self.BUILDING, self.HERE), answer=Greetd.WRONG)
        self.assertEqual(front.settle(), failed("pam_authenticate: AUTH_ERR"))
        self.assertEqual(self.asked_home, [])

    def test_a_second_question_comes_before_the_wait(self):
        front = self.log_in((self.BUILDING, self.HERE), pam=PAM_WITH_CODE)
        self.assertEqual(front.settle(), CODE)
        self.assertEqual(self.asked_home, [])
        front.answer("143349")
        self.assertEqual(front.settle(), SUCCESS)

    def test_an_account_this_seat_does_not_follow_never_waits(self):
        front = self.log_in((self.BUILDING, self.HERE), user="root")
        self.assertEqual(front.step(), SUCCESS)
        self.assertEqual(self.asked_home, [])

    def test_no_home_is_said_long_enough_to_read_and_the_session_opens(self):
        why = f"{WITHOUT}: can't reach your source"
        front = self.log_in((self.BUILDING, {"type": "refused", "reason": why}))
        front.step()
        self.assertEqual(front.step(), message("info", why))
        shown = time.monotonic()
        self.assertEqual(front.settle(), SUCCESS)
        self.assertGreater(time.monotonic() - shown, 3)
        self.assertEqual(front.start(), SUCCESS)

    def test_whatever_happens_to_the_helper_the_session_opens(self):
        # Not there; gone at once; gone halfway; not speaking the protocol, in four ways.
        for home in (
            None,
            (),
            (self.BUILDING,),
            (b"\x04\0\0\0nope",),
            (b"\x02\0\0\0[]",),
            (b"\x02\0\0\0{}",),
            ({"type": "ok?"},),
        ):
            with self.subTest(home=home):
                front = self.log_in(home)
                self.assertEqual(front.settle(), SUCCESS)
                self.assertEqual(front.shown[-2], message("info", WITHOUT))
                self.assertEqual(front.start(), SUCCESS)

    def test_a_helper_that_says_nothing_past_the_limit_is_left(self):
        front = self.log_in((self.BUILDING, None), limit=1)
        started = time.monotonic()
        self.assertEqual(front.settle(), SUCCESS)
        self.assertEqual(front.shown[-2], message("info", WITHOUT))
        self.assertLess(time.monotonic() - started, 30)

    def test_nor_is_one_that_never_stops_talking_waited_for(self):
        def chatter():
            for _ in range(4000):
                time.sleep(0.01)
                yield self.SO_FAR

        front = self.log_in(chatter(), limit=1)
        started = time.monotonic()
        self.assertEqual(front.settle(), SUCCESS)
        self.assertEqual(front.shown[-2], message("info", WITHOUT))
        self.assertLess(time.monotonic() - started, 30)

    def test_enter_during_the_wait_costs_nothing(self):
        front = self.log_in((self.BUILDING, self.SO_FAR, self.SO_FAR, self.HERE))
        front.step()
        for _ in range(6):
            front.answer("")
        self.assertEqual(front.settle(), SUCCESS)
        self.assertEqual(self.greetd.answers, ["pw"])
        self.assertEqual(front.start(), SUCCESS)

    def test_a_wait_that_is_cancelled_ends_the_login(self):
        front = self.log_in((self.BUILDING, self.SO_FAR, None))
        front.step()
        self.assertEqual(front.broker.request({"type": "cancel_session"}), SUCCESS)
        front.queue.clear()
        self.assertEqual(front.create("root"), message("secret", "Password: "))


if __name__ == "__main__":
    unittest.main()
