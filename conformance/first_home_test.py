"""The helper a declared account's first login waits on (../greeter/first_home.py), run as the seat runs
it: its stdin is the connection. The follow is the test's: it writes the status record a real one
writes (../follow-status.nix), and `systemctl` is a stand-in that notes each start it is asked for and
answers `show` with what the test says of the unit."""

import json
import os
import pwd
import socket
import subprocess
import tempfile
import threading
import time
import unittest

from greetd_framing import Framed

ME = pwd.getpwuid(os.getuid()).pw_name
WITHOUT = "couldn't get your home, starting without it"
STAGES = {
    "verifying": "verifying your publish",
    "building": "building your home",
    "activating": "activating your home",
}
CAUSES = {
    "fetch": "can't reach your source",
    "build": "your home could not be built",
    "activate": "your home could not be activated",
    "error": "something went wrong on this host",
}
# Nix's own numbers for twelve builds done out of twenty-six, among text of the home's.
BUILDS = (
    '{"action":"start","id":7,"level":0,"parent":0,"text":"EVIL","type":104}\n'
    '{"action":"result","fields":[12,26,1,0],"id":7,"type":105}\n'
)
RUNNING = "ActiveState=activating\nJob=12\n"
FAILED = "ActiveState=failed\n"


def progress(stage):
    return {"type": "progress", "stage": stage}


def notice(text):
    return {"type": "notice", "text": text}


def refused(reason):
    return {"type": "refused", "reason": reason}


OK = {"type": "ok"}
# What a login is told at once, when no follow is under way yet.
WAITING = notice("waiting for your home")


class FirstHome(unittest.TestCase):
    def setUp(self):
        dir = tempfile.TemporaryDirectory()
        self.addCleanup(dir.cleanup)
        self.dir = dir.name
        for d in ("run", "state"):
            os.makedirs(self.at(d, ME))
        self.unit(RUNNING)
        open(self.at("starts"), "w").close()
        self.run = 0

    def at(self, *names):
        return os.path.join(self.dir, *names)

    def unit(self, shown):
        self.replace(self.at("unit"), shown)

    def replace(self, path, text):
        with open(path + ".new", "w") as f:
            f.write(text)
        os.rename(path + ".new", path)

    # -- the follow --------------------------------------------------------------------------------

    def record(self, state, cause=None):
        self.replace(
            self.at("run", ME, "status"),
            json.dumps(
                {
                    "run": f"run-{self.run}",
                    "state": state,
                    "cause": cause,
                    "inSession": False,
                }
            ),
        )

    def begins(self):
        self.run += 1
        self.record("verifying")

    def home_arrives(self):
        os.symlink("/nix/store/home", self.at("mark"))
        self.record("done")

    def rooted(self):
        os.symlink(self.dir, self.at("state", ME, "home"))

    def starts(self):
        with open(self.at("starts")) as f:
            return f.read().splitlines()

    def started(self, times=1):
        until = time.monotonic() + 20
        while len(self.starts()) < times:
            self.assertLess(time.monotonic(), until, "the follow was never started")
            time.sleep(0.02)

    # -- the login ---------------------------------------------------------------------------------

    def ask(self, user=ME, interval=None, limit=600):
        with open(self.at("seat.json"), "w") as f:
            json.dump(
                {
                    "stages": STAGES,
                    "progressInterval": interval,
                    "firstHome": {
                        "accounts": [ME],
                        "limit": limit,
                        "without": WITHOUT,
                        "causes": CAUSES,
                        "ends": ["done", "failed", "retrying"],
                        "fetchPause": 1,
                        "runDir": self.at("run"),
                        "stateDir": self.at("state"),
                        "progressLog": "nix-log",
                        "rootedHome": "home",
                        "activatedKey": "activated",
                        # Relative to the account's home; absolute here, so it is the test's.
                        "activeMark": self.at("mark"),
                        "unitPrefix": "contract-follow",
                    },
                },
                f,
            )
        ours, theirs = socket.socketpair()
        self.helper = subprocess.Popen(
            [os.environ["FIRST_HOME"]], stdin=theirs, cwd=self.dir
        )
        theirs.close()
        self.addCleanup(self.helper.wait)
        self.addCleanup(self.helper.kill)
        self.addCleanup(ours.close)
        ours.settimeout(60)
        broker = Framed(ours)
        broker.write({"type": "first-home", "username": user})
        return broker

    def rest(self, broker):
        said = []
        while not said or said[-1]["type"] not in ("ok", "refused"):
            said.append(broker.read())
        self.assertEqual(self.helper.wait(timeout=10), 0)
        return said

    def test_a_first_home_is_started_shown_and_waited_for(self):
        broker = self.ask()
        self.started()
        self.assertEqual(
            self.starts(), [f"start --no-block contract-follow-{ME}.service"]
        )
        self.assertEqual(broker.read(), WAITING)
        self.begins()
        self.assertEqual(broker.read(), progress("verifying"))
        self.record("building")
        self.assertEqual(broker.read(), progress("building"))
        self.record("activating")
        self.assertEqual(broker.read(), progress("activating"))
        self.home_arrives()
        self.assertEqual(self.rest(broker), [OK])

    def test_an_account_with_a_home_is_not_waited_for(self):
        os.symlink("/nix/store/home", self.at("mark"))
        self.assertEqual(self.rest(self.ask()), [OK])
        self.assertEqual(self.starts(), [])

    def test_nor_is_one_whose_last_home_the_follow_restores(self):
        # A wiped home on a tmpfs /home: activated here before, and still rooted.
        self.rooted()
        open(self.at("state", ME, "activated"), "w").close()
        self.assertEqual(self.rest(self.ask()), [OK])
        self.assertEqual(self.starts(), [])

    def test_one_that_was_never_activated_is_no_home(self):
        # A home is rooted before it is activated: this one's activation is under way, or failed, or
        # was cut off.
        self.rooted()
        self.begins()
        self.record("activating")
        broker = self.ask()
        self.started()
        self.assertEqual(broker.read(), progress("activating"))
        self.record("failed", "activate")
        self.assertEqual(
            self.rest(broker), [refused(f"{WITHOUT}: your home could not be activated")]
        )
        # The next login asks for it again.
        broker = self.ask()
        self.started(times=2)
        self.begins()
        self.assertEqual(broker.read(), WAITING)
        self.assertEqual(broker.read(), progress("verifying"))
        self.home_arrives()
        self.assertEqual(self.rest(broker), [OK])

    def test_nor_is_a_record_of_one_that_is_gone(self):
        open(self.at("state", ME, "activated"), "w").close()
        broker = self.ask()
        self.started()
        self.begins()
        self.home_arrives()
        self.assertEqual(self.rest(broker)[-1], OK)

    def test_a_home_that_is_there_is_said_whatever_failed_after(self):
        broker = self.ask()
        self.started()
        self.begins()
        os.symlink("/nix/store/home", self.at("mark"))
        self.record("failed", "error")
        self.assertEqual(self.rest(broker)[-1], OK)

    def test_a_name_the_seat_does_not_follow_is_told_nothing(self):
        for name in ("root", "../" + ME, "", None, [ME]):
            with self.subTest(name=name):
                self.assertEqual(self.rest(self.ask(name)), [refused(WITHOUT)])
        self.assertEqual(self.starts(), [])

    def test_a_failed_build_is_said_at_once(self):
        broker = self.ask()
        self.started()
        self.begins()
        self.record("building")
        self.record("failed", "build")
        self.assertEqual(
            self.rest(broker)[-1], refused(f"{WITHOUT}: your home could not be built")
        )

    def test_a_source_out_of_reach_is_tried_once_more(self):
        broker = self.ask()
        self.started()
        self.begins()
        self.record("retrying", "fetch")
        said = [broker.read(), broker.read()]
        if said[1] == progress("verifying"):
            said[1] = broker.read()
        self.assertEqual(
            said, [WAITING, notice("can't reach your source, trying again")]
        )
        # Asked for, rather than waited for: systemd's own next try may be minutes away.
        self.started(times=2)
        self.begins()
        time.sleep(1.5)
        self.record("retrying", "fetch")
        self.assertEqual(
            self.rest(broker)[-1], refused(f"{WITHOUT}: can't reach your source")
        )

    def test_what_a_follow_before_this_login_said_is_not_its_answer(self):
        self.begins()
        self.record("failed", "build")
        broker = self.ask()
        self.started()
        time.sleep(1.5)
        self.begins()
        self.assertEqual(broker.read(), WAITING)
        self.assertEqual(broker.read(), progress("verifying"))
        self.home_arrives()
        self.assertEqual(self.rest(broker), [OK])

    def test_a_follow_already_under_way_is_joined(self):
        self.begins()
        self.record("building")
        broker = self.ask()
        self.assertEqual(broker.read(), progress("building"))
        self.home_arrives()
        self.assertEqual(self.rest(broker), [OK])

    def test_the_wait_has_a_limit(self):
        broker = self.ask(limit=2)
        self.started()
        self.begins()
        self.record("building")
        self.assertEqual(
            self.rest(broker)[-1],
            refused(
                "your home is taking long, starting without it: it comes when ready"
            ),
        )

    def test_a_follow_that_never_says_how_it_ended_is_not_waited_out(self):
        for ran in (False, True):
            with self.subTest(ran=ran):
                self.unit(FAILED)
                broker = self.ask()
                if ran:
                    self.begins()
                self.assertEqual(self.rest(broker)[-1], refused(WITHOUT))

    def says_it_waits(self, broker, updates=2):
        for _ in range(updates):
            line = broker.read()
            self.assertEqual(line["type"], "notice")
            self.assertRegex(line["text"], r"^waiting for your home, \d+s so far$")

    def test_one_that_waits_for_the_network_to_start_is(self):
        # Or for another follow of the account to finish: this one has said nothing yet, so the person
        # is told at once that they wait, and goes on being told.
        self.unit("ActiveState=inactive\nJob=12\n")
        broker = self.ask(interval=2)
        self.assertEqual(broker.read(), WAITING)
        self.says_it_waits(broker, updates=3)
        self.begins()
        while (said := broker.read())["type"] == "notice":
            pass
        self.assertEqual(said, progress("verifying"))
        self.home_arrives()
        self.assertEqual(self.rest(broker)[-1], OK)

    def test_it_goes_on_saying_so_until_a_failed_fetch_is_tried_again(self):
        broker = self.ask(interval=1)
        self.started()
        self.begins()
        self.record("retrying", "fetch")
        while broker.read() != notice("can't reach your source, trying again"):
            pass
        self.says_it_waits(broker)

    def test_a_systemd_that_does_not_answer_opens_the_session(self):
        self.replace(self.at("broken"), "")
        self.assertEqual(self.rest(self.ask()), [refused(WITHOUT)])

    def test_a_record_that_is_no_record_is_skipped(self):
        broker = self.ask()
        self.started()
        for junk in ('{"state":', "[]", '{"state":"evil","run":"x"}', '{"state":{}}'):
            self.replace(self.at("run", ME, "status"), junk)
            time.sleep(0.6)
        self.assertEqual(broker.read(), WAITING)
        self.begins()
        self.assertEqual(broker.read(), progress("verifying"))
        self.home_arrives()
        self.assertEqual(self.rest(broker), [OK])

    def test_a_cause_it_has_no_words_for_is_not_repeated(self):
        broker = self.ask()
        self.started()
        self.begins()
        self.record("failed", "EVIL")
        self.assertEqual(
            self.rest(broker)[-1],
            refused(f"{WITHOUT}: something went wrong on this host"),
        )

    def test_a_long_stage_says_how_far_along_it_is_in_our_words(self):
        broker = self.ask(interval=1)
        self.started()
        self.assertEqual(broker.read(), WAITING)
        self.begins()
        self.assertEqual(broker.read(), progress("verifying"))
        self.record("building")
        with open(self.at("state", ME, "nix-log"), "w") as f:
            f.write(BUILDS)
        lines = []
        while len(lines) < 2:
            msg = broker.read()
            if msg["type"] == "notice" and "building" in msg["text"]:
                lines.append(msg["text"])
        for line in lines:
            self.assertRegex(
                line, r"^building your home \[#{9}-{11}\] 46% 12/26 built, \ds so far$"
            )
        self.home_arrives()
        self.assertEqual(self.rest(broker)[-1], OK)

    def test_null_is_one_line_per_stage(self):
        broker = self.ask(interval=None)
        self.started()
        self.begins()
        threading.Timer(3, self.home_arrives).start()
        self.assertEqual(self.rest(broker), [WAITING, progress("verifying"), OK])

    def test_a_login_that_is_abandoned_ends_the_wait_and_not_the_follow(self):
        broker = self.ask()
        self.started()
        self.begins()
        broker.read()
        broker.close()
        self.assertEqual(self.helper.wait(timeout=10), 0)
        self.assertEqual(len(self.starts()), 1)


if __name__ == "__main__":
    unittest.main()
