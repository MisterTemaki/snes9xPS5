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
mode7 / mode7split (2.13, HD Mode 7): an NTSC ROM in Mode 7: a 128 x 128 map of four 8 x 8 characters (a colour, stripes,
a one-pixel checker, a ramp) turned 23 degrees and seen 1.75 times smaller, so neighbouring screen pixels skip texels.
mode7split: HDMA sets Mode 1 for lines 0-39, Mode 7 for 40-139 and Mode 1 again from 140 (each frame starts in Mode 1).
mode7mixed: the Mode 7 plane, and HDMA changes the frame under it: pseudo-hires on lines 40-79, interlace on 80-119,
mosaic (4 x 4) on 120-159, Mode 5 interlaced on 160-179, Mode 7 again from 180 (each frame starts in plain Mode 7).
count (2.13, CPU overclock): an NTSC ROM with 2 KiB of battery RAM whose main loop counts (16-bit INC) and whose NMI
stores the frame's count in the battery RAM's first two bytes, then starts again: the CPU time a frame has.
bigsram (2.13): an NTSC ROM whose header says 2^15 KiB of battery RAM (bogus, byte $0F) and which writes $42 to
$77:7FFF, the top of the bank range a mask that large reaches.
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
mode7 = region in ("mode7", "mode7split", "mode7mixed")
mode7split = region == "mode7split"
mode7mixed = region == "mode7mixed"
count = region == "count"
bigsram = region == "bigsram"
if msu or sram or ra or netplay or lag or mode7 or count or bigsram:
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
if mode7:
    import math
    def w2(reg, v):  # a register written twice, low byte then high (Mode 7's matrix, centre, scroll)
        v &= 0xFFFF
        return bytes([0xA9, v & 0xFF, 0x8D, reg & 0xFF, reg >> 8, 0xA9, v >> 8, 0x8D, reg & 0xFF, reg >> 8])
    def dma(bbus, src, size, vmain=None, vaddr=None, cgaddr=None):  # channel 0, one register, from bank 0
        b = b""
        if vmain is not None:
            b += bytes([0xA9, vmain, 0x8D, 0x15, 0x21, 0x9C, 0x16, 0x21, 0x9C, 0x17, 0x21])  # $2115, $2116/7 = 0
        if cgaddr is not None:
            b += bytes([0x9C, 0x21, 0x21])  # STZ $2121
        b += bytes([0x9C, 0x00, 0x43, 0xA9, bbus, 0x8D, 0x01, 0x43,
                    0xA9, src & 0xFF, 0x8D, 0x02, 0x43, 0xA9, src >> 8, 0x8D, 0x03, 0x43, 0x9C, 0x04, 0x43,
                    0xA9, size & 0xFF, 0x8D, 0x05, 0x43, 0xA9, size >> 8, 0x8D, 0x06, 0x43,
                    0xA9, 0x01, 0x8D, 0x0B, 0x42])
        return b
    ang, scale = math.radians(23), 1.75
    a = round(math.cos(ang) * scale * 256)
    bm = round(math.sin(ang) * scale * 256)
    reset = bytes([
        0x78, 0x18, 0xFB,              # SEI; CLC; XCE
        0xA9, 0x8F, 0x8D, 0x00, 0x21,  # forced blank
        0xA9, 0x07, 0x8D, 0x05, 0x21,  # LDA #$07; STA $2105  Mode 7
        0xA9, 0x01, 0x8D, 0x2C, 0x21,  # LDA #$01; STA $212C  BG1 on the main screen
        0x9C, 0x1A, 0x21,              # STZ $211A           M7SEL: the plane repeats, no flip
    ]) + dma(0x18, 0x9000, 0x4000, vmain=0x00) \
       + dma(0x19, 0xD000, 0x0100, vmain=0x80) \
       + dma(0x22, 0xD100, 0x0020, cgaddr=0) \
       + w2(0x211B, a) + w2(0x211C, bm) + w2(0x211D, -bm) + w2(0x211E, a) \
       + w2(0x211F, 128) + w2(0x2120, 112) + w2(0x210D, 0) + w2(0x210E, 0) \
       + (bytes([
        0x9C, 0x10, 0x43,              # STZ $4310           HDMA channel 1: one register, direct
        0xA9, 0x05, 0x8D, 0x11, 0x43,  # LDA #$05; STA $4311 -> $2105
        0xA9, 0x00, 0x8D, 0x12, 0x43, 0xA9, 0xD2, 0x8D, 0x13, 0x43, 0x9C, 0x14, 0x43,  # table at $00:D200
        0xA9, 0x02, 0x8D, 0x0C, 0x42,  # LDA #$02; STA $420C HDMA on
    ]) if mode7split else b"") + (b"".join(bytes([
        0x9C, 0x00 | ch << 4, 0x43,        # STZ $43n0         HDMA channel n: one register, direct
        0xA9, reg, 0x8D, 0x01 | ch << 4, 0x43,  # -> $21xx
        0xA9, tab & 0xFF, 0x8D, 0x02 | ch << 4, 0x43, 0xA9, tab >> 8, 0x8D, 0x03 | ch << 4, 0x43,
        0x9C, 0x04 | ch << 4, 0x43,
    ]) for ch, reg, tab in ((1, 0x05, 0xD200), (2, 0x33, 0xD210), (3, 0x06, 0xD220))) + bytes([
        0xA9, 0x0E, 0x8D, 0x0C, 0x42,      # HDMA channels 1-3 on
    ]) if mode7mixed else b"") + bytes([
        0xA9, 0x0F, 0x8D, 0x00, 0x21,  # screen on
        0xA9, 0x81, 0x8D, 0x00, 0x42,  # NMI + auto joypad read
        0xCB, 0x80, 0xFD,              # loop: WAI; BRA loop
    ])
    # the map: 128 x 128 tiles, a pattern of the four characters; the characters: 64 pixels each
    rom[0x1000:0x5000] = bytes(((x // 2) + (y // 3) + ((x * y) >> 4)) & 3 for y in range(128) for x in range(128))
    chars = bytearray()
    chars += bytes([1] * 64)                                                        # a colour
    chars += bytes(2 + (((x + y) >> 1) & 1) for y in range(8) for x in range(8))     # stripes
    chars += bytes(4 + ((x ^ y) & 1) for y in range(8) for x in range(8))           # a one-pixel checker
    chars += bytes(6 + x for y in range(8) for x in range(8))                       # a ramp
    rom[0x5000:0x5100] = chars
    pal = [0x0000, 0x7FFF, 0x001F, 0x03E0, 0x7C00, 0x7FE0, 0x0010, 0x0110, 0x0210, 0x0310,
           0x4010, 0x4110, 0x4210, 0x4310, 0x1234, 0x5678]
    rom[0x5100:0x5120] = b"".join(struct.pack("<H", c) for c in pal)
    rom[0x5200:0x5207] = bytes([40, 0x01, 100, 0x07, 1, 0x01, 0])  # HDMA: 40 lines Mode 1, 100 Mode 7, then Mode 1
    if mode7mixed:
        rom[0x5200:0x5209] = bytes([127, 0x07, 33, 0x07, 20, 0x05, 1, 0x07, 0])  # $2105: Mode 7, Mode 5 on 160-179
        rom[0x5210:0x521D] = bytes([40, 0x00, 40, 0x08, 40, 0x01, 40, 0x00, 20, 0x01, 1, 0x00, 0])  # $2133
        rom[0x5220:0x5227] = bytes([120, 0x00, 40, 0x31, 1, 0x00, 0])  # $2106: mosaic 4 x 4 on BG1 for 120-159
if count:
    reset = bytes([
        0x78, 0x18, 0xFB,              # SEI; CLC; XCE
        0xA9, 0x0F, 0x8D, 0x00, 0x21,  # screen on
        0xA9, 0x81, 0x8D, 0x00, 0x42,  # NMI + auto joypad read (8-bit A)
        0xC2, 0x20,                    # REP #$20            16-bit A
        0x64, 0x20,                    # STZ $20
        0xE6, 0x20,                    # loop: INC $20
        0x80, 0xFC,                    # BRA loop
    ])
    nmi = bytes([
        0x48,                          # PHA (16-bit: the NMI came in the loop)
        0xE2, 0x20,                    # SEP #$20
        0xAD, 0x10, 0x42,              # LDA $4210           acknowledge NMI
        0xC2, 0x20,                    # REP #$20
        0xA5, 0x20,                    # LDA $20             this frame's count
        0x8F, 0x00, 0x00, 0x70,        # STA $700000         battery RAM bytes 0-1
        0x64, 0x20,                    # STZ $20
        0x68, 0x40,                    # PLA; RTI
    ])
if bigsram:
    reset = reset[:-8] + bytes([
        0xA9, 0x42, 0x8F, 0xFF, 0x7F, 0x77,  # LDA #$42; STA $777FFF
    ]) + reset[-8:]
reset_at = 0x0200 if mode7 else 0x0000  # Mode 7's set-up is longer: after the NMI handler
assert reset_at or len(reset) <= 0x100, len(reset)
rom[reset_at:reset_at + len(reset)] = reset
rom[0x0100:0x0100 + len(nmi)] = nmi

# header at $FFC0 (file offset 0x7FC0)
title = b"SNES9X PS5 TEST".ljust(21, b" ")
rom[0x7FC0:0x7FD5] = title
rom[0x7FD5] = 0x20          # LoROM, slow
rom[0x7FD6] = 0x02 if (sram or ra or count or bigsram) else 0x00  # ROM + RAM + battery, or ROM only
rom[0x7FD7] = 0x05          # 32 KiB
rom[0x7FD8] = 0x0F if bigsram else 0x01 if (sram or ra or count) else 0x00  # 2 KiB of battery RAM, or none
rom[0x7FD9] = 0x01 if region == "ntsc" else 0x02  # USA / Europe
rom[0x7FDA] = 0x00
rom[0x7FDB] = 0x00
# vectors: native NMI $FFEA, emulation RESET $FFFC
struct.pack_into("<H", rom, 0x7FEA, 0x8100)
struct.pack_into("<H", rom, 0x7FFA, 0x8100)
struct.pack_into("<H", rom, 0x7FFC, 0x8000 + reset_at)
# checksum
struct.pack_into("<HH", rom, 0x7FDC, 0xFFFF, 0x0000)
csum = sum(rom) & 0xFFFF
struct.pack_into("<HH", rom, 0x7FDC, csum ^ 0xFFFF, csum)

with open(out, "wb") as f:
    f.write(rom)
print(f"wrote {out} ({region})")
