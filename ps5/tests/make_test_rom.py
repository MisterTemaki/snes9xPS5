#!/usr/bin/env python3
"""Builds a tiny 32 KiB LoROM for the host tests (no game data needed).

The ROM turns the screen on with backdrop colour red; while SNES button B is held (read through the
auto-joypad registers in the NMI handler) the backdrop is green. So a de-tiled flip shows whether the
whole chain works: CPU, PPU, the port's scaler and tiler, and the pad -> Snes9x input mapping.

    make_test_rom.py out.sfc [ntsc|pal|msu]

sram / sram2: an NTSC ROM with 2 KiB of battery RAM that writes $42 / $43 to its first byte ($70:0000), as a game
saving does.
ra (2.11, RetroAchievements): an NTSC ROM with 2 KiB of battery RAM that writes $5A to its second byte ($70:0001) at
reset, and in each NMI counts the frames in work RAM $0011 (INC, wrapping at 256) and stores the joypad's high byte in
$0010 ($80 while B is held). The fake server's achievements read those bytes (RetroAchievements' addresses $000010,
$000011 and $020001: work RAM, then the cartridge RAM).
netplay (2.12): an NTSC ROM whose NMI adds the eight auto-joypad bytes ($4218-$421F: players 1 and 2, and player 3 on a
multitap) into work RAM $20-$27 every frame, and paints the backdrop from the B buttons: red for player 1, green for
player 2, blue for player 3 (mixed when several are held; black when none is).
msu: an NTSC ROM that also starts MSU-1 track 1 at full volume, playing and repeating (write $2004/$2005 =
track 1, $2006 = volume $FF, $2007 = play + repeat), as an MSU-1 patched game does.
msustop / msustop0 (2.13): an NTSC ROM that picks MSU-1 track 1 (msustop0: track 0) at full volume without playing it,
and plays it (once) while B is held (write $2007 = play in the NMI), as a game does that picks a track before its scene.
lag / lagmsu (2.13, run-ahead): an NTSC ROM that answers B two frames late, as many games do: each NMI keeps B for
three frames ($32 this one, $33 the one before, $34 two before) and paints the backdrop green from $34 (else red), with
the frame counter ($11) in the blue bits, so every frame's picture is its own. lagmsu also plays MSU-1 track 1 (as msu).
"""
import struct
import sys

out = sys.argv[1]
region = sys.argv[2] if len(sys.argv) > 2 else "ntsc"
msu = region in ("msu", "lagmsu", "msustop", "msustop0")
msustop = region in ("msustop", "msustop0")
msu_track = 0 if region == "msustop0" else 1
lag = region in ("lag", "lagmsu")
ra = region == "ra"
netplay = region == "netplay"
sram = {"sram": 0x42, "sram2": 0x43}.get(region)
if msu or sram or ra or netplay or lag:
    region = "ntsc"

rom = bytearray([0xFF] * 0x8000)

reset = bytes([
    0x78,                    # SEI
    0x18, 0xFB,              # CLC; XCE        native mode
    0xA9, 0x8F, 0x8D, 0x00, 0x21,  # LDA #$8F; STA $2100  forced blank
    0x9C, 0x21, 0x21,        # STZ $2121       CGRAM address 0
    0xA9, 0x1F, 0x8D, 0x22, 0x21,  # LDA #$1F; STA $2122  red (BGR555 0x001F), low byte
    0x9C, 0x22, 0x21,        # STZ $2122       high byte
    0xA9, 0x0F, 0x8D, 0x00, 0x21,  # LDA #$0F; STA $2100  screen on, full brightness
]) + (bytes([
    0xA9, msu_track, 0x8D, 0x04, 0x20,  # LDA #track; STA $2004  MSU-1 track, low byte (1; msustop0: 0)
    0x9C, 0x05, 0x20,        # STZ $2005       high byte: loads the track
    0xA9, 0xFF, 0x8D, 0x06, 0x20,  # LDA #$FF; STA $2006  volume
]) + (b"" if msustop else bytes([
    0xA9, 0x03, 0x8D, 0x07, 0x20,  # LDA #$03; STA $2007  play + repeat
])) if msu else b"") + (bytes([
    0xA9, sram, 0x8F, 0x00, 0x00, 0x70,  # LDA #value; STA $700000  the battery RAM's first byte
]) if sram else b"") + (bytes([
    0xA9, 0x5A, 0x8F, 0x01, 0x00, 0x70,  # LDA #$5A; STA $700001  the battery RAM's second byte
    0x64, 0x10, 0x64, 0x11,  # STZ $10; STZ $11   joypad copy, frame counter
]) if ra else b"") + (bytes([
    0x64, 0x11, 0x64, 0x32, 0x64, 0x33, 0x64, 0x34,  # STZ $11, $32, $33, $34   frame counter, B three frames
]) if lag else b"") + bytes([
    0xA9, 0x81, 0x8D, 0x00, 0x42,  # LDA #$81; STA $4200  NMI + auto joypad read
    0xCB,                    # loop: WAI
    0x80, 0xFD,              # BRA loop
])
nmi = bytes([
    0x48,                    # PHA
    0xAD, 0x10, 0x42,        # LDA $4210       acknowledge NMI
]) + (bytes([
    0xE6, 0x11,              # INC $11         frame counter (work RAM $7E0011)
]) if ra else b"") + bytes([
    0xAD, 0x19, 0x42,        # LDA $4219       joypad 1 high byte: B Y Sel Start U D L R
]) + (bytes([
    0x85, 0x10,              # STA $10         the joypad's high byte (work RAM $7E0010)
]) if ra else b"") + bytes([
    0x29, 0x80,              # AND #$80        B
    0xF0, 0x14 if msustop else 0x0F,  # BEQ red
]) + (bytes([
    0xA9, 0x01, 0x8D, 0x07, 0x20,  # LDA #$01; STA $2007  msustop: play the track picked (once)
]) if msustop else b"") + bytes([
    0x9C, 0x21, 0x21,        # STZ $2121
    0xA9, 0xE0, 0x8D, 0x22, 0x21,  # green 0x03E0
    0xA9, 0x03, 0x8D, 0x22, 0x21,
    0x68, 0x40,              # PLA; RTI
    0x9C, 0x21, 0x21,        # red: STZ $2121
    0xA9, 0x1F, 0x8D, 0x22, 0x21,
    0x9C, 0x22, 0x21,
    0x68, 0x40,              # PLA; RTI
])
if netplay:
    acc = b"".join(bytes([0xA5, 0x20 + k, 0x18, 0x6D, 0x18 + k, 0x42, 0x85, 0x20 + k]) for k in range(8))
    nmi = bytes([
        0x48,                    # PHA
        0xAD, 0x10, 0x42,        # LDA $4210       acknowledge NMI
    ]) + acc + bytes([           # $20+k += $4218+k (k = 0..7)
        0x64, 0x30, 0x64, 0x31,  # STZ $30; STZ $31   the colour (BGR555), low and high byte
        0xAD, 0x19, 0x42, 0x29, 0x80, 0xF0, 0x06,      # player 1's B?
        0xA5, 0x30, 0x09, 0x1F, 0x85, 0x30,            #   red  0x001F
        0xAD, 0x1B, 0x42, 0x29, 0x80, 0xF0, 0x0C,      # player 2's B?
        0xA5, 0x30, 0x09, 0xE0, 0x85, 0x30,            #   green 0x03E0
        0xA5, 0x31, 0x09, 0x03, 0x85, 0x31,
        0xAD, 0x1F, 0x42, 0x29, 0x80, 0xF0, 0x06,      # player 3's B (port 2's second line: the multitap)?
        0xA5, 0x31, 0x09, 0x7C, 0x85, 0x31,            #   blue 0x7C00
        0x9C, 0x21, 0x21,        # STZ $2121
        0xA5, 0x30, 0x8D, 0x22, 0x21,
        0xA5, 0x31, 0x8D, 0x22, 0x21,
        0x68, 0x40,              # PLA; RTI
    ])
if lag:
    nmi = bytes([
        0x48,                    # PHA
        0xAD, 0x10, 0x42,        # LDA $4210       acknowledge NMI
        0xE6, 0x11,              # INC $11         frame counter
        0xA5, 0x33, 0x85, 0x34,  # LDA $33; STA $34   B two frames ago
        0xA5, 0x32, 0x85, 0x33,  # LDA $32; STA $33   B a frame ago
        0xAD, 0x19, 0x42, 0x29, 0x80, 0x85, 0x32,  # LDA $4219; AND #$80; STA $32   B now
        0x9C, 0x21, 0x21,        # STZ $2121
        0xA5, 0x34,              # LDA $34
        0xF0, 0x12,              # BEQ red
        0xA9, 0xE0, 0x8D, 0x22, 0x21,  # green: low byte $E0
        0xA5, 0x11, 0x29, 0x1F, 0x0A, 0x0A, 0x09, 0x03, 0x8D, 0x22, 0x21,  # high: (counter & 31) << 2 | 3
        0x68, 0x40,              # PLA; RTI
        0xA9, 0x1F, 0x8D, 0x22, 0x21,  # red: low byte $1F
        0xA5, 0x11, 0x29, 0x1F, 0x0A, 0x0A, 0x8D, 0x22, 0x21,  # high: (counter & 31) << 2
        0x68, 0x40,              # PLA; RTI
    ])
rom[0x0000:0x0000 + len(reset)] = reset
rom[0x0100:0x0100 + len(nmi)] = nmi

# header at $FFC0 (file offset 0x7FC0)
title = b"SNES9X PS5 TEST".ljust(21, b" ")
rom[0x7FC0:0x7FD5] = title
rom[0x7FD5] = 0x20          # LoROM, slow
rom[0x7FD6] = 0x02 if (sram or ra) else 0x00  # ROM + RAM + battery, or ROM only
rom[0x7FD7] = 0x05          # 32 KiB
rom[0x7FD8] = 0x01 if (sram or ra) else 0x00  # 2 KiB of battery RAM, or none
rom[0x7FD9] = 0x01 if region == "ntsc" else 0x02  # USA / Europe
rom[0x7FDA] = 0x00
rom[0x7FDB] = 0x00
# vectors: native NMI $FFEA, emulation RESET $FFFC
struct.pack_into("<H", rom, 0x7FEA, 0x8100)
struct.pack_into("<H", rom, 0x7FFA, 0x8100)
struct.pack_into("<H", rom, 0x7FFC, 0x8000)
# checksum
struct.pack_into("<HH", rom, 0x7FDC, 0xFFFF, 0x0000)
csum = sum(rom) & 0xFFFF
struct.pack_into("<HH", rom, 0x7FDC, csum ^ 0xFFFF, csum)

with open(out, "wb") as f:
    f.write(rom)
print(f"wrote {out} ({region})")
