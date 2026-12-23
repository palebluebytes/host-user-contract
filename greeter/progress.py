"""The line a person reads while a home arrives: Nix's log in, numbers and our own words out.

Nix writes its log as JSON lines when `json-log-path` names a file. A `Stage` is fed those lines and
says, at any moment, how far along it is (ADR-0032):

    downloading your home [######--------] 40% 310/790 MiB, about 2 min left
    building your home [#########-----------] 46% 12/26 built, 2m10s so far
    building your home, 2m10s so far            when Nix gave no numbers

It is pure: no file, no clock, no socket, and nothing about who is waiting or why. The caller reads
the log (./nix_log.py), names the stage and passes the time.

THE LOG IS NOT TRUSTED. It carries package names and whole build logs out of the arriving user's own
code, and the line is shown on a login screen before their session exists. So only counts are ever
taken from it, a line that is not what Nix writes is skipped, and what is remembered is bounded.
"""

import json
import math
import re
from collections import deque
from urllib.parse import parse_qs, urlsplit

# What fits an 80-column console after agreety's `info: `.
WIDTH = 74
MIB = 1 << 20

# Nix's own numbers (libutil/logging.hh). Start and result types are two enums that share values.
COPY, TRANSFER, BUILDS, FETCH_TREE = 100, 101, 104, 112
PROGRESS, SET_EXPECTED = 105, 106

# How many activities are followed at once, per kind; Nix runs a few hundred at the very most.
MOST_ACTIVITIES = 1024
# A count past this is not one.
MOST = 1 << 53

# A download is timed over its last RATE_WINDOW seconds, once there are RATE_AFTER of them.
RATE_AFTER = 10
RATE_WINDOW = 30


def _is_count(n):
    return type(n) is int and 0 <= n <= MOST


class _Meter:
    """How much of one kind of work is done, and of how much, over every activity that did some."""

    def __init__(self):
        # Each running activity's (done, expected), and what the finished ones did.
        self.live = {}
        self.settled = 0
        # What Nix says the whole comes to, by the activity saying so, and what was settled before.
        self.announced = {}
        self.before = 0

    def start(self, id):
        if len(self.live) < MOST_ACTIVITIES:
            self.live[id] = (0, 0)

    def progress(self, id, done, expected):
        if id in self.live:
            self.live[id] = (done, expected)

    def announce(self, id, expected):
        if id in self.announced or len(self.announced) < MOST_ACTIVITIES:
            self.announced[id] = expected

    def stop(self, id):
        self.settled += self.live.pop(id, (0, 0))[0]
        if self.announced.pop(id, None) is not None and not self.announced:
            # That Nix has finished: the next one's total starts from here.
            self.before = self.settled

    def total(self):
        done = self.settled + sum(d for d, _ in self.live.values())
        expected = self.settled + sum(max(d, e) for d, e in self.live.values())
        return done, max(expected, self.before + sum(self.announced.values()))


class _Bar:
    """A bar that never moves backwards, whatever more work Nix finds."""

    def __init__(self):
        self.percent = 0

    def show(self, done, expected, cells):
        self.percent = max(self.percent, done * 100 // expected)
        filled = self.percent * cells // 100
        return f"[{'#' * filled}{'-' * (cells - filled)}] {self.percent}%"


class _Rate:
    """How fast a download goes, over its last seconds."""

    def __init__(self):
        self.samples = deque()

    def left(self, now, done, expected):
        """Seconds left, or None while there is too little to tell by."""
        self.samples.append((now, done))
        while len(self.samples) > 2 and now - self.samples[1][0] >= RATE_WINDOW:
            self.samples.popleft()
        since, had = self.samples[0]
        if now - since < RATE_AFTER or done <= had:
            return None
        return (expected - done) * (now - since) / (done - had)


def _so_far(seconds):
    seconds = max(0, int(seconds))
    if seconds < 60:
        return f"{seconds}s so far"
    if seconds < 3600:
        return f"{seconds // 60}m{seconds % 60:02}s so far"
    return f"{seconds // 3600}h{seconds // 60 % 60:02}m so far"


def _left(seconds):
    if seconds is None or seconds >= 24 * 3600:
        return ""
    if seconds < 55:
        return f", about {max(5, math.ceil(seconds / 5) * 5)}s left"
    minutes = round(seconds / 60)
    if minutes < 60:
        return f", about {minutes} min left"
    return f", about {minutes // 60}h{minutes % 60:02}m left"


def _cells(*rest):
    """How wide the bar may be beside the widest the `rest` of its line gets: 20 where that fits.
    Reckoned from the total, not from how much is done, so the bar keeps its width as that grows."""
    room = WIDTH - len(" [] 100%") - sum(len(r) for r in rest)
    return max(4, min(20, room))


class Stage:
    """One stage of an arrival, from `now` on; `words` say what it is, as the person reads it."""

    def __init__(self, words, now):
        self.words = words
        self.began = now
        self.copies, self.fetches, self.builds = _Meter(), _Meter(), _Meter()
        self.meters = (self.copies, self.fetches, self.builds)
        self.bars = {m: _Bar() for m in self.meters}
        self.rates = {m: _Rate() for m in self.meters}
        # The running fetches of a flake's source or input, whose transfers are its download.
        self.trees = set()

    def then(self, words, now):
        """The stage after this one: it starts from nothing but the work still running, which is its
        own, begun before the caller heard that this stage was over."""
        stage = Stage(words, now)
        stage.trees |= self.trees
        for mine, its in zip(self.meters, stage.meters):
            its.live.update(mine.live)
            its.announced.update(mine.announced)
        return stage

    def remembered(self):
        """How many activities it is following."""
        return len(self.trees) + sum(
            len(m.live) + len(m.announced) for m in self.meters
        )

    def feed(self, line):
        """One line of Nix's log, as bytes; one that is not what Nix writes is skipped."""
        try:
            event = json.loads(line)
            action, id = event["action"], event["id"]
            if type(id) is not int:
                return
            if action == "start":
                self._start(id, event["type"], event.get("parent", 0))
            elif action == "stop":
                self.trees.discard(id)
                for meter in self.meters:
                    meter.stop(id)
            elif action == "result":
                self._result(id, event["type"], event["fields"])
        except (ValueError, LookupError, TypeError, RecursionError):
            return

    def _start(self, id, kind, parent):
        if kind == COPY:
            self.copies.start(id)
        elif kind == BUILDS:
            self.builds.start(id)
        elif kind == FETCH_TREE and len(self.trees) < MOST_ACTIVITIES:
            self.trees.add(id)
        elif kind == TRANSFER and (parent == 0 or parent in self.trees):
            # A source's own download. Every other transfer has a parent: a cache lookup, a copy
            # that is counted already, or a build, whose own log may claim to transfer anything.
            self.fetches.start(id)

    def _result(self, id, kind, fields):
        if not isinstance(fields, list) or len(fields) < 2:
            return
        a, b = fields[:2]
        if not (_is_count(a) and _is_count(b)):
            return
        if kind == PROGRESS:
            for meter in self.meters:
                meter.progress(id, a, b)
        elif kind == SET_EXPECTED and a == COPY:
            self.copies.announce(id, b)

    def line(self, now):
        """What the person reads now."""
        return (
            self._downloading("downloading your home", self.copies, now)
            or self._downloading("downloading your sources", self.fetches, now)
            or self._building(now)
            or f"{self.words}, {_so_far(now - self.began)}"
        )[:WIDTH]

    def _downloading(self, words, meter, now):
        done, expected = meter.total()
        # Below a MiB there is nothing to wait for, and nothing to show in MiB.
        if expected < MIB or done >= expected:
            return None
        total = math.ceil(expected / MIB)
        cells = _cells(words, f" {total}/{total} MiB", ", about 59 min left")
        bar = self.bars[meter].show(done, expected, cells)
        left = _left(self.rates[meter].left(now, done, expected))
        return f"{words} {bar} {done // MIB}/{total} MiB{left}"

    def _building(self, now):
        done, expected = self.builds.total()
        if expected == 0:
            return None
        cells = _cells(self.words, f" {expected}/{expected} built", ", 59m59s so far")
        bar = self.bars[self.builds].show(done, expected, cells)
        return (
            f"{self.words} {bar} {done}/{expected} built, {_so_far(now - self.began)}"
        )


# The forges a source may name by a scheme of their own, and the host each means.
FORGES = {"github": "github.com", "gitlab": "gitlab.com", "sourcehut": "git.sr.ht"}


def _host(url):
    """The host a source's URL names, never the credentials beside it; None if not a plain one."""
    try:
        parts = urlsplit(url)
        if parts.scheme in FORGES:
            host = parse_qs(parts.query).get("host", [FORGES[parts.scheme]])[0]
        else:
            host = parts.hostname or ""
    except ValueError:
        return None
    return host if re.fullmatch(r"[A-Za-z0-9.-]{1,40}", host) else None


def retry_line(url, inputs):
    """What the person reads when a fetch failed and is tried once more: their source at `url`, or,
    when `inputs`, something that source names in turn."""
    if inputs:
        return "can't fetch your home's sources, trying again"
    return f"can't reach {_host(url) or 'your source'}, trying again"
