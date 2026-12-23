"""The line a person reads while a home arrives (../greeter/progress.py), as a pure function of Nix's
log and the clock. The log lines are the shapes Nix 2.34.7 wrote for a real `flake archive` of a
tarball input and a real substitution of `hello`."""

import json
import unittest

import progress

MIB = 1 << 20
# What a front end has for the line on an 80-column console: agreety prints `info: ` before it.
ROOM = 80 - len("info: ")


def start(id, type, parent=0):
    return json.dumps(
        {"action": "start", "id": id, "level": 0, "parent": parent, "type": type}
    ).encode()


def stop(id):
    return json.dumps({"action": "stop", "id": id}).encode()


def result(id, type, *fields):
    return json.dumps(
        {"action": "result", "fields": fields, "id": id, "type": type}
    ).encode()


def moved(id, done, expected):
    return result(id, 105, done, expected, 0, 0)


def stage_of(*lines, words="building your home", now=0):
    stage = progress.Stage(words, now)
    for line in lines:
        stage.feed(line)
    return stage


class Elapsed(unittest.TestCase):
    def test_no_numbers_from_nix_shows_only_the_time(self):
        stage = stage_of()
        self.assertEqual(stage.line(4), "building your home, 4s so far")
        self.assertEqual(stage.line(130), "building your home, 2m10s so far")
        self.assertEqual(stage.line(3720), "building your home, 1h02m so far")

    def test_the_words_are_the_callers(self):
        stage = stage_of(words="fetching your source")
        self.assertEqual(stage.line(9), "fetching your source, 9s so far")


class Builds(unittest.TestCase):
    def test_a_bar_counts_and_the_time_so_far(self):
        stage = stage_of(start(76, 104), moved(76, 12, 26))
        self.assertEqual(
            stage.line(130),
            "building your home [#########-----------] 46% 12/26 built, 2m10s so far",
        )

    def test_a_build_total_nix_took_back_shows_only_the_time(self):
        # What Nix says of a derivation it finds in a cache: one build expected, then none.
        stage = stage_of(start(76, 104), moved(76, 0, 1), moved(76, 0, 0))
        self.assertEqual(stage.line(5), "building your home, 5s so far")

    def test_the_bar_holds_when_nix_finds_more_work(self):
        stage = stage_of(start(76, 104), moved(76, 10, 20))
        self.assertIn("[##########----------] 50% 10/20 built", stage.line(4))
        stage.feed(moved(76, 11, 100))
        self.assertIn("] 50% 11/100 built", stage.line(8))
        stage.feed(moved(76, 75, 100))
        self.assertIn("] 75% 75/100 built", stage.line(12))


class Downloads(unittest.TestCase):
    def copying(self, done, expected):
        return stage_of(
            start(1, 102),
            result(1, 106, 100, expected),
            start(2, 100),
            moved(2, done, done + 5),
        )

    def test_a_bar_and_bytes(self):
        line = self.copying(310 * MIB, 790 * MIB).line(4)
        self.assertRegex(line, r"^downloading your home \[#+-+\] 39% 310/790 MiB$")

    def test_time_left_after_ten_seconds_of_data(self):
        stage = self.copying(100 * MIB, 790 * MIB)
        self.assertNotIn("left", stage.line(0))
        stage.feed(moved(2, 140 * MIB, 200 * MIB))
        self.assertNotIn("left", stage.line(8))
        stage.feed(moved(2, 160 * MIB, 200 * MIB))
        # 60 MiB in 12 s is 5 MiB/s; 630 MiB are left, so 126 s.
        line = stage.line(12)
        self.assertTrue(line.endswith("160/790 MiB, about 2 min left"), line)

    def test_time_left_below_a_minute_and_above_an_hour(self):
        stage = self.copying(0, 160 * MIB)
        stage.line(0)
        stage.feed(moved(2, 60 * MIB, 160 * MIB))
        line = stage.line(12)
        self.assertTrue(line.endswith(", about 20s left"), line)
        stage = self.copying(0, 5400 * MIB)
        stage.line(0)
        stage.feed(moved(2, 12 * MIB, 5400 * MIB))
        line = stage.line(12)
        self.assertTrue(line.endswith(", about 1h30m left"), line)

    def test_a_stalled_download_promises_nothing(self):
        stage = self.copying(100 * MIB, 790 * MIB)
        stage.line(0)
        stage.feed(moved(2, 200 * MIB, 790 * MIB))
        self.assertIn("left", stage.line(12))
        for now in range(16, 80, 4):
            line = stage.line(now)
        self.assertNotIn("left", line)

    def test_finished_copies_still_count(self):
        stage = self.copying(300 * MIB, 790 * MIB)
        stage.feed(stop(2))
        stage.feed(start(3, 100))
        stage.feed(moved(3, 10 * MIB, 50 * MIB))
        self.assertIn(" 310/790 MiB", stage.line(4))

    def test_downloads_come_before_builds_and_give_way_to_them(self):
        stage = self.copying(310 * MIB, 790 * MIB)
        stage.feed(start(76, 104))
        stage.feed(moved(76, 0, 3))
        self.assertIn("downloading your home", stage.line(4))
        stage.feed(moved(2, 790 * MIB, 790 * MIB))
        self.assertIn("0/3 built", stage.line(8))

    def test_an_input_download_is_shown_in_its_own_words(self):
        # `nix flake archive` of a tarball input: a file transfer under no activity.
        stage = stage_of(start(9, 101), moved(9, 12 * MIB, 40 * MIB))
        self.assertRegex(
            stage.line(4), r"^downloading your sources \[#+-+\] 30% 12/40 MiB$"
        )

    def test_a_cache_lookup_and_a_builds_own_claims_are_not_input_downloads(self):
        # A narinfo is fetched under a query, a nar under a copy; and a build may log transfers of
        # its own making (`@nix {...}`), which Nix files under that build.
        for parent in (109, 100, 105, 108):
            stage = stage_of(
                start(5, parent), start(9, 101, 5), moved(9, 12 * MIB, 40 * MIB)
            )
            self.assertNotIn("sources", stage.line(4))

    def test_a_length_the_server_did_not_give_shows_only_the_time(self):
        stage = stage_of(start(9, 101), moved(9, 12 * MIB, 0))
        self.assertEqual(stage.line(4), "building your home, 4s so far")


class Next(unittest.TestCase):
    def test_what_is_finished_stays_behind_and_what_runs_comes_along(self):
        # The next stage's Nix may have begun before its caller read that the stage had.
        stage = stage_of(
            start(1, 104), moved(1, 5, 5), stop(1), start(2, 104), moved(2, 1, 4)
        ).then("activating your home", 60)
        self.assertRegex(
            stage.line(64), r"^activating your home \[.*\] 25% 1/4 built, 4s so far$"
        )
        self.assertEqual(
            stage_of(start(1, 104), moved(1, 5, 5), stop(1)).then("next", 60).line(64),
            "next, 4s so far",
        )


class Untrusted(unittest.TestCase):
    def test_nothing_malformed_stops_it_or_shows(self):
        stage = stage_of(
            b"",
            b"not json",
            b"[1, 2]",
            b"null",
            b"\xff\xfe",
            b'{"action":"result"',
            b"[" * 100000,
            b'{"action":"start","id":{},"type":100}',
            b'{"action":"start","id":[1],"type":[104]}',
            b'{"action":"result","id":76,"type":105,"fields":"1234"}',
            start(76, 104),
            result(76, 105, "evil", 9, 0, 0),
            result(76, 105, -4, 9, 0, 0),
            result(76, 105, True, 9, 0, 0),
            result(76, 105, 1),
            result(76, 106, "x", 9),
        )
        self.assertEqual(stage.line(4), "building your home, 4s so far")

    def test_names_never_show(self):
        stage = stage_of(
            b'{"action":"msg","level":0,"msg":"EVIL"}',
            b'{"action":"start","fields":["/nix/store/x-EVIL"],"id":2,"level":0,'
            b'"parent":0,"text":"copying EVIL","type":100}',
            moved(2, 5 * MIB, 9 * MIB),
            result(2, 101, "EVIL"),
        )
        self.assertNotIn("EVIL", stage.line(4))
        self.assertIn("5/9 MiB", stage.line(4))

    def test_a_result_type_is_not_a_start_type(self):
        # 105 is a build when it starts and a count when it is a result.
        stage = stage_of(start(8, 105), moved(8, 3, 9))
        self.assertEqual(stage.line(4), "building your home, 4s so far")

    def test_what_it_remembers_is_bounded(self):
        stage = stage_of()
        for id in range(5000):
            stage.feed(start(id, 100))
            stage.feed(result(id, 106, 100, 9))
            stage.feed(start(-id, 112))
        self.assertLessEqual(stage.remembered(), 4096)

    def test_every_line_is_ascii_and_fits(self):
        kinds = ((100, MIB), (101, MIB), (104, 1))
        for total in (1, 9, 99, 999, 9999, 99999, 10**9, 10**15, 10**30):
            for kind, unit in kinds:
                expected = total * unit
                stage = stage_of(start(1, kind), moved(1, 0, expected))
                for now, done in (
                    (0, 0),
                    (12, expected // 1000),
                    (90000, expected - 1),
                ):
                    stage.feed(moved(1, done, expected))
                    line = stage.line(now)
                    self.assertTrue(line.isascii())
                    self.assertNotIn("\n", line)
                    self.assertLessEqual(len(line), ROOM, line)


class Retry(unittest.TestCase):
    def test_it_names_the_host_alone(self):
        for url, host in {
            "git+https://forge.example.com/me/users.git": "forge.example.com",
            "git+https://me:s3cret@forge.example.com:8443/u?ref=main": "forge.example.com",
            "github:me/users": "github.com",
            "github:me/users?host=ghe.example.com": "ghe.example.com",
            "gitlab:me/users": "gitlab.com",
            "sourcehut:~me/users": "git.sr.ht",
        }.items():
            self.assertEqual(
                progress.retry_line(url, inputs=False),
                f"can't reach {host}, trying again",
            )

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
            self.assertEqual(
                progress.retry_line(url, inputs=False),
                "can't reach your source, trying again",
            )

    def test_an_input_is_not_the_source(self):
        line = progress.retry_line("github:me/users", inputs=True)
        self.assertEqual(line, "can't fetch your home's sources, trying again")

    def test_it_fits(self):
        line = progress.retry_line("git+https://" + "a" * 40 + "/x", inputs=False)
        self.assertIn("a" * 40, line)
        self.assertLessEqual(len(line), ROOM)


if __name__ == "__main__":
    unittest.main()
