"""Reading Nix's log while Nix writes it (../greeter/nix_log.py), over a real file."""

import os
import tempfile
import unittest

import nix_log


class Tail(unittest.TestCase):
    def setUp(self):
        dir = tempfile.TemporaryDirectory()
        self.addCleanup(dir.cleanup)
        self.path = os.path.join(dir.name, "log")
        self.tail = nix_log.Tail(self.path)

    def write(self, data):
        with open(self.path, "ab") as f:
            f.write(data)

    def read(self):
        return list(self.tail.read())

    def test_no_log_yet_is_no_lines(self):
        self.assertEqual(self.read(), [])

    def test_each_line_once_and_only_when_it_is_whole(self):
        self.write(b"one\ntwo\nthr")
        self.assertEqual(self.read(), [b"one", b"two"])
        self.assertEqual(self.read(), [])
        self.write(b"ee\n")
        self.assertEqual(self.read(), [b"three"])

    def test_a_line_too_long_is_dropped_and_the_next_one_read(self):
        self.write(b"one\n" + b"x" * (3 * nix_log.LONGEST_LINE))
        self.assertEqual(self.read(), [b"one"])
        self.write(b"x" * nix_log.LONGEST_LINE + b"\ntwo\n")
        self.assertEqual(self.read(), [b"two"])

    def test_one_read_is_bounded_and_the_next_goes_on(self):
        line = b"y" * 1023 + b"\n"
        count = nix_log.MOST_AT_ONCE // len(line) + 100
        self.write(line * count)
        first = self.read()
        self.assertLess(len(first), count)
        self.assertEqual(len(first) + len(self.read()), count)

    def test_what_was_read_does_not_pile_up_on_disk(self):
        line = b"z" * 1023 + b"\n"
        for _ in range(3):
            self.write(line * (nix_log.KEEP // len(line) + 1))
            self.assertTrue(self.read())
            self.assertLess(os.path.getsize(self.path), nix_log.KEEP)
        self.write(b"after\n")
        self.assertEqual(self.read(), [b"after"])


if __name__ == "__main__":
    unittest.main()
