"""Nix's log, read while Nix writes it: the file `json-log-path` names, a line at a time.

What is in it is an arriving user's to choose, whole build logs included, so nothing here grows with
it: a read stops after MOST_AT_ONCE bytes and goes on at the next one, a line longer than
LONGEST_LINE is dropped, and once KEEP bytes were read the file is emptied. Nix appends to it, so it
writes on from there; a line it writes in that very moment may be lost, so what is read here is good
for a guide, not for a record.
"""

import os

LONGEST_LINE = 1 << 16
MOST_AT_ONCE = 1 << 25
KEEP = 1 << 23
CHUNK = 1 << 16


class Tail:
    def __init__(self, path):
        self.path = path
        self.offset = 0
        # The start of a line whose end is not written yet, and whether it is too long to keep.
        self.partial = b""
        self.dropping = False

    def read(self):
        """The whole lines written since the last read."""
        try:
            log = open(self.path, "rb", buffering=0)
        except OSError:
            return
        with log:
            log.seek(self.offset)
            until = self.offset + MOST_AT_ONCE
            while self.offset < until:
                chunk = log.read(CHUNK)
                if not chunk:
                    if self.offset >= KEEP:
                        os.truncate(self.path, 0)
                        self.offset = 0
                    return
                self.offset += len(chunk)
                yield from self._lines(chunk)

    def _lines(self, chunk):
        *whole, rest = chunk.split(b"\n")
        for line in whole:
            line, self.partial = self.partial + line, b""
            if not self.dropping:
                yield line
            self.dropping = False
        self.partial += rest
        if len(self.partial) > LONGEST_LINE:
            self.dropping = True
        if self.dropping:
            self.partial = b""
