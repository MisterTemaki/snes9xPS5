#!/usr/bin/env python3
# The release's NOTICES file (make notices, part of make dist): the licences of what the app and the payloads are
# built from, attached to each GitHub release beside the ELF and the app zip (2.12; as Temakix RetroStation's programs
# carry theirs in their folders).
#
#   make_notices.py <out> <title> <intro text file> [<heading>=<file> ...]
#
# The intro (who made the port and what it is built from) comes first, then each heading with the whole of its file
# (a component's licence, or the shaders' table). A missing file stops the build: no notice is ever left out quietly.
#
# SPDX-License-Identifier: MIT
import os
import sys


def main():
    if len(sys.argv) < 4:
        sys.exit("usage: make_notices.py <out> <title> <intro> [heading=file ...]")
    out, title, intro = sys.argv[1:4]
    parts = [title, "=" * len(title), "", open(intro, encoding="utf-8").read().rstrip(), ""]
    for item in sys.argv[4:]:
        heading, _, path = item.partition("=")
        if not os.path.isfile(path):
            sys.exit("make_notices.py: %s: %s is missing" % (heading, path))
        parts += ["", heading, "-" * len(heading), "", open(path, encoding="utf-8", errors="replace").read().rstrip(), ""]
    tmp = out + ".tmp"
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(parts) + "\n")
    os.replace(tmp, out)
    print("%s: %d notices" % (out, len(sys.argv) - 4))


if __name__ == "__main__":
    main()
