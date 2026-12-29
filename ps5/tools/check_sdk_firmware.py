#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Checks that the payload SDK knows the PS5 firmware versions a payload must start on (Snes9x PS5 2.13; NES FCEUmm PS5
1.3's, fceummPS5#3, as Genesis Plus GX PS5 2.5.0 has it).

A payload (the installer, the helper) starts with the SDK's crt (crt1.o): it looks up the console's kernel by its
firmware version (crt/kernel.c, __kernel_init: a switch on the version) and refuses to start on a version it has no
case for. The ps5-payload-dev SDK added 14.00 / 14.10 in v0.45, 14.20 / 14.22 in v0.50, and on its master after v0.50
14.23 (commit 6dfb63e, 2026-11-29), 14.40 (d981b98) and 14.42 (dfcd88c, both 2026-12-23). A payload built with an older
crt does not start at all on those firmwares.

  check_sdk_firmware.py <llvm-objdump> <crt1.o or payload ELF>...

In each file, __kernel_init's own code (llvm-objdump --disassemble-symbols) must compare the version with 0x14200000,
0x14220000, 0x14230000, 0x14400000 and 0x14420000. Only that function is read: the installer carries the helper's
bytes inside it, which must not stand in for its own crt. Exit 1 when a case or the function is missing.
"""
import re
import subprocess
import sys

WANTED = {"14.20": 0x14200000, "14.22": 0x14220000, "14.23": 0x14230000, "14.40": 0x14400000, "14.42": 0x14420000}
objdump, paths = sys.argv[1], sys.argv[2:]
bad = False
for path in paths:
    try:
        out = subprocess.run([objdump, "-d", "--no-show-raw-insn", "--disassemble-symbols=__kernel_init", path],
                             capture_output=True, text=True).stdout
    except FileNotFoundError:
        sys.exit("%s not found: install LLVM's llvm-objdump (it comes with clang/lld 18) or set LLVM_OBJDUMP" % objdump)
    if "<__kernel_init>:" not in out:
        print("%s: no __kernel_init (not a payload built with the ps5-payload-dev SDK's crt?)" % path)
        bad = True
        continue
    found = {int(m, 16) for m in re.findall(r"\$0x([0-9a-f]+)", out)}
    missing = [name for name, word in WANTED.items() if word not in found]
    if missing:
        bad = True
        print("%s: the SDK's crt does not know firmware %s: build its crt from ps5-payload-dev/sdk dfcd88c (2026-12-23) "
              "or newer (README, Building)" % (path, ", ".join(missing)))
    else:
        print("%s: __kernel_init knows firmware %s" % (path, ", ".join(WANTED)))
sys.exit(1 if bad else 0)
