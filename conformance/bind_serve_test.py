"""The bind socket's server (../greeter/bind_serve.py), run as the seat runs it: its stdin is the
connection, and the bind helper is a stand-in whose code each test gives ($HELPER). What the broker
would read is observed at the other end of the socket."""

import json
import os
import re
import socket
import subprocess
import tempfile
import time
import unittest

from greetd_framing import Framed

STAGES = {"fetching": "fetching your source", "building": "building your home"}
URL = "git+https://me:s3cret@forge.example.com/users.git"

# What Nix writes of twelve builds done out of twenty-six.
LOG = r"""
import os, sys, time
def say(line): print(line, flush=True)
def log(text):
    with open(os.environ["CONTRACT_PROGRESS_LOG"], "a") as f: f.write(text)
BUILDS = '{"action":"start","id":7,"level":0,"parent":0,"text":"EVIL","type":104}\n'
BUILDS += '{"action":"result","fields":[12,26,1,0],"id":7,"type":105}\n'
"""


class Serve(unittest.TestCase):
    def setUp(self):
        dir = tempfile.TemporaryDirectory()
        self.addCleanup(dir.cleanup)
        self.dir = dir.name
        self.tmp = os.path.join(self.dir, "tmp")
        os.mkdir(self.tmp)

    def serve(self, helper, interval, url=URL):
        """Start the server on a request; the broker's end of the connection."""
        with open(os.path.join(self.dir, "seat.json"), "w") as f:
            json.dump({"stages": STAGES, "progressInterval": interval}, f)
        ours, theirs = socket.socketpair()
        self.server = subprocess.Popen(
            [os.environ["BIND_SERVE"]],
            stdin=theirs,
            cwd=self.dir,
            env=dict(os.environ, HELPER=LOG + helper, TMPDIR=self.tmp, DIR=self.dir),
        )
        theirs.close()
        self.addCleanup(self.server.wait)
        self.addCleanup(ours.close)
        broker = Framed(ours)
        broker.write(
            {"type": "request", "url": url, "username": "alice", "password": "pw"}
        )
        return broker

    def answers(self, helper, interval, url=URL):
        broker = self.serve(helper, interval, url)
        said = []
        while not said or said[-1]["type"] not in ("ok", "refused"):
            said.append(broker.read())
        self.server.wait()
        self.assertEqual(os.listdir(self.tmp), [], "the log outlived the bind")
        return said

    def test_null_is_one_message_per_stage_and_no_log(self):
        said = self.answers(
            """
assert "CONTRACT_PROGRESS_LOG" not in os.environ
say("progress fetching"); time.sleep(1.5); say("progress building"); time.sleep(1.5)
say("ok plasma")
""",
            None,
        )
        self.assertEqual(
            said,
            [
                {"type": "progress", "stage": "fetching"},
                {"type": "progress", "stage": "building"},
                {"type": "ok", "desktop": "plasma"},
            ],
        )

    def test_a_long_stage_says_how_far_along_it_is(self):
        said = self.answers(
            """
say("progress building"); log(BUILDS); time.sleep(2.5); say("ok ")
""",
            1,
        )
        self.assertEqual(said[0], {"type": "progress", "stage": "building"})
        self.assertEqual(len(said), 4, said)
        for notice in said[1:3]:
            self.assertEqual(notice["type"], "notice")
            self.assertRegex(
                notice["text"],
                r"^building your home \[#{9}-{11}\] 46% 12/26 built, \ds so far$",
            )

    def test_a_builder_that_reports_nothing_still_shows_the_time(self):
        said = self.answers('say("progress building"); time.sleep(1.5); say("ok ")', 1)
        self.assertEqual(
            said[1], {"type": "notice", "text": "building your home, 1s so far"}
        )

    def test_a_stage_counts_only_its_own_work(self):
        said = self.answers(
            r"""
say("progress fetching"); log(BUILDS + '{"action":"stop","id":7}\n')
say("progress building"); time.sleep(1.5); say("ok ")
""",
            1,
        )
        self.assertEqual(said[2]["text"], "building your home, 1s so far")

    def test_the_log_is_roots_alone(self):
        self.answers(
            """
import stat
log("x")
path = os.environ["CONTRACT_PROGRESS_LOG"]
modes = [stat.S_IMODE(os.stat(p).st_mode) for p in (os.path.dirname(path), path)]
say("ok " if modes == [0o700, 0o600] else f"refused {modes}")
sys.exit(modes != [0o700, 0o600])
""",
            1,
        )
        self.assertEqual(self.server.returncode, 0)

    def test_a_retry_is_shown_and_a_stage_announced_once(self):
        for interval in (None, 60):
            said = self.answers(
                """
say("progress fetching"); say("refused the first why"); say("retrying")
say("progress fetching"); say("refused the last why"); sys.exit(1)
""",
                interval,
            )
            self.assertEqual(
                said,
                [
                    {"type": "progress", "stage": "fetching"},
                    {
                        "type": "notice",
                        "text": "can't reach forge.example.com, trying again",
                    },
                    {"type": "refused", "reason": "the last why"},
                ],
            )

    def retried(self, url):
        said = self.answers('say("retrying"); say("ok ")', None, url)
        self.assertEqual(said[0]["type"], "notice")
        return said[0]["text"]

    def test_a_retry_names_the_host_alone(self):
        for url, host in {
            "git+https://forge.example.com/me/users.git": "forge.example.com",
            "git+https://me:s3cret@forge.example.com:8443/u?ref=main": "forge.example.com",
            "github:me/users": "github.com",
            "github:me/users?host=ghe.example.com": "ghe.example.com",
            "gitlab:me/users": "gitlab.com",
            "sourcehut:~me/users": "git.sr.ht",
            "git+https://" + "a" * 40 + "/x": "a" * 40,
        }.items():
            line = self.retried(url)
            self.assertEqual(line, f"can't reach {host}, trying again")
            # On an 80-column console, after agreety's `info: `.
            self.assertLessEqual(len(line), 74)

    def test_a_host_it_cannot_name_is_your_source(self):
        for url in (
            "git+file:///nix/store/x/user.git",
            "git+https://\x1b[31m/x",
            "git+https://[::1/x",
            "git+https://" + "a" * 200 + "/x",
            "github:me/users?host=%1b%5b31m",
            "github:me/users?host=ghe.example.com%0a",
            "",
        ):
            self.assertEqual(self.retried(url), "can't reach your source, trying again")

    def test_a_retry_that_works_is_no_refusal(self):
        said = self.answers(
            """
say("progress building"); say("refused no inputs"); say("retrying"); say("ok ")
""",
            None,
        )
        self.assertEqual(
            said[1:],
            [
                {
                    "type": "notice",
                    "text": "can't fetch your home's sources, trying again",
                },
                {"type": "ok", "desktop": ""},
            ],
        )

    def test_a_dropped_connection_lets_the_bind_finish(self):
        broker = self.serve(
            """
say("progress building"); log(BUILDS); time.sleep(3); say("progress activating")
open(os.path.join(os.environ["DIR"], "done"), "w"); say("ok ")
""",
            1,
        )
        broker.read()
        broker.close()
        self.assertEqual(self.server.wait(timeout=30), 0)
        self.assertTrue(os.path.exists(os.path.join(self.dir, "done")))
        self.assertEqual(os.listdir(self.tmp), [])

    def test_a_broker_that_stops_reading_does_not_hold_the_bind(self):
        # A front end that wants a click per message: updates wait for nobody.
        self.serve('say("progress building"); time.sleep(3); say("ok ")', 0.0001)
        self.assertEqual(self.server.wait(timeout=30), 0)

    def test_a_hostile_log_costs_only_the_numbers(self):
        started = time.monotonic()
        said = self.answers(
            r"""
say("progress building"); log("[" * (40 << 20)); log("\n{}\n\0\x1b[2J\n" + BUILDS)
time.sleep(4); say("ok ")
""",
            1,
        )
        self.assertLess(time.monotonic() - started, 30)
        texts = [m["text"] for m in said if m["type"] == "notice"]
        self.assertTrue(re.search("12/26 built", texts[-1]), texts)
        self.assertFalse(any("EVIL" in t for t in texts))


if __name__ == "__main__":
    unittest.main()
