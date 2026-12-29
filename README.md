![Snes9x for PS5](ps5/app/sce_sys/background-source.png)

# Snes9x PS5

**Inside the emulator, to access the main menu press L3 + R3.**

> **The title ID is now PPSA99922** (it was PPSA99009 up to 2.5, which ProsperoLichess uses too). From 2.6 on the app installs in `/data/homebrew/PPSA99922/`; our old version under `/data/homebrew/PPSA99009/` stays as a separate icon until you delete it (check that the folder is ours first), and your games, saves and settings are kept. Replace the old ELF in your autoload. See [New title ID](#new-title-id-ppsa99922).

Snes9x 1.63, the Super Nintendo emulator, running on a jailbroken PS5 as a **native home-screen app** with its
own icon and background. The PS5 layer follows the layout of PS5SX2 (the PCSX2 port):

- `ps5/coreorbis` holds `main-boot.cpp`, the `orbis-shims/` and `include-orbis/`;
- `ps5/frontend` holds the user interface and the 3D game shelf;
- `ps5/proto/native` builds and signs `eboot.bin`;
- `ps5/installer` is the installer and helper payload.

Everything outside `ps5/` is the original Snes9x source (up to the official repository's commit e466fef5 of
2026-12-13), unchanged, apart from this README (the original one is [README-Snes9x.md](README-Snes9x.md)); since 2.9, a
`.7z` case in the ROM loader (`memmap.cpp`, `memmap.h`: the archive is unpacked by the port, `ps5/frontend/fe_7z.cpp`);
since 2.10, the rest of a state's block longer than this build's skipped through a small buffer instead of allocated
(`snapshot.cpp`); since 2.11, whether a soft patch was applied, for RetroAchievements (`memmap.cpp`, `memmap.h`); and
since 2.13:
- what run-ahead needs from the core: MSU-1's files moved back instead of opened again on a quick load, no MSU-1 sample
  read in a frame run ahead (`msu1.cpp`, `msu1.h`), and where the sample buffers end (`apu/apu.cpp`, `apu/apu.h`);
- HD Mode 7, our own (`gfx.cpp`, `gfx.h`, `tile.cpp`, `tileimpl.h`, `tileimpl-n1x1.cpp`, `snes9x.h`);
- four fixes from [libretro's Snes9x](https://github.com/libretro/snes9x) (a header's sizes kept in range in
  `memmap.cpp`, the Super FX's RPIX flags in `fxinst.cpp`, the SA-1's code in its own RAM in `sa1.cpp`, DSP-4's output
  buffer in `dsp4.cpp`), and two more bounds checks in the official repository's new .bps checks (`memmap.cpp`).
  Each change is marked "Snes9x PS5" in the source.

> **Status (2.13):** 2.6 runs on the console: the app opens from its icon, the shelf, the controller, video and sound
> work, and games play. 2.10 was run on a PS5 before release: the shelf opened from its saved list (3,250 games on
> a USB drive), the exceptions check passed, the search worked, a game played, and the update check ran. 2.11 was
> run on a PS5 before release: the payload installed it, the app opened, the exceptions check passed, and the
> RetroAchievements login went through the helper to the real retroachievements.org (a wrong user name was refused
> with its message, the right one logged in). It builds with the ps5-payload-dev SDK and passes 702 host tests (699
> without a PS5 build to check; two, the sound-queue and the saved-list timings, depend on the test machine's load), which run the same
> code on Linux with the PS5 calls simulated, plus the network-share, search and other unit and loopback tests. If
> something fails, turn on Settings, Debug logs: the logs in `/data/snes9x/logs/` say where.

## How it works (the PS5SX2 model)

The PS5 gives the controller only to the app in front. Versions 1.0 to 1.5 ran Snes9x as a payload next to the
system UI, so the controller never worked. Since 1.6 Snes9x follows PS5SX2's model:

| Piece | What it is | In PS5SX2 |
|---|---|---|
| `eboot.bin` in `/data/homebrew/PPSA99922/` | **Snes9x itself**, a native app opened from its icon | PCSX2 (PPSA99203) |
| `sce_module/libc.prx` | the C runtime module every native app carries | the same file, byte for byte |
| `Snes9xPS5.elf` (payload) | the **installer**: installs or updates the app, then stays running as the **helper** | PS5SX2Installer.elf + PS5SX2Helper.elf |

When it opens, the app asks the helper to let it out of its sandbox; without that an app sees neither `/data`
nor USB drives. The request is the one PS5SX2 makes:

- **Who is asked, in order:** the Snes9x helper (127.0.0.1:9090 since it downloads borders; 2.6's used 9089; 2.3's used 9083; older helpers used 9075 up to 2.1 and 9080 in
  2.2, and are left alone), then etaHEN (9028) and the daemon on port 9069.
- **If nobody answers:** the app carries a copy of the helper (`Snes9xPS5-helper.elf`), sends it to the ELF
  loader (127.0.0.1:9021) and asks again. So the icon keeps working after a reboot, as long as the ELF loader
  runs.
- **What the helper allows:** only title PPSA99922. It gives the process the system's root folder and uid 0, as
  elfldr does for payloads. No other app is touched.

Snes9x only uses `/data/snes9x/`, `/data/homebrew/PPSA99922/` and its own `/user/appmeta/PPSA99922/`. Nothing is
written to PS5SX2's folders (`/data/PCSX2`, `/data/homebrew/PPSA99203`).

## Versions

Every release carries its version in the file name: `Snes9xPS5-v2.13.elf` and `snes9x-ps5-v2.13-src.zip`
(`make dist`). When updating, replace the old ELF with the new one in your autoload or Payload Manager. In this
README, "`Snes9xPS5.elf`" always means the current release's ELF.

**2.13:** the best of bsnes and jgenesis, written for Snes9x PS5 (bsnes's code is GPL and isn't copied), and more:
- **Works on PS5 firmware 1.00 to 14.42** (1.00-1.14, 2.00-2.70, 3.00-3.21, 4.00-4.51, 5.00-5.50, 6.00-6.50,
  7.00-7.61, 8.00-8.60, 9.00-9.60, 10.00-10.60, 11.00-11.60, 12.00-12.70, 13.00-13.60, 14.00, 14.10, 14.20, 14.22,
  14.23, 14.40 and 14.42). The payload (installer and helper) is built with the payload SDK's newest start-up code;
  up to 2.12 it didn't start on 14.20 and later.
- **Fast forward is off by default** ([#5](https://github.com/MisterTemaki/snes9xPS5/issues/5): a trigger touched by
  accident sped the game up). Turn it on in Settings, Fast forward: **Hold R2** (as before) or **Toggle R2** (a press
  turns it on, the next one off). See [Fast forward and CPU overclock](#fast-forward-and-cpu-overclock).
- **HD Mode 7** (Settings, HD Mode 7: Off or 2x): the Mode 7 games' turning and zooming plane (F-Zero, Super Mario
  Kart, Pilotwings, the maps of many RPGs) drawn at twice the width and height. Our own, on Snes9x's renderer: each
  screen pixel is four points of the plane instead of one; the other layers and the sprites are as they were. See
  [Picture and sound](#picture-and-sound).
- **CPU overclock** (Settings, CPU overclock: Off, +25%, +50%, +100%, +200%), from the official repository's new
  overclock (2026-12-07): extra lines in every frame in which only the SNES CPU runs, so a game that slows down because
  its CPU has too much to do slows down less, with the sound and the other chips at their own speed.
- **Run-ahead** (Settings, Run-ahead: Off, 1 to 4 frames), as bsnes and RetroArch do it: a game that answers a button
  a frame or two late shows the answer at once. See [Run-ahead and rewind](#run-ahead-and-rewind).
- **Rewind** (Settings, Rewind; hold **L2 + Triangle** in the game), as bsnes has it: back a frame for every frame
  shown, up to a minute or more.
- **4:3 integer height** (Settings, Aspect ratio), jgenesis's per-axis scaling: the height a whole multiple of the
  game's lines (4x: 896), the width 4:3 of it (1194), so every line is as tall as the next and scanlines are even.
- The Snes9x core up to the official repository's latest changes (2026-12-04): its FastROM / MEMSEL fix (CPU and
  PPU) and its check of a state's screenshot size.
- On-screen messages in the translated languages show their accented letters as plain ones (Snes9x's on-screen font
  has none: "não" came out as other characters).
- **Netplay:** the Netplay screen shows this console's internet address, the one the others enter to join over the
  internet (asked of a public service when the screen opens). See [Netplay](#netplay), "Over the internet".
- MSU-1: a state saved while a track is picked but not playing opens that track again when it is loaded, so the game's
  next play command plays it (it stayed closed and silent); a quick load (run-ahead's, netplay's) leaves the same file
  open as a load from a slot. Track 0, picked first after a reset, starts after its file's 8-byte header (the header
  played as sound).
- The Snes9x core up to the official repository's latest changes (2026-12-13): the overclock above and a .bps patch
  that would read or write outside its buffers is refused (two more such cases than the official check catches: a
  length that runs on into the patch's checksums, and a copy from before the ROM's start).
- From [libretro's Snes9x](https://github.com/libretro/snes9x): a ROM header that claims more battery RAM than the
  512 KB buffer can't make the game write past it (it is held to 512 KB); the Super FX's RPIX instruction sets the
  sign and zero flags; an SA-1 game running code from its own RAM reads it from the right bank; DSP-4 (Top Gear 3000)
  can't write past its output buffer. The rest of libretro's 2026 changes (its older, faster chips and renderer from
  Snes9x 2010, no netplay) are not taken: a PS5 doesn't need the speed.
**2.12:** **Netplay**: up to four players on up to four PS5 consoles, as RetroArch's netplay does it: one console
hosts, the others join it by IP address and port, and rollback keeps the game from waiting on the network. It is on
the pause menu's new **Netplay** screen. It works only between Snes9x PS5 consoles: see [Netplay](#netplay).
The app's start-up, memory allocation, network name lookups and C locale functions are now our own (`ps5/mitrt/`,
MIT), so no GPL code is linked into the app.

**2.11:** **RetroAchievements** ([retroachievements.org](https://retroachievements.org)), with RetroAchievements' own
client library, rcheevos 12.5.0: log in from Settings, RetroAchievements; games are recognised by their ROM, and
achievements unlock as you play, with small notifications over the game, leaderboards, rich presence and an
Achievements list in the pause menu. Hardcore mode is on by default (no loading of states, no cheats). Without an account
nothing changes and nothing is sent. **Send the 2.11 payload once** (`Snes9xPS5-v2.11.elf`): the helper makes the
requests, and a 2.10 helper doesn't know them. See [RetroAchievements](#retroachievements), and its note on hardcore
mode.

**2.10:** **Search by name on the shelf**: **Circle** opens the on-screen keyboard; type part of a game's name and the
shelf shows only the games that match (capitals and accents don't matter: `pokemon` finds *Pokémon*; the file name
counts too). See [Search](#search-by-name). **The shelf opens at once:** it no longer shows "Looking for games..."
at every start and after every game. It opens from the list it saved last time and looks at the folders in the
background, updating itself quietly if something changed; back from a game it doesn't scan at all (see
[The game shelf](#the-game-shelf-and-covers)). With it, the fixes of a full code audit:
- **C++ exceptions:** the app's C++ runtime was split between its own copy and the console's (the mix that made Stella
  PS5 1.0 crash at its first exception); it is now entirely the app's own. When memory runs out while a ROM is loaded or
  a state is saved or loaded, that load or save fails with a message and the game goes on; anywhere else the app still
  stops, and the crash log (`boot.log`, debug logs on) says where. A damaged state file can no longer make the app ask
  for gigabytes. A check at every build refuses an app that would need a module a title can't load.
- **Updates with ShadowMountPlus:** when ShadowMountPlus runs the app from another folder (a USB or extended drive, or
  another folder it scans), an update (from Settings, Updates, or a new payload) now goes into that folder, through
  ShadowMountPlus's mount; up to 2.9 it went into `/data/homebrew/PPSA99922`, so the copy the console runs stayed old.
  An app inside an image ShadowMountPlus mounted is never written: Settings, Updates says to update the image (in the
  interface's language). Without ShadowMountPlus, or with a mount the app can't read, updates go to
  `/data/homebrew/PPSA99922` as before.
- The helper's HTTPS: a malformed answer can't make it read past its limit, and a redirect from HTTPS to plain HTTP is
  not followed. A rebuild with a new version number now rebuilds what carries it. The crash report catches SIGSYS and
  is written whole; with the debug logs on, each step of a game's start is logged.

**2.9:** **7-Zip archives (`.7z`)**, asked for by CroCop86: a `.7z` holding a ROM is a game, as a `.zip` is, on the
console's drive, USB drives and network shares. It is named by the CRC the archive stores (so it gets its No-Intro
name, cover, border and cheats as the same ROM in a zip does) and unpacked into memory when it starts. Encrypted
archives, CD images and very big solid archives are refused with a message saying why: see
[7-Zip archives](#7-zip-archives-7z). Network shares: a read error is no longer remembered as a broken ROM (the
game is named at the next visit), Settings pauses the background naming while it is open, and the covers no longer
reload every minute while games on a share are being named.

**2.8:** **Smooth picture** (Settings, and the pause menu: "Smooth picture (shader Off)"; `smooth=1` in the settings
file), asked for in [#4](https://github.com/MisterTemaki/snes9xPS5/issues/4): with the shader Off, the picture is
scaled with bilinear filtering instead of sharp pixels, as in FBNeo, Genesis Plus GX and FCEUmm PS5. It applies when
the picture isn't a whole multiple of the game's (4:3, 8:7, 16:9); Integer scale stays sharp. It works with the
Scanlines option and inside borders.

**2.7:** **Games on network shares (SMB and NFS)**, **shelf tabs** (Internal, USB, Network), **borders around the
picture** (per game, from The Bezel Project, or a built-in frame), **covers for more games** (fan translations and
renamed ROMs, an online database for games libretro-thumbnails lacks) and **cheats that reload when their file
changes**, by [thatboialex](https://github.com/thatboialex) ([#3](https://github.com/MisterTemaki/snes9xPS5/pull/3)).
With them: libsmb2 and libnfs taken to their newest upstream code (fixes for memory bugs a malicious server could
trigger, among them CVE-2025-57632 and CVE-2026-110712), the new screens in the five languages, and the interface
languages of 2.6.1.

**2.6.1:** **Interface languages**: English (the default), Spanish, Portuguese (Brazil), French and German
(Settings, Language). The **debug logs are off by default** (Settings, Debug logs turns them on).

**2.6:** **Cheats, controller shortcuts and better covers**, by
[thatboialex](https://github.com/thatboialex) ([#1](https://github.com/MisterTemaki/snes9xPS5/pull/1)): a cheat
manager in the pause menu, RetroArch `.cht` files imported (see [Cheats](#cheats)), shortcuts you choose for the
pause menu, the cheats and the game list, "Repair missing covers", and covers found for translated and bootleg ROMs
(the shelf matches their names against libretro-thumbnails' lists). (Those were "2.4/2.5" on the main branch, never
released.) A big library no longer holds "Looking for games..." for long: the screen counts the games
found, then shows a bar while each one is identified, and the name matching for unknown ROMs is about 50 times
faster (1500 unknown ROMs: 10 s on the PC before, 0.2 s now). And **a new title ID: PPSA99922** (it was PPSA99009, which another app in the homebrew catalog uses; see
[New title ID](#new-title-id-ppsa99922)). This fixes the missing home-screen icon when ProsperoLichess is
installed too ([#2](https://github.com/MisterTemaki/snes9xPS5/issues/2)). Nothing under the old ID is touched (it may be
another app's): an earlier version of ours stays as its own icon until you delete it. Games, saves and settings are shared. The helper listens on port 9089.
**Updates from the app** (Settings, Updates), as Porpoise does: see [Updates](#updates). The ELF is 18 MB
instead of 26 MB (the pic0/pic1 backgrounds, the same picture, are built in once).

**2.3:** **The helper downloads the covers with its own HTTPS.** In 2.2 the helper got nothing: the console's own
HTTPS (libSceSsl) fails outside the app's sandbox, and every cover failed in a few milliseconds while the counter
went down. The helper now has its own HTTPS, as Genesis Plus GX PS5 1.6 does: Mbed TLS, with Mozilla's list of
certificate authorities, the server's certificate checked as a browser does. It also keeps one connection for
all its downloads. After updating, send `Snes9xPS5-v2.3.elf` once (or let the app start its helper itself):
2.2's helper keeps running until the console restarts, but 2.3 uses its own (port 9083).

**2.2:** **Covers download in the background.** 2.1 downloaded them before the app opened (up to 30 s with the
launch screen up) and restarted itself for new ones. Now the helper downloads them while you use the app: it
starts at once, the covers around the selection come first, and each one appears on the shelf as it lands
("Downloading covers in the background... N left"). After updating, send `Snes9xPS5-v2.2.elf` once (or let the
app start its helper itself): 2.1's helper keeps running until the console restarts, but 2.2 uses its own
(port 9080).

**2.1:** CRT shaders (CRT Easymode style by default; see [CRT shaders](#crt-shaders)) and ScaleFX + rAA + AA style; MSU-1 documented and
tested (see [MSU-1](#msu-1-cd-quality-music-in-snes-games)); a setting to turn the debug logs off; the fixes of a full code audit (helper, crash-safe saves and states, covers,
library, 720p). **2.0:** Snes9x as a native
home-screen app.

## New title ID (PPSA99922)

Up to 2.5, Snes9x PS5 used the title ID PPSA99009. The homebrew catalog
([homebrew.page](https://homebrew.page/app/PPSA99009/)) lists that ID for another app, and two apps with one title ID
can't be on the console together: the second one's folder and home-screen icon take the first one's place. So
from 2.6 on the app is **PPSA99922**, an ID no listed app uses, and it installs in `/data/homebrew/PPSA99922/`.

**Nothing under the old ID is touched:** `/data/homebrew/PPSA99009/` may just as well be the other app's, so the
installer never renames, removes or unregisters it. When our own earlier version is still there (its
`param.json` carries Snes9x PS5's content ID), the notification says so: it is a separate icon, the old version. To
remove it, delete the folder `/data/homebrew/PPSA99009/` (over FTP, for example), then select the old icon on the home
screen, press **OPTIONS** and choose **Delete** (deleting only the icon isn't enough: ShadowMountPlus finds the folder
again and puts the icon back).

Games, saves, states, covers and settings live in `/data/snes9x/`, which doesn't depend on the title ID: the new
version finds everything where it was. The helper listens on a new port, because the helpers of 2.5 and older
only let PPSA99009 out.

**Replace the old ELF in your autoload** with the new ELF, or the old version keeps
being installed beside the new one.

**Sending a new build updates the app in place.** Every build carries the same title ID (PPSA99922), content ID and
folder, so the installer only rewrites the files that changed (in practice `eboot.bin`); `param.json` is not touched, so
the home screen has nothing new to register. A second Snes9x icon means a second folder under `/data/homebrew/`
whose `param.json` is ours (an old version under another title ID, a copy of the folder, or an old ELF in your
autoload that installs it again). The installer lists every such folder in its notification and in
`/data/snes9x/logs/installer.log`; it never removes them itself.

## Updates

From 2.6 on, the app updates itself from this repository's GitHub releases, as
[Porpoise](https://github.com/elripalda/Porpoise-Dolphin-Emulator-for-PS5) does:

- **Settings, Updates** shows the version you have and what to do: *Check now*, *Install 2.5 (23 MB)*,
  the download and install progress, then *Installed: restart* (Cross opens the new version).
- Once a day, when the app starts, it checks by itself; when a newer version is out, a notification says so.
  Nothing is installed without you choosing *Install*.
- The helper does the work (the app's own HTTPS doesn't work once it is out of its sandbox), with its own HTTPS
  (Mbed TLS, certificates checked). It asks `api.github.com/repos/MisterTemaki/snes9xPS5/releases/latest` for
  the newest release and takes its asset `Snes9xPS5-v<version>-PPSA99922.zip`.
- The zip is checked before anything is written: its size and SHA-256 against what GitHub gives, then every file
  against the zip's own list (`PPSA99922/manifest.sha256`). Each file is written beside the old one, then all are
  put in place with `eboot.bin` last; files the new version no longer has are removed, and the home screen's
  copy of the art is refreshed. If anything fails before that, nothing has changed.
- Only the app's folder changes: `/data/homebrew/PPSA99922/`, or, since 2.10, the folder ShadowMountPlus runs the app
  from (a USB or extended drive's `homebrew` folder, say), written through its mount. An app inside an image
  ShadowMountPlus mounted (`.ffpkg`, `.exfat`...) can't be updated this way: the screen says so, and nothing is
  downloaded. Games, saves and settings aren't touched.
- **Your autoload:** the app updated this way is newer than the ELF in your autoload. The older ELF sees that and
  leaves the app alone (its notification says so), and its helper still serves the newer app. Put the new ELF in
  your autoload when you can: a new version may come with a new helper.

For a release, `make dist` builds the zip (`build/dist/Snes9xPS5-v<version>-PPSA99922.zip`, the app
folder stored without compression, with its manifest). Attach it to the GitHub release, tagged `v<version>`,
next to the ELF. The same zip is what the homebrew catalog lists.

## Language

The interface is in English by default. Settings -> **Language** (Left / Right) switches every menu, message and
notification of the app to Spanish (Español), Portuguese (Brazil) (Português (Brasil)), French (Français) or German
(Deutsch); the choice is `language=0..4` in `snes9x-ps5.ini`. Game names, file names and the logs stay as they are.

## Requirements

- A jailbroken PS5 with **kstuff** (or kstuff-lite) and an **ELF loader** on port 9021: elfldr, etaHEN, or the
  one PS5 Payload Manager uses. Firmware **1.00 to 14.42** (since 2.13; see [Versions](#versions) for the list).
- **ShadowMountPlus**, so the icon appears on the home screen (the same one PS5SX2 uses).
- Your own games (SNES ROMs). No games are included.

## Install and play

1. **Send `Snes9xPS5.elf`** with PS5 Payload Manager, or from a PC on the same network:
   ```sh
   nc -q0 PS5_IP 9021 < Snes9xPS5-v2.13.elf
   ```
   It installs the app in `/data/homebrew/PPSA99922/` (`eboot.bin`, `sce_module/libc.prx`, `param.json`, the
   icon and the backgrounds), shows **"Snes9x PS5 2.13 installed. Open it from the Snes9x PS5 icon on the home
   screen."** and stays running as the helper.
2. **Open the Snes9x PS5 icon.** The game shelf appears and the controller works.
3. **Copy your ROMs** (`.sfc .smc .swc .fig .bs .st .zip .7z .gz`) to `/data/snes9x/roms`, over FTP for example, or
   to a `snes9x/roms` folder on a USB drive. Subfolders work.

Tip: put `Snes9xPS5.elf` in your autoload, as PS5SX2 recommends for its payloads.

**Updating:** send the new `Snes9xPS5.elf` once. It compares every app file with the copy it carries and rewrites
only what changed; each file is written to a temporary file and then renamed, `eboot.bin` last. The notification
says "Snes9x PS5 updated to 2.1". A deleted or damaged icon is put back the same way. A second copy sent while
the helper is already running only installs and exits.

**If "Snes9x PS5 has no access to /data" appears:** no helper answered and the ELF loader wasn't running. Send
`Snes9xPS5.elf` and open the icon again.

| Folder | Contents |
|---|---|
| `/data/snes9x/roms` | your games |
| `/data/snes9x/saves` | battery saves (`.srm`), written 3 s after the game saves and on exit; each write goes to a `.part` file that replaces the old save only once it is complete and on disk, so a power cut or a full disk never leaves a broken save |
| `/data/snes9x/states` | save states (`.000` to `.009`), written the same way: a failed save leaves the slot's old state |
| `/data/snes9x/cheats` | cheats (`.cht`, Snes9x format), loaded with the game |
| `/data/snes9x/patches` | IPS/UPS/BPS patches named after the ROM |
| `/data/snes9x/bios` | `BS-X.bin`, `STBIOS.bin` (Satellaview, Sufami Turbo) |
| `/data/snes9x/covers` | downloaded covers and your own |
| `/data/snes9x/borders` | borders around the picture (optional, see Borders) |
| `/data/snes9x/logs` | `boot.log` (the app), `installer.log` (installer/helper), `helper.log` (the helper the app starts), and the previous session's `.prev.log` files |
| `/data/snes9x/snes9x-ps5.ini` | the menu settings |
| `/data/snes9x/retroachievements` | `login.txt`: your RetroAchievements login (the server's token, never your password; the owner's only); `badges/`: the achievement pictures already seen |
| `/data/snes9x/snes9x.conf` | optional: Snes9x's own configuration file, for advanced options |

### The home-screen app

```
/data/homebrew/PPSA99922/
  eboot.bin              Snes9x (a native app, signed as PS5SX2's is), with the helper inside
  sce_module/libc.prx    the native app's C runtime (the same as PS5SX2's and ps5-native-app-boilerplate's)
  sce_sys/param.json     title "Snes9x PS5", ID PPSA99922
  sce_sys/icon0.png      the icon (512x512; ps5/app/sce_sys/icon0.png in the source)
  sce_sys/pic0.dds       the home-screen background while the icon is selected (3840x2160, BC7)
  sce_sys/pic1.dds       the launch background (the same image)
```

To change the icon, replace `ps5/app/sce_sys/icon0.png` (512x512 PNG) and rebuild. The background comes from
`ps5/app/sce_sys/background-source.png`, converted to `pic0.dds`/`pic1.dds` with ps5-native-app-boilerplate's
`tools/prepare-assets.sh --background`. For another title ID: `make ps5 TITLE_ID=XXXX00000`.

**Home-screen art:** ShadowMountPlus copies the art in `sce_sys` (icon, backgrounds, `param.json`) to
`/user/appmeta/PPSA99922/` only when it first registers the title, and the system keeps the art it saw at that
moment. The installer keeps that folder current on every update, but if the title was registered before the art
changed, register it again once:

1. On the home screen, select **Snes9x PS5**, press **OPTIONS** and choose **Delete** (your games, saves, states
   and covers live in `/data/snes9x/` and are not removed).
2. Send `Snes9xPS5.elf` again; it reinstalls the app folder if it is gone.
3. Wait for ShadowMountPlus to register the title; the icon comes back with the new art.

## The game shelf and covers

The start screen is a 3D shelf of game covers, like PS5SX2's. In the top-left corner, under the wordmark, is the
author's line with the GitHub mark: **github.com/MisterTemaki** (PS5SX2 shows its author's handles there).

- the selected cover sits in the middle, with a glow in the cover's own colour over the game's blurred art;
- the others are tilted on both sides, in perspective, reflected on the floor;
- the shelf slides when you change games.

- **All your games, in tabs:** the shelf gathers the ROMs in `/data/snes9x/roms` and on USB drives
  (`snes9x/roms`), subfolders included, sorted by game name. A bar at the top keeps them apart, as PSFlycast's
  library does: **Internal** (the console's drive), **USB** (only while a game is on a USB drive) and **Network**
  (games on a share). **L1 / R1** go round the tabs; each tab keeps its place, and the shelf opens on the tab
  you used last.
- **Opening at once (2.10):** after each scan the app saves the game list in `/data/snes9x/library.bin`.
  - **First start** (or no saved list, or a saved list that is damaged or from another format version): the shelf
    scans the folders as before, with "Looking for games..." and its progress, and then saves the list.
  - **Later starts:** the shelf appears at once from the saved list (the games of a USB or extended drive that isn't
    plugged in are left out) while the folders are checked in the background, with nothing on the screen (if the
    console refuses the app a second thread, that check runs before the shelf, with "Looking for games..."). If
    games were added, removed or renamed, the shelf updates quietly: the tab, the search and the selected game stay
    (if that game is gone, its neighbour is selected).
  - **Back from a game:** the shelf comes back as it was, with no scan. The folders are checked again, in the
    background, only when:
    - a USB or extended drive was plugged in or removed, or a network share connected or dropped, during the game
      (an unplugged drive's games leave the shelf at once);
    - the check of the start had not finished when the game started (it is stopped for the game, and runs again);
    - the game you picked turned out to be missing;
    - games on a share were named by their CRC in the background meanwhile (their names come with the check).
  - A game deleted since the last start may still be on the shelf for a moment: picking it says "The file is no
    longer there." and returns to the shelf, which then drops it.
  - **Covers of new games** found by the background check: the Snes9x helper downloads them in the background as
    usual. With another jailbreak daemon (the prefetch way, below) they are fetched at the next start: the app never
    restarts itself while you are on the shelf.
- **Official names:** SNES ROMs have no serial. A game is identified by its file name or, when that doesn't
  match, by the ROM's CRC32, looked up in a No-Intro table of 4268 games built into the app.
  - The CRC is taken without a copier header; for a `.zip` or a `.7z`, the CRC stored in the archive is used.
  - Loose names (`super mario world.smc`) are recognised too.
  - CRCs are cached in `covers/crc-cache.txt`, so each ROM is read once.
  - **Fan translations and renamed ROMs** (`Super Robot Wars 4 (English).sfc`) find the cover of the game they come
    from, whatever the file is called. Three clues are used: the ROM's CRC32 in a second table of fan-translation dumps
    built into the app (`data/snes-extra-crc.tsv`); the words of the file name (tags, `v1.1`, roman numerals,
    `Dai-4-ji`, `Wars`/`Taisen` and romanisation spellings are smoothed out; a different number or an ambiguous
    result never matches); and, last, the title inside the ROM itself. Your file name is what the shelf shows; only
    the cover comes from the original game.
  - **Games libretro-thumbnails has no cover for** (pirate carts, hacks, homebrew, and games only some databases list,
    such as `Aladdin 2000`, `Pokemon Stadium` or `King of Fighters 2000`) get the cover an online database has: a
    table built into the app (`data/snes-db-art.tsv`, 411 games) names them by CRC32 and by name, and the helper
    downloads the image from [hasheous.org](https://hasheous.org) or from TheGamesDB's image server, after
    libretro-thumbnails had none. No checksum or file name of yours is sent to those two: only the image address
    from the table is fetched. A game no database lists (there is no SNES `Street Fighter III`) still gets a title card; put
    `<ROM file name>.png` or `.jpg` in `/data/snes9x/covers` for those.
- **Automatic covers, in the background:** covers come from
  [libretro-thumbnails](https://github.com/libretro-thumbnails/Nintendo_-_Super_Nintendo_Entertainment_System)
  (`Named_Boxarts`) over HTTPS.
  - The console's own HTTPS (`libSceHttp2`/`libSceSsl`) only works inside the app's sandbox, and the app can't
    see `/data` until it is out of it. So the **helper** downloads the covers, while you use the app, with HTTPS of
    its own (since 2.3): Mbed TLS, the server's certificate checked against Mozilla's list of certificate
    authorities, one connection kept for all the downloads.
    The app opens at once and lists the missing covers in `/data/snes9x/covers/wanted.txt`, and the ones around
    the selection in `covers/priority.txt` (fetched first); the helper downloads them one by one, and each cover
    replaces its card on the shelf as it lands. The top right corner shows "Downloading covers in the
    background... N left". The helper keeps going while the app is closed.
  - With another jailbreak daemon instead of the Snes9x helper (etaHEN, 9069), 2.1's way still works: a prefetch
    before the app asks for `/data` (30 s), and a restart when new games need covers.
  - Covers are kept in `/data/snes9x/covers/` and never downloaded twice. A cover the server doesn't have is
    marked (`.missing`) and only looked for again after 30 days; **Square** forces a new try.
  - Without a network nothing is tried and the shelf works the same.
- **Your own covers:** a `.png` or `.jpg` named after the ROM file, in `/data/snes9x/covers/` or next to the ROM,
  takes priority over downloads.
- **No cover:** the game gets a card with its title.
- **Turning downloads off:** Settings, "Download covers".

### Downloading all the covers yourself

Covers to download by hand (a zip with every cover of the system) -- **Snes9x PS5: copy them to
`/data/snes9x/covers/`**:

- **SNES, all at once (zip):** https://github.com/libretro-thumbnails/Nintendo_-_Super_Nintendo_Entertainment_System/archive/refs/heads/master.zip
- **SNES, one by one:** the covers can also be downloaded by hand from
  https://github.com/libretro-thumbnails/Nintendo_-_Super_Nintendo_Entertainment_System/tree/master/Named_Boxarts
  (open a cover, then "Download raw file").

How to use it:

1. Unzip it on the PC.
2. Copy only the `.png` files inside its **`Named_Boxarts`** folder to the covers folder (over FTP, for example).
   The zip also has title screens and in-game shots: they are not used. It is large: copying only the covers of
   your games saves space.
3. The names are already right (for example `Super Mario World (USA).png`): don't rename them. Open the app:
   games recognised by name or CRC pick their cover up at once, and nothing is downloaded for them.

Notes:

- The files keep their official names (`Super Mario World (USA).png`); the app looks for exactly that name, with
  the characters `` & * / : ` < > ? \ | " `` replaced by `_` as in the repository. `boot.log` lists the name it
  found for each game (`[games] ... -> "<name>"`).
- A few `.png` files in the repository are git links: a small text file holding the name of another cover. In the
  zip they may come out as text, not images; copy the cover they name under that file's name instead.
- One cover: `https://raw.githubusercontent.com/libretro-thumbnails/Nintendo_-_Super_Nintendo_Entertainment_System/master/Named_Boxarts/<name>.png`
  (spaces as `%20`).
- A cover named after the ROM file (`covers/Mario.png` for `roms/Mario.sfc`) is used before any other, for games
  the app doesn't recognise or to use another picture.

**How it is drawn:** PS5SX2 draws its shelf on the GPU with the Vulkan driver of a private ps5vk fork. Without
that driver Snes9x PS5 draws the shelf on the CPU, still in real 3D perspective:

- each cover is a quad turned about the vertical axis, drawn column by column;
- bilinear filtering, three mipmap levels and anti-aliased edges;
- the work is split across several cores.

On the test PC a frame takes about 15 ms on 2 cores.

## Controls

**On the shelf**

| Button | Does |
|---|---|
| Left / Right (D-pad or stick) | change game (hold to speed up) |
| L1 / R1 | previous / next tab (Internal, USB, Network) |
| L2 / R2 | skip 10 games |
| Cross | play |
| Circle | search by name (see [Search](#search-by-name)) |
| Triangle | settings |
| Square | download this game's cover again (the cover it has stays until the new one has arrived); on the Network tab: scan the shares again |
| R3 | look again for the covers that are missing (box art, then title screens) |
| OPTIONS | quit Snes9x (asks first) |

### Search by name

**Circle** on the shelf opens the on-screen keyboard (D-pad and Cross type; Square deletes, Triangle is a space, L2 is
Shift, R2 the symbols page; **OPTIONS** is Done, **Circle** cancels). Type part of a game's name; the line under the
field says how many games match as you type. Done shows only those games on the shelf, with **Search: mario (3)**
under the selected game.

- A game matches when the text is part of the name the shelf shows or of its file name. Capitals and accents don't
  matter (`pokemon` finds *Pokémon*, `zelda3` finds a `zelda3.smc` the shelf calls *The Legend of Zelda*).
- **Circle** again opens the keyboard with the text: change it, or delete it all and press Done to see every game.
  Cancel leaves the shelf as it was.
- When nothing matches, the shelf says so and how to get the games back.
- The search applies to the open tab and stays when you change tabs, play a game and come back; it is forgotten when
  the app closes.

**In a game** (buttons by position, as on the SNES pad)

| PS5 | SNES |
|---|---|
| Cross / Circle / Square / Triangle | B / A / Y / X |
| L1 / R1 | L / R |
| OPTIONS | Start |
| touchpad click | Select |
| D-pad or left stick | D-pad |

| Combination | Does |
|---|---|
| L3 + R3 | pause menu (save/load state, slot, cheat manager, controller shortcuts, [Netplay](#netplay), Achievements and Hardcore mode with a RetroAchievements account, the settings, reset, back to the list, quit) |
| L2 + R3 | cheat manager |
| touchpad + OPTIONS | back to the game list |
| L2 + Up / Down | save / load the state in the current slot |
| L2 + Left / Right | change slot (0–9) |
| R2 | fast forward, when Settings, Fast forward is on (off by default since 2.13): hold, or press to turn on and off |
| hold L2 + Triangle | rewind, when Settings, Rewind is on (2.13) |

The pause menu, cheat manager, game list and rewind combinations above are the defaults: Settings (or the pause menu),
**Controller shortcuts**, sets each one to another combination (L2 + R3, R2 + L3, touchpad + OPTIONS, L1 + R1 + L3,
L2 / R2 / OPTIONS / touchpad + Triangle, R3 + OPTIONS); two can't share one.

Up to 4 controllers: players 2 to 4 are the other signed-in users. With 3 or 4 controllers the multitap is turned
on in port 2. The light bar shows the player (blue, red, green, pink).

## Run-ahead and rewind

**Run-ahead** (Settings or the pause menu, Run-ahead: Off, 1, 2, 3 or 4 frames; `run_ahead=` in `snes9x-ps5.ini`).
Most games answer a button a frame or two after it is pressed, on top of the TV's own delay. With run-ahead the app runs
the frame the game is on (heard, not shown), keeps its state, runs the next frames with the same buttons (not heard),
shows the last one and puts the state back: what you see is the game a few frames ahead, so the answer shows at once.
Set it to the game's own delay (1 or 2 for most games): more frames than the game needs makes it look as if the game
guesses. The frames run ahead are thrown away: the sound is the one of the frame the game is on (the same sample for
sample as without run-ahead, MSU-1 tracks included), the battery save is written from that frame, RetroAchievements
looks only at it, and a state you save is the game's. It is off:
- during netplay (every console runs the same frames; the row says *Off during netplay*) and while fast forwarding;
- for a game whose state doesn't come back exactly (checked when the game starts), a game whose MSU-1 files are in a
  `.msu1` pack (going back in a zip means reading it again from its start), and a Satellaview game (its broadcasts
  aren't part of its state), with a message;
- for a game too slow for it: 90 of 120 frames in a row taking more than 3/4 of a frame for the emulation and the state
  kept and put back (the shader and the wait for the screen aside), or 5 frames in a row taking more than six frames'
  time. A Super FX game with a high clock and 4 frames, say. A message says so.

In the last two cases it stays off until the game is opened again (the row says *Off for this game*); fewer frames may
then be fine for that game.

**Rewind** (Settings or the pause menu, Rewind: Off or On; `rewind=1`). While it is on, the game's state is kept before
every frame (each as the bytes that changed from the frame after it, up to 64 MB: a minute or more of most games, and at
most 36,000 frames, ten minutes at 60 frames a second). Hold **L2 + Triangle** (or the combination set in Controller shortcuts) in the game: it goes back a
frame for every frame shown, without sound; let go and the game goes on from there. It is off in RetroAchievements'
hardcore mode (RetroAchievements forbids it), during netplay, and for a game whose MSU-1 files are in a `.msu1` pack or
a Satellaview game (as run-ahead); what was kept is let go when you turn it off, when a netplay session starts and when
another game is opened. With RetroAchievements (hardcore off), the frames shown going back don't count, and the
achievements' progress starts over from where you let go.

## Fast forward and CPU overclock

**Fast forward** (Settings or the pause menu, Fast forward: Off, Hold R2, Toggle R2; `fast_forward=` 0, 1 or 2 in
`snes9x-ps5.ini`). Off by default since 2.13, so a trigger touched by accident does nothing. **Hold R2**: the game runs
as fast as it can while R2 is held, without sound, one frame in four shown (as up to 2.12). **Toggle R2**: a press of R2
turns it on ("Fast forward: on" on the screen) and the next press turns it off; R2 pressed as part of a controller
shortcut set to a combination with it (R2 + L3, R2 + Triangle) doesn't. It is off during netplay.

**CPU overclock** (Settings or the pause menu, CPU overclock: Off, +25%, +50%, +100%, +200%; `cpu_overclock=`). It adds
lines to every frame (+100%: 262 more to an NTSC frame's 262, 312 to a PAL one's) in which only the SNES CPU runs: no
sound, no Super FX or SA-1, no picture. A game that slows down because its CPU has too much to do gets that much more
time per frame; the music, the other chips and the frame rate stay as they are. It is the official Snes9x's new
overclock (by scanlines, 2026-12-07), which upsets far fewer games than its older one that made the CPU's cycles shorter
(that one isn't in Snes9x PS5). A game that counts on its CPU's speed (a busy loop timed against the picture) may run
wrong with it: turn it off for that game. During netplay
the host's applies on every console. RetroAchievements allows it.

## Cheats

The **cheat manager** (L2 + R3 in a game, or the pause menu) lists the game's cheats; Cross turns one on or off,
and the choice is kept.

- Put the cheats in `/data/snes9x/cheats/`, named as the ROM (`EarthBound.cht` for `EarthBound.zip`); a file named
  with the full No-Intro name (`EarthBound (USA).cht`) is found too.
- Both formats work: Snes9x's own and RetroArch's `.cht` (`cheatN_desc` / `cheatN_code`: Game Genie, Pro Action
  Replay and raw codes). A RetroArch file is imported and saved in Snes9x's format after the first change.
- `ps5/tools/install_libretro_cheats.py` picks RetroArch's cheat files from
  [libretro-database](https://github.com/libretro/libretro-database) for your ROMs and names them for the console:
  `python3 ps5/tools/install_libretro_cheats.py --roms ./my-roms --database
  "./libretro-database/cht/Nintendo - Super Nintendo Entertainment System" --output ./ps5-cheats`, then copy
  `ps5-cheats/` to `/data/snes9x/cheats/`.

## RetroAchievements

[RetroAchievements](https://retroachievements.org) adds achievements, leaderboards and rich presence (what you are doing
in the game, shown on your profile) to SNES games. Snes9x PS5 uses RetroAchievements' own client library, **rcheevos
12.5.0** (MIT, `ps5/third_party/rcheevos`), through its `rc_client` interface, as current emulators do.

**Logging in**

1. Make an account on [retroachievements.org](https://retroachievements.org) (on a computer or a phone).
2. On the shelf: **Triangle** (Settings) > **RetroAchievements** (the last row) > **Log in**.
3. Type your user name on the on-screen keyboard (OPTIONS is Done), then your password: it is shown as `*****`.
4. The screen says **Logged in as** *name* **(points)**; the Settings row says the same. Next time the app logs in by
   itself at start, quietly. If that login no longer works (a changed password, an expired login), nothing pops up and
   nothing changes in the games (as without an account): Settings, RetroAchievements says what is wrong and offers **Log
   in** again. If it failed only because the network (or the server) was down, or the helper was an older one, it is
   tried again by itself, every 10 s at first, then less often (at most every 5 minutes), on the shelf and in games (not
   while you type a login on the keyboard); and starting a game tries it again at once, before the game's first frame,
   unless the last try was less than 5 s before (so the game is a normal session, hardcore included, when the login goes
   through).
5. **Log out** on the same screen deletes the saved login.

Without an account nothing changes: the menus are 2.10's, and the app sends nothing to RetroAchievements.

**Playing**

- When a game starts, the app works out its RetroAchievements hash from the ROM (the way RetroAchievements does: the ROM
  file without a copier header; for a `.zip`, `.7z` or `.gz` the ROM inside it, so a zipped ROM is the same game as the
  loose one; ROMs on a network share and MSU-1 ROMs too) and asks for the game's achievements.
- **Soft patches:** when Snes9x applies an IPS, UPS or BPS patch at load (a patch beside the ROM, in `/data/snes9x/patches`
  or inside its zip, or an MSU-1 pack's patch), the patched game is hashed, as RetroArch does: a translation or hack gets
  its own entry on RetroAchievements if it has one, and is otherwise an unknown game. This holds for a patch Snes9x
  applies only in part (an IPS without its end marker) too, and if the patched game can't be copied for its hash (no
  memory) the game is simply unknown. A patch never plays under the original game's achievements.
- A small box at the bottom left of the picture says **N of M achievements unlocked** and whether hardcore is on, or **No
  achievements for this game**, or **Unknown game: no achievements** (a ROM RetroAchievements doesn't know: a hack, a bad
  dump, a different revision).
- Each unlock shows its title, description, points and badge (the badge picture is downloaded once and kept in
  `retroachievements/badges/`; a damaged file there is downloaded again). Leaderboard attempts (started, failed, submitted, your rank), a mastered game, and the
  live leaderboard value and challenge markers (top right) show the same way. The boxes never pause or slow the game and go
  away by themselves after a few seconds.
- **Pause menu > Achievements**: every achievement of the game, locked or unlocked, with its description, points and,
  where the set measures it, the progress (`60/100`). Read-only.

**Hardcore mode** (Settings, RetroAchievements, or the pause menu; **on by default**, as RetroAchievements asks)

- Hardcore unlocks count double on RetroAchievements and are the ones its leaderboards use. In hardcore, as
  RetroAchievements requires: **no state can be loaded** (saving one still works), **no cheats** (the cheats stay in their
  file and the list, but none reaches the game; the cheat manager is closed), and **Transparency stays on** (RetroAchievements
  forbids turning Snes9x's transparency off; likewise `snes9x.conf` can't turn off the graphic windows, and the Super FX
  clock can't go under 100%, which would slow the game down). The pause menu shows those rows greyed with *Off in hardcore
  mode*, *On (hardcore mode)* or *100% (hardcore mode)*. With an account and hardcore on, `snes9x.conf` can't force a game
  to PAL either; a game started with `snes9x.conf` forcing PAL (hardcore off) can't switch to hardcore until it is started
  again (the pause menu says so). Pausing many times in a row is limited, as
  RetroAchievements' library asks (pausing over and over would be a slow motion): "you can pause again in N s".
- Fast forward (when it is on in Settings), the CPU overclock and run-ahead stay: RetroAchievements allows them (with
  run-ahead, RetroAchievements looks only at the frame the game is on, not at the frames run ahead).
  **Rewind is off** in hardcore mode (Settings shows *Off in hardcore mode*). Snes9x PS5 has no slow motion or frame
  advance.
- **Turning hardcore on during a game resets the game** (RetroAchievements doesn't allow switching in the middle of a
  session). Turning it off is allowed at any time.
- The restrictions apply only while the game has achievements or leaderboards: for an unknown game, a game without a set,
  or with no connection, states and cheats work as usual. A game whose achievements couldn't be had for want of a
  connection asks for them again by itself (every 10 s at first, at most every 5 minutes). If the connection comes back
  during such a game and its achievements load then, that game counts as **softcore** until it is closed (states and cheats were allowed before; the
  pause menu's Hardcore row says *On (next game)*); turning hardcore on in the pause menu resets it into a hardcore
  session.
- **Important: hardcore unlocks need RetroAchievements' approval of the emulator.** RetroAchievements' server turns
  hardcore unlocks from an emulator it doesn't recognise (by its User-Agent, here `Snes9xPS5/2.13 (PlayStation 5)
  Snes9x/1.63 rcheevos/12.5`) into softcore unlocks, and may show a "Warning: Unsupported Emulator" notice at game start.
  Snes9x PS5 has not been submitted to RetroAchievements for that approval. Until it is approved, unlocks are recorded,
  as softcore.

**Network and privacy**

- The app can't use the console's HTTPS once it is out of its sandbox, so the **helper** (the payload) makes the requests
  to `https://retroachievements.org/dorequest.php` and fetches the badges from `https://media.retroachievements.org`, with
  its own HTTPS (Mbed TLS, certificates checked). It fetches nothing else for the app. The game never waits for it.
- Your **password** is sent once, when you log in, and never stored or logged. What is kept is the **token** the server
  answers with, in `/data/snes9x/retroachievements/login.txt`, readable by its owner only. The token and the password are
  blanked out of every log line (`[redacted]`), in the app's log and the helper's.
- Sent to RetroAchievements while you play: your user name and token, the game's hash, the unlocks and leaderboard
  scores, and every two minutes the rich presence text. Nothing about your other games or files.
- **No network, or the server down:** the game plays normally and one box says achievements are unavailable. An unlock
  earned while the connection is lost is kept and sent again by itself (rcheevos retries, waiting up to two minutes between
  tries, also once you are back on the shelf, where its box is shown too); the boxes say *Offline* and then *Back online*.
  A slow answer (no answer within a minute) counts the same way: it is tried again. rcheevos keeps such
  unlocks in memory only: one still waiting when the app closes is lost (the achievement unlocks again the next time its
  conditions are met).
- **An older helper** (2.10's, still running from your autoload): it doesn't know these requests, and the app says so:
  "Update the helper: send the Snes9xPS5-v2.13.elf payload." Put the current ELF in your autoload. If you send it while the
  app runs, the login is tried again by itself (as above): no need to restart the app.

**Tests:** the whole chain on Linux, the real helper in front of a local stand-in of RetroAchievements'
server that answers in the format rcheevos's own tests record (login with a password and with the token, a wrong password,
an expired token, the game's set, unlocks from the game's memory, a leaderboard, rich presence, mastery, hardcore's rules,
no network, the server lost and back, an older helper, the logs), and the hash of headered, unheadered, zipped, 7-Zip and
gzip ROMs against RetroAchievements' rule. On a PS5 (2.11, before release): the login through the helper to the real
retroachievements.org (its TLS, a wrong user name refused, a real account logged in).

## Netplay

Play with up to three friends, each on their own PS5 with Snes9x PS5, in the way RetroArch's netplay works. One console
**hosts**, and the others **join** it with its IP address. Every console runs the game itself, and only the controllers'
buttons travel over the network.

A press that hasn't arrived yet is guessed as the last one seen. When the real one differs, the frames since are run
again from a saved state, unseen and unheard (rollback). So the game waits for the network only when a console falls
more than eight frames behind.

**How to play**

1. Every console opens the **same game**. The app compares the ROM's bytes, its patch included.
2. On the host: **L3 + R3** (the pause menu), **Netplay**, **Host a game**, then **Resume**. Its game goes on while the
   others join. The Netplay screen shows the address to give the others, for example *Hosting: on this network the
   others join 192.168.0.10; over the internet, 203.0.113.7 (the router forwards TCP port 55435 to this console)*.
   Its row **This console's internet address** has the internet one (see "Over the internet" below).
3. On each of the others: the pause menu, **Netplay**, **Host's address** (typed on the keyboard), **Join a game**. Then
   **Resume** once the screen says *Player 2* (or 3, or 4).
4. Each console's controllers 1 to n play: **Players on this console**, 1 to 4. Players are numbered in the order they
   joined, the host's first. When a third player is in, the multitap is plugged in on every console (Super Bomberman,
   Secret of Mana...).
5. To stop, choose **Disconnect** on the Netplay screen, or close the game. When the host leaves, the session ends for
   everyone.

**During a session**

- **Joining and leaving:** when someone joins or leaves, the host's game goes to every console (a short pause) and play
  goes on. A console that leaves frees its player for someone else.
- **Pausing:** the pause menu on any console pauses the game on all of them ("Netplay: paused on another console")
  until everyone has resumed.
- **Staying in step:** about once a second (every 60 frames) the consoles compare a checksum of the game. If they ever
  disagree, the host sends its game again ("The consoles disagreed: the game was synchronized again").
- **States and reset:** only the host loads a state or resets the game, and every console then gets it. Anyone can save
  a state of the session's game, in their own slots.
- **Turned off:** cheats and fast forward are off, and the host's Super FX clock and CPU overclock (2.13) apply.
- **RetroAchievements:** hardcore mode must be off (pause menu, Hardcore mode), and achievements are paused during the
  session.
- **Battery saves:** the game played is the host's, and the host's battery save is written as usual. A console that
  joined writes none. When it disconnects, or the session ends, it gets its own game back as it was before the session.

**Over the internet**

On the same home network, the host's local address is enough. Across the internet, there are two ways:

- The host's router forwards the TCP port (55435 by default; the Netplay screen's TCP port changes it) to the host PS5.
  The others then enter the host's internet address, which the Netplay screen shows (2.13: **This console's internet
  address**, asked over HTTP of api.ipify.org, or ipv4.icanhazip.com and checkip.amazonaws.com, when the screen opens;
  it is not written to the logs). If the router's own internet address (on its status page) is another one: from
  100.64.0.0 to 100.127.255.255, the provider shares one address among its customers (CGNAT) and forwarding the port
  can't work (another player hosts, or the provider gives the router an address of its own); a home-network one
  (10.x, 172.16-31.x, 192.168.x), a second router stands in front of yours (often the provider's box): it must forward
  the port too, or be set to bridge mode (ask the provider; on a 4G/5G router it is often CGNAT again).
- A VPN puts the consoles on one network (a router's VPN, for example).

There is no lobby, no relay server and no automatic port opening (UPnP). The connection is not encrypted, and the
consoles that join take the game the host sends them as it comes: a host running a modified app could crash their app
or take control of it. So play with people you know. Each 16 ms of round trip means about one frame run again when a press changes. Up to eight frames are
guessed ahead; past that, the game waits.

**What every console must share**

- The same Snes9x PS5 version (the same ELF), the same ROM and the same region.
- The same snes9x.conf settings that change how a game runs: sound interpolation, VRAM access, the echo buffer, HDMA
  timing, game fixes, CPU timing and overclock, Super FX cycles, Up + Down, sprites per line, and a memory map forced
  for the ROM (LoROM, HiROM, interleaved...). A console that differs is refused, and told the first setting that
  differs.
- For MSU-1 games, the same `.msu` and track files on every console. A console without the `.msu` file (or the
  `.msu1` pack) is refused. The track files are not compared: a track missing or different on one console makes the
  consoles disagree, again and again.

Games with a clock chip (S-RTC or SPC7110's clock, as in Daikaijuu Monogatari II and Far East of Eden Zero) can't be
played over the network: they read each console's own time. Netplay refuses them.

It does not connect to RetroArch or to other emulators: the protocol is Snes9x PS5's own.

**Tests:**

- two and three copies of the app on one machine, through the menus with the keyboard, frames run again in Snes9x
  itself (an MSU-1 game included) without the copies ever disagreeing;
- a test over the network connection to the same machine with up to four consoles, frame by frame against the same pads
  played without the network.

To report a problem, send `boot.log` from every console, with Debug logs on (the `[netplay]` lines).

## CRT shaders

Every game starts through a CRT shader -- **CRT Easymode style** unless you pick another one. Twelve shaders are
built in: the eleven CRT ones of Genesis Plus GX PS5 and ScaleFX + rAA + AA style; they work with every game (hi-res and interlaced pictures included)
and only while a game is running (the shelf is drawn without them).

**How to use them**

1. **In a game:** press **L3 + R3**; **Shader** is the row after "State slot". **Left / Right** (or **Cross**) go
   through the list, and the paused game behind the menu shows each one at once. **Circle** goes back to the game.
2. **On the shelf:** **Triangle** opens the settings; **Shader** is the first row.
3. The choice is saved and used for every game. **Off** gives the plain picture, with the "Scanlines" and "Smooth
   picture" options.
4. It is kept in `/data/snes9x/snes9x-ps5.ini` as `shader=<number>` (the numbers below): you can also set it there
   by hand.

| `shader=` | Shader | Look | Weight | From |
|---|---|---|---|---|
| 0 | Off | the plain picture | -- | -- |
| 1 | **CRT Easymode style** (default) | flat screen, sharp, scanlines that widen on bright colours, aperture grille | medium | written for these ports, after the look of EasyMode's crt-easymode |
| 2 | crt-lottes | curved screen, Gaussian beam, shadow mask, a little bloom | heavy | Timothy Lottes (public domain) |
| 3 | crt-lottes-fast | lighter Lottes: curved, 4-tap beam, aperture mask, tone mapping | medium | Timothy Lottes (public domain) |
| 4 | crt-1tap | very light, contrasty dynamic scanlines | light | fishku (CC0) |
| 5 | crt-2tap | crt-1tap with exact blending between two lines | light | fishku (CC0) |
| 6 | crt-hyllian-fast | sharp Catmull-Rom picture, strong scanlines, magenta/green dot mask | medium | Hyllian (MIT) |
| 7 | crt-nobody | curved screen with rounded corners, beam scanlines, magenta/green mask | heavy | Hyllian (MIT) |
| 8 | newpixie-mini | strongly curved TV, colour bleed, vignette, film tone | heavy | Mattias Gustavsson (Unlicense) |
| 9 / 10 | crt-blurPi-sharp / crt-blurPi-soft | light blur and screen-space scanlines (sharp or bilinear) | light | Oriol Ferrer Mesià (MIT) |
| 11 | monoCRT | a monochrome monitor (made for black-and-white pictures) | light | hunterk (public domain) |
| 12 | ScaleFX + rAA + AA style | not a CRT: pixel art redrawn smooth -- staircase edges become clean lines and curves, flat colours stay exact, then a light edge smoothing and deblur | **very heavy** | ScaleFX + rAA post-3x (Sp00kyFox, MIT) from the scalefx+rAA+aa-fast preset; its final steps rewritten for these ports |

**ScaleFX + rAA + AA style** is libretro's `scalefx+rAA+aa-fast` preset: ScaleFX redraws the picture at 3x (edges
interpolated up to six pixels long, only colours of the original), rAA removes the remaining stair-steps, then a
smoothing along the edges, the scale to the screen and a deblur. The preset's last three passes (FXAA, guest(r)'s
AA shader 4.0 and deblur) can't be built in (GPL, or no permission to copy), so original code with the same
purpose replaces them: the result is close, not identical. It is by far the heaviest shader: on a 2-core test PC it
takes 27-42 ms a frame on real SNES screens (Super Mario World, Zelda, Super Metroid), so on the PS5's six threads
expect roughly 9-15 ms, more in hi-res games; check `shader N ms` in `boot.log`, and if a game slows down, pick
another shader.

Which to pick: **CRT Easymode style** for a sharp, flat arcade-monitor look; **crt-hyllian-fast** for stronger
scanlines and a visible dot mask; **crt-lottes** or **crt-nobody** for a curved TV; **crt-1tap / crt-2tap** when a
game should stay as light as possible.

They come from libretro's [slang-shaders](https://github.com/libretro/slang-shaders) (`crt/`), with their default
parameters. Why these: the PS5 build draws the picture with the CPU (there is no GPU driver for homebrew apps), so
only single-pass shaders are fast enough, and only shaders whose licence fits Snes9x's (public domain, CC0,
Unlicense, MIT) can be built in. crt-easymode itself is GPL, which the Snes9x licence can't take in, so "CRT
Easymode style" is original code aiming at the same look. Multi-pass shaders (crt-royale, crt-guest-advanced, the
Mega Bezel...) need a GPU.

How they run: each shader is rewritten in C++ (`ps5/coreorbis/orbis-shims/ProsperoCrt.cpp`). What depends only on
a source line and a screen column (the horizontal filter) is computed once per source line; per screen pixel only
the vertical blend, the beam, the mask and a gamma table remain; curved screens use a per-pixel map built once per
picture size. The work is shared by up to six threads. `boot.log` says how long the shader took per frame
(`shader N ms`, with the frame counts it logs); if a heavy one (crt-lottes, crt-nobody, newpixie-mini) makes a
game slow down -- hi-res games (512 pixels wide) cost more -- pick a lighter one. Licence notices are in
`ps5/THIRD_PARTY_SHADERS.md`.

## MSU-1 (CD-quality music in SNES games)

Snes9x plays games patched for the **MSU-1**, the add-on of the SD2SNES / FXPAK flash carts that streams
CD-quality music (and, in some patches, video data) from files next to the ROM. Many hacks use it to replace a
game's soundtrack (Zelda: A Link to the Past, Super Metroid, Chrono Trigger, Final Fantasy...).

**How to use it**

1. Put the patched ROM and its MSU-1 files **in the same folder**, all with **the same name** as the ROM:
   ```
   /data/snes9x/roms/Zelda MSU/
     Zelda MSU.sfc        <- the ROM with the MSU-1 patch: start this one
     Zelda MSU.msu        <- the MSU-1 data file (it may be empty, but it must be there)
     Zelda MSU-1.pcm      <- the music tracks: -1, -2, -3...
     Zelda MSU-2.pcm
   ```
   Or put everything in one zip renamed to **`Zelda MSU.msu1`**, next to the ROM (a "pack"; the files inside keep
   their `.msu` / `-N.pcm` endings).
2. Start the ROM from the shelf as usual. The `.msu` and `.pcm` files are not listed as games.

Good to know:

- The ROM must be the **MSU-1 patched** one: the original ROM plays its own music even with the tracks beside it.
- The names must match exactly, capitals included (the PS5's file system tells them apart). The usual mistake is a
  ROM renamed after the tracks were made: rename the `.msu` and the `.pcm` files to match it.
- The tracks are 44.1 kHz 16-bit stereo `.pcm` files with an `MSU1` header, as every MSU-1 pack ships them; the
  music is mixed into the game's sound and follows the same output.
- An MSU-1 ROM can be on a USB drive as well (`snes9x/roms/...`), as long as its files are in its folder. Keep the
  ROM itself unzipped.
- The host tests play an MSU-1 track from a test ROM through to the console's sound output (files beside the ROM
  and a `.msu1` pack).

## 7-Zip archives (.7z)

A `.7z` with a SNES ROM in it is a game like a `.zip` (2.9): on the shelf, from the console's drive, a USB drive or
a network share (read through the share like any other file).

- **Which file is the ROM:** the biggest file with a SNES ROM's name (`.sfc .smc .swc .fig .bs .st .bin .mgd`) that
  is at most 16 MiB (+ a 512-byte copier header); in an archive with no such name, its biggest file. Other files
  beside it (a readme, a patch) are ignored. One game per archive.
- **Name, cover, border, cheats:** the archive stores each file's CRC32, so the game is named without unpacking
  anything (only a ROM with a copier header is unpacked once, to leave the header out). The cheats file is found by
  the archive's name or the game's, as for a zip (`EarthBound.7z` finds `EarthBound (USA).cht`); saves and states
  are named after the archive.
- **Methods:** what 7-Zip writes for a 7z: LZMA, LZMA2, PPMd and stored, with the branch filters (BCJ, BCJ2, ARM,
  ARM64, PowerPC, SPARC, IA-64, RISC-V) and Delta (the tests cover LZMA, LZMA2, PPMd, BCJ, ARM, Delta and stored).
  Other methods (BZip2, Deflate, Zstandard...) are refused.
- **Not supported**, each with a message saying so when the game is opened: archives with a password
  (encrypted), CD images (`.cue`, `.iso`, `.chd`...: a disc would have to be unpacked whole; Snes9x has no CD games
  anyway), a ROM over 16 MiB, and a ROM packed solid with other files into a block of more than 64 MiB (a 7z unpacks
  a whole solid block at a time: pack the ROM in an archive of its own). A damaged or cut archive is refused too.
- The archive is unpacked into memory when the game starts; nothing is written to the drive. The decoder gets at most
  136 MiB for one archive (the 64 MiB block included); an archive listing more than 65536 files is refused.

## Network shares (SMB and NFS)

Games can be read from a Windows, Samba, NAS or router share instead of a drive. Add one on the console:
**Settings (Triangle) > Network shares > Add a share**. Pick SMB or NFS, type the server's IP address, the share
(or export) and, if it needs them, a user name and password with the on-screen keyboard (D-pad and Cross; Square
deletes, Triangle is a space, L2 is Shift, R2 the symbols page, OPTIONS is Done). **Test connection** says what
is in the folder, or why it cannot be reached, before you save. Open a share in the list to change or remove it.

The screen keeps its shares in `/data/snes9x/shares.txt` (the first run writes it with examples). You can edit the
file instead, one address per line (up to 8); the screen changes only the line you edit and keeps your comments:

```
smb://192.168.1.50/games/snes
smb://jason@192.168.1.50/games/snes?password=secret
nfs://192.168.1.50/export/snes
```

Use the server's IP address. Inside a user name, password or folder, write `& = % # @ ; / ? ` and spaces as `%XX`
(`p@ss` is `p%40ss`). The password sits in this file in plain text.

- The share's games appear on the **Network** tab as soon as it has connected; the other tabs do not wait for it.
  While a share is connecting, or cannot be reached, the tab says so (and why, in a sentence), and with no share
  set up it points to Settings > Network shares. **Square** on the tab scans again: it forgets the folder
  listings and connects the shares that were down once more.
  Network games are first named from their file names; a background pass then reads each ROM once to name it
  by checksum (the answer is remembered), and a cover for a game that shows up late is fetched when it does.
- A share is read-only. Saves, states, cheats, covers and settings stay on the console.
- A game is read into memory when it starts. MSU-1 music is fetched before the first frame, and a slow or lost
  connection never stalls the picture or the sound: a track that has not arrived is silent, and the game goes on.
  This covers loose files beside the ROM (`<rom>.msu`, `<rom>-1.pcm`...). An MSU-1 pack (`<rom>.msu1`, a zip) is not
  fetched ahead and can make the game wait for the network; unpack its tracks beside the ROM.
- If a share cannot be reached, a notification says why (no answer, wrong password, share not found...) and the
  same sentence is in `/data/snes9x/logs/boot.log` (`[net]`).
- SMB uses libsmb2 and NFS uses libnfs; both are LGPL-2.1 and sit in `ps5/third_party/` with their licence notices.

## Picture and sound

- 1920x1080 output through `libSceVideoOut`, flipping on vsync. With little video memory it falls back to
  1280x720.
- Aspect ratio: **4:3** (default), **8:7** (square pixels), **integer scale** (4x, 1024x896), **16:9**, or **4:3
  integer height** (2.13: 4x the lines, 1194x896, so every line is 4 pixels tall).
- **HD Mode 7** (2.13; Settings or the pause menu, HD Mode 7: Off or 2x; `hd_mode7=1`). A frame with Mode 7 lines is
  drawn at 512x448 instead of 256x224: each screen pixel of the Mode 7 plane is four points of it, half a pixel apart
  across and down, so a far road or a turned map has finer detail instead of blocks. The first of the four is the pixel
  Snes9x draws without it; the other layers and the sprites are each pixel four times, as they were. From the frame's
  first Mode 7 line (the lines above are made 2x2); not with mosaic on the plane (left blocky, as it should be), nor
  in frames that start in hi-res, pseudo-hires or interlace (nor the frame after an interlaced one). Frames without
  Mode 7 stay 256x224. It changes only the picture: the game runs the same, so netplay, run-ahead and
  RetroAchievements don't see it (a state you save keeps the 512x448 picture as its thumbnail). bsnes has an HD Mode 7 too; this one is written for Snes9x's renderer,
  with none of bsnes's code.
- A CRT shader on top (CRT Easymode style by default, see below); with the shader Off, optional plain scanlines and
  optional smoothing (bilinear filtering, Smooth picture; off by default, sharp pixels).
- Sound through `libSceAudioOut` at 48 kHz, on its own thread.
  - Snes9x's *dynamic rate control* adjusts the sound by up to 0.5% to follow the TV's 60 Hz without crackles.
  - PAL (50 Hz) games follow the audio clock.

## Borders around the picture

While a game runs, the area around the SNES picture can show art, such as a console cabinet, instead of black bars.
The picture sits in a window of the art (a rounded glass, for the built-in one).

**Settings (Triangle on the shelf, or L3 + R3 in a game) > Border:**

| Value | What you see |
|---|---|
| **Off** (default) | Black bars, as before. |
| **Auto** | The game's own border from `/data/snes9x/borders`; without one, the game's border from The Bezel Project, downloaded the first time you play it (see below); until it lands, or for a game it has none for, `borders/default.png`; without that, the built-in frame. |
| **Default frame** | `borders/default.png` if you put one there, else the built-in frame, for every game. |

It is saved as `border=0`, `1` or `2` in `snes9x-ps5.ini`. Changing it in the pause menu applies when you resume. The
border is Off by default.

**The window follows Aspect ratio.** Borders are drawn for a 4:3 picture, so the app refits the art until its window has the
shape you picked, and the picture fills it: **4:3** as drawn; **8:7 (pixel perfect)** a narrower window; **Stretch 16:9** a
wider window (the picture is about 1712x963 instead of 1920x1080, the frame stays); **Integer scale** a window exactly the
whole-multiple picture, 4x = 1024x896, so there is no black around it; **4:3 integer height** a 4:3 window cut to whole
lines, 1194x896. The art is not squeezed out of shape: the side art
is scaled up evenly and cropped to the height when its margin grows (the left side from the top, the right side from the
bottom, where covers keep their logos), and cut to its outer part when it shrinks; the 24 pixels along the window and the
corners of the window stay as drawn, and only the thin top and bottom rims stretch. A 239-line (PAL) picture fills the height
of an Integer window with thin bars at the sides instead of dropping to 3x. A window that already has the shape (within 3%)
is not touched. It changes at once when you change Aspect ratio in the pause menu.

**Your own borders.** Put PNG files in `/data/snes9x/borders` (over FTP, like the covers):

```
/data/snes9x/borders/
  default.png          used when a game has no border of its own (optional)
  games/
    Super Mario World (USA).png      a border for one game
    Super Mario World (USA).ini      optional settings for it
```

- A game's border is found the way its cover is: the ROM's own file name first (`Super Mario World (USA).sfc` uses
  `games/Super Mario World (USA).png`), then the game's name, so renamed ROMs and translations find the border of
  the original game.
- **The art:** exactly 1920x1080 pixels, a PNG with transparency (RGBA, or palette with a `tRNS` chunk), under
  8 MiB. The clear area in the middle is the window: the picture is drawn there, and the soft edge or rounded
  corners of the art stay over the picture. An RGB image has no clear area, so it needs `window=` in its `.ini`.
  A file of another size, one without a clear centre, or one whose window is smaller than 480x270 is skipped, with
  a line `[border] <file>: <reason>` in `logs/boot.log`, and so is one whose soft edge inside the window is over
  400,000 pixels; the next choice applies and the game starts as usual. `boot.log` also says which file a game got
  (`[border] <game> -> <file> (<source>): window ..., rim N pixels, N ms`).
- **The `.ini`** (same name as the PNG, `key=value` lines, `#` for comments):
  - `window=x,y,w,h`: the window in screen pixels (at least 480x270), when the art's window cannot be found by
    itself. The rectangle is cleared in the art, so a soft edge or rounded corner of the art inside it is lost;
  - `off=1`: this game has no border even when Border is Auto (this works without a PNG of that name).
- **The Bezel Project:** its `GameBezels/SNES/*.png` files work as they are: copy them to `borders/games/`, or let the app
  download the ones you need (below).
- **Downloaded borders.** With Auto, a game that has no border of its own gets The Bezel Project's picture for it, as
  SwanStationPS5 does for PS1 games. The app has the list of the 1445 SNES names the project has (built in; the pictures
  are not) and finds the game's name in it the way a cover is found, so a European release or a translation gets the
  original game's border. The helper downloads the picture (100 to 400 KB) into `borders/games/` under the project's own name, the
  built-in frame stays up until it lands, and then the game's border replaces it while you play. It is downloaded once;
  the next start finds it in the folder. A game the project has no picture for keeps the default or built-in frame
  and is not asked about again for 30 days (`<name>.missing` in `borders/games/`). Most USA and European releases have
  one; Japan-only games mostly do not.
  - **Settings > Download all borders** (on the shelf, below Repair missing covers) fetches the borders of every game in the
    library in the background; the row shows how many are left.
  - Downloads need the helper (like the covers) and a network connection; the first start after updating starts a new
    helper (port 9090).
  - `border_download=0` in `snes9x-ps5.ini` turns downloading off: Auto then uses only what is in the folder.
  - The project states no licence for its pictures, which are made from the games' own art. The app does not include
    them; it fetches them from the project's GitHub repository on your console, only with Border on Auto.
- **The built-in frame** is original art, generated by `ps5/tools/make_default_border.py` (needs Python with Pillow and
  numpy; the result, `ps5/frontend/assets/borders/default.png`, is checked in and built into the app). To use your own
  for every game, put a PNG at `borders/default.png`.

## Debugging (logs and crashes)

**Turning the logs on or off:** Settings (Triangle on the shelf, or L3 + R3 in a game) -> **Debug logs** (just above
Updates; Off by default since 2.6.1). Off stops every log at once: the app writes nothing more to `boot.log` (its last line says
the logs were turned off) or to the console output, and the next starts -- the app, the installer and the helper --
write no log files at all; the files of earlier runs are left as they are (delete them over FTP if you want). On
starts again at once, adding to `boot.log`. The setting is `debug_logs=0` / `debug_logs=1` in `snes9x-ps5.ini`.
Turn them on if you want to report a problem: with them off there is no log to send, and no `== CRASH ==` report
either.

If something fails, send the files in `/data/snes9x/logs/`: `boot.log` (the app), `installer.log` and
`helper.log`, plus the previous session's `.prev.log` files. They record every step:

- the sandbox request and who answered;
- the covers, one by one (`helper.log`: the background downloads; `boot.log`: the prefetch, when there is one);
- every `sceVideoOut*` call;
- the controller handle and its first read;
- the shelf and the cover thread, stage by stage.

With the debug logs on, `boot.log` also says `[boot] exceptions: ok (...)` at the start (a check that C++ exceptions
work in the app, 2.10) and `[emu] start: <step>` for each step of a game's start.

Since 1.6.1, if the app dies on a signal (the PS5's "Game or App Error" screen, SIGSYS included since 2.10), a `== CRASH ==` block is written
at the end of `boot.log`: the signal, the address, the **stage** each thread was in (`stage[...]`), and the return
addresses. That block points to the exact line of code that failed.

## Known limitations

- The PS and Create buttons are not reported by `scePadReadState`, so Select is on the touchpad.
- No Snes9x video filters (hq2x, NTSC…) yet. Netplay works only between Snes9x PS5 consoles, not with
  RetroArch (see [Netplay](#netplay)).

## Building

Requirements: the [ps5-payload-dev SDK](https://github.com/ps5-payload-dev/sdk) v0.42 or newer with the start-up code
(`crt1.o`) from its master, commit dfcd88c (2026-12-23) or newer, clang/lld 18, and g++ with ASan for the tests. zlib
1.3.1 is vendored in `third_party/zlib`.

The payload starts through the SDK's start-up code, which refuses a firmware it has no case for: v0.45 knows up to
14.10, v0.50 up to 14.22; 14.23, 14.40 and 14.42 are on its master. The build checks `crt1.o` before linking the payload
and each payload after (`tools/check_sdk_firmware.py`), and stops if one of 14.20 to 14.42 is missing. To build that
`crt1.o` (what the GitHub workflow does):

```sh
git clone https://github.com/ps5-payload-dev/sdk && make -C sdk/crt
sudo install -m 644 sdk/crt/crt1.o $PS5_PAYLOAD_SDK/target/lib/crt1.o
```

```sh
export PS5_PAYLOAD_SDK=/opt/ps5-payload-sdk
cd ps5
make ps5 -j$(nproc)              # build/ps5/Snes9xPS5.elf (installer + helper, with the app inside)
make send PS5_HOST=192.168.0.10  # sends it to elfldr (port 9021)
make dist                        # build/dist/Snes9xPS5-v<version>.elf, the release zip, the source zip
make app                         # only build/app/PPSA99922/, to copy by hand
make test                        # Linux builds (app, installer, helper) + 702 tests (699 without a PS5 build; ASan/UBSan) and the unit tests
make test-netplay                # netplay alone: up to four consoles over 127.0.0.1, against the pads played offline
```

The build has three stages:

1. `Snes9xPS5-helper.elf`, the helper alone.
2. `eboot.bin`: a PIE with our own start-up, `operator new` / `delete`, `<netdb.h>` and C locale functions
   (`ps5/mitrt/`, MIT; since 2.12) and the emulator's objects.
   - It is linked against the SDK's stubs and static libc++, libc++abi and libunwind (named first, so the whole C++
     runtime is the app's own), with mitrt's linker script (`ps5rt-pie.ld`) and every symbol local
     (`ps5rt-local.map`).
   - `tools/check_imports.py` then checks the PIE: only the system modules a title may load (the eleven of 2.9's
     eboot), no symbol that only `libkernel_sys` / `libkernel_web` has, no C++ runtime symbol taken from the system.
   - Then it goes through `ps5-native-tool link` and `self --sign`, exactly like PS5SX2's `link-vk.sh`.
   - `libc.prx` goes with it, written by `ps5/mitrt/tools/mkprx.py` (MIT) from `ps5/mitrt/libc/exports.txt`, checked
     (`ps5/mitrt/tests/check_prx.py`) and pinned (`ps5/mitrt/libc.prx.sha256`).
   - The link's trace must list mitrt's objects, no object from `ps5/proto/native/`, and of the SDK's `libc.a` only
     `assert.o`, `arc4random.o` and `emutls.o` (no GPL `no-locale.o` or `netdb.o`); the build stops otherwise.
3. `Snes9xPS5.elf`, with the app folder built in.

## Source layout

- **`ps5/coreorbis/main-boot.cpp`**: the app's entry point (`eboot.bin`).
  - Prefetches covers, asks to leave the sandbox, then brings up log, folders, video, sound and pads, in that
    order.
  - Hands over to the frontend on a thread with an 8 MiB stack.
  - Exits through the system (`sceSystemServiceLoadExec("exit")`), as PS5SX2 does.
- **`ps5/installer/installer_main.cpp`**: `Snes9xPS5.elf` (installs the app and stays as the helper) and, built
  with `SNES9X_HELPER_ONLY`, `Snes9xPS5-helper.elf`.
- **`ps5/coreorbis/orbis-shims/`**: the PS5 layer.
  - `ProsperoVideo.cpp`: `libSceVideoOut`, direct memory, two scan-out buffers, AVX2 tiling, scaling of the
    SNES picture;
  - `ProsperoCrt.cpp`: the CRT shaders on the CPU, and their thread pool;
  - `ProsperoAudio.cpp`: `libSceAudioOut`, lock-free ring buffer, output thread;
  - `ProsperoInput.cpp`: `libScePad` + `libSceUserService`, up to 4 players;
  - `ProsperoJailbreak.cpp` / `ProsperoHelper.cpp`: both sides of the sandbox request and the covers list;
    `helper_data.cpp` builds the helper into the app;
  - `ProsperoInstall.cpp` + `install_data.cpp`: the app folder built into the installer, the install, and the
    `/user/appmeta` art;
  - `ProsperoAppPlace.cpp`: where ShadowMountPlus runs the app from (the installer and the helper only: it reads the
    mount table, which a title can't);
  - `ProsperoCrash.cpp`: the crash printer and stage markers;
  - `ProsperoNotify.cpp`: system notifications (the same kernel toast as PS5SX2);
  - `orbis_paths.cpp`: `/data/snes9x`, USB drives and the logs.
- **`ps5/coreorbis/include-orbis/ProsperoSce.h`**: prototypes of the system functions (the SDK ships the import
  stubs but not the headers).
- **`ps5/frontend/`**: netplay (`fe_netplay.cpp`: the protocol, the host's hub and the rollback; its screen in
  `fe_menu.cpp`, its hooks into Snes9x in `fe_emu.cpp`; tested by `tests/test_netplay.cpp` and the suite's group 45),
  RetroAchievements (`fe_ra.cpp` with rcheevos's rc_client, `fe_ramenu.cpp` its screens,
  `fe_ranet.cpp` its requests through the helper, `fe_rahash.cpp` the ROM's hash; the helper's side is
  `coreorbis/orbis-shims/ProsperoRaProxy.cpp`), the 3D shelf (`fe_shelf.cpp`, its search `fe_search.h`), covers (`fe_covers.cpp`, `fe_prefetch.cpp`), the library
  and No-Intro names (`fe_games.cpp`, `data/snes-nointro.tsv`), HTTPS (`fe_http.cpp`; the helper's own: `fe_tlshttp.cpp`, `fe_mbedtls_config.h`, `data/cacert.pem`, with
  Mbed TLS 3.6.7 in `third_party/mbedtls`), the helper's background downloads (`fe_coverworker.cpp`,
  `fe_coverfetch.cpp`), `.7z` archives (`fe_7z.cpp`, over the LZMA SDK in `third_party/lzma7z`), text with PS5SX2's fonts
  (`fe_text.cpp`), menus, settings, the borders around the picture (`fe_border.cpp`, `fe_borderfetch.cpp` for the downloads, and `assets/borders/default.png`,
  made by `ps5/tools/make_default_border.py`), and `fe_emu.cpp`, which connects the Snes9x core to the PS5 layer.
- **`ps5/proto/native/`**: ps5-native-app-boilerplate's build tool (BlackBearReloaded, GPL-3.0-or-later, its licence
  in `ps5/proto/native/COPYING`), taken from PS5SX2 and PS5_Vulkan (mihawk-99): `ps5-native-tool`, for linking and
  signing. Nothing from it is linked into the app.
- **`ps5/mitrt/`**: the app's start-up, `operator new` / `delete`, `<netdb.h>`, C locale functions, linker scripts and
  `libc.prx` generator (ps5-native-runtime-mit 67bb3df, MIT, written clean-room from interface facts: `ps5/mitrt/CLEANROOM.md`).
- **`ps5/app/sce_sys/`**: param.json, icon and backgrounds.
- **`ps5/host/sce_host.cpp`** and **`ps5/tests/`**: the PS5 functions implemented on Linux, and the tests. They
  check the picture, controller, save states, PAL, zip, 7z, sound, covers, install, helper and sandbox request, and
  the helper's HTTPS against a local server with a test certificate authority (a certificate from another
  authority or for another name refused, chunked answers, redirects, the connection kept).

## License and credits

- **Snes9x**: the Snes9x license (`LICENSE` at the root: personal, non-commercial use, with source).
- **New code in `ps5/`**: MIT. The cheat manager, the controller shortcuts and the cover matching for translated
  ROMs are by [thatboialex](https://github.com/thatboialex) (pull request #1).
- **ps5-payload-dev SDK** (John Törnblom): toolchain, CRT, kernel access and import stubs (GPLv3+).
  - The payloads (the installer, and the helper the app carries and sends to the ELF loader) are linked with the SDK's
    CRT and its `libc.a` (GPL-3.0-or-later). They are separate programs, with no Snes9x code; their own code is MIT,
    and their source is in this repository and in each release's source zip;
  - the app is linked with the SDK's static libc++, libc++abi and libunwind (LLVM, Apache-2.0 WITH LLVM-exception) and
    three members of its `libc.a`: `assert.o` (BSD), `arc4random.o` (ISC) and `emutls.o` (Apache-2.0 WITH
    LLVM-exception). Their notices are in `ps5/tools/sdk-libc-notices.txt`; the build refuses any other member.
- **rcheevos** 12.5.0 ([github.com/RetroAchievements/rcheevos](https://github.com/RetroAchievements/rcheevos),
  Copyright (c) 2018 RetroAchievements.org): MIT (`ps5/third_party/rcheevos/LICENSE`), RetroAchievements' client
  library, built into the app unchanged (`ps5/third_party/rcheevos/README.snes9xps5` says which files).
- **ps5-native-app-boilerplate** (BlackBearReloaded, GPL-3.0-or-later): the build tool `ps5-native-tool`, via PS5SX2
  and PS5_Vulkan (mihawk-99). Up to 2.11 the app also linked its `app_crt.cpp` and `app_cpp_runtime.cpp`, was laid out
  by its linker scripts and shipped its `libc.prx`; since 2.12 these are our own (`ps5/mitrt/`, MIT).
- **ps5-native-runtime-mit** (MisterTemaki, MIT, `ps5/mitrt/LICENSE`): the app's start-up, `operator new` / `delete`,
  `<netdb.h>`, C locale functions, linker scripts and `libc.prx`.
- **PS5SX2** (Spyros): the PS5 layer's pattern (Prospero* shims, kernel toast, `/data` layout, the sandbox request,
  the cover prefetch and exiting through the system).
- The VideoOut tiling and setup follow the SDK's SDL2 port (zlib license).
- **zlib** (Jean-loup Gailly and Mark Adler): zlib license.
- **LZMA SDK** 26.05 (Igor Pavlov, [7-zip.org](https://www.7-zip.org)): its 7z decoder (`ps5/third_party/lzma7z/`,
  the C files of the 7z decoder only), placed in the public domain by its author, as each of those files states.
- **libsmb2** (Ronnie Sahlberg and contributors, [github.com/sahlberg/libsmb2](https://github.com/sahlberg/libsmb2))
  and **libnfs** (Ronnie Sahlberg and contributors, [github.com/sahlberg/libnfs](https://github.com/sahlberg/libnfs)):
  LGPL-2.1-or-later, linked statically into the app for the network shares. Their full source, with the port's few
  changes (`ps5/third_party/libnfs/PATCHES.md`, `ps5/third_party/libsmb2/README.snes9xps5`), is in this repository
  and in each release's source zip, together with everything needed to rebuild and relink the app with a modified
  version. libsmb2 also contains code under other terms: "derived from the RSA Data Security, Inc. MD4
  Message-Digest Algorithm", public-domain AES and MD5, and the RFC 4634 SHA/HMAC code (its notices are in the
  files); libnfs's generated RPC code is under its BSD licence.
- **The network share code** (`ps5/netfs/`, the Network shares screen, the on-screen keyboard), the shelf tabs, the
  borders and the online covers lookup are by [thatboialex](https://github.com/thatboialex) (pull request #3).
- **Mbed TLS** 3.6.7 ([github.com/Mbed-TLS/mbedtls](https://github.com/Mbed-TLS/mbedtls), the Mbed TLS
  contributors): Apache-2.0 (`ps5/frontend/third_party/mbedtls/LICENSE`).
- **Mozilla's CA certificate list** (`ps5/frontend/data/cacert.pem`, as packaged by
  [certifi](https://github.com/certifi/python-certifi) 2026.07.22): MPL-2.0.
- **stb_image / stb_image_resize2 / stb_truetype** (Sean Barrett): public domain or MIT, the same as PS5SX2.
- **CRT shaders** from libretro's [slang-shaders](https://github.com/libretro/slang-shaders), rewritten for the CPU:
  crt-lottes and crt-lottes-fast (Timothy Lottes, public domain), crt-1tap and crt-2tap (fishku, CC0), monoCRT
  (hunterk, public domain), newpixie-mini (Mattias Gustavsson, Unlicense), crt-hyllian-fast and crt-nobody
  (Hyllian, MIT), crt-blurPi (Oriol Ferrer Mesià, MIT). Their notices are in `ps5/THIRD_PARTY_SHADERS.md`.
  "CRT Easymode style" is original code; the look it follows is EasyMode's crt-easymode. ScaleFX and rAA post-3x
  (Sp00kyFox, MIT), from the scalefx+rAA+aa-fast preset; its last steps are original code.
- **UI fonts**, the same as PS5SX2's (which takes them from PCSX2), in `frontend/assets/fonts/` with their
  licenses:
  - **Roboto Regular** (Google, Apache 2.0);
  - **PromptFont** (Yukari "Shinmera" Hafner, SIL OFL 1.1);
  - **Font Awesome Brands** (Fonticons, Inc.; font SIL OFL 1.1, icons CC BY 4.0), for the GitHub mark on the
    shelf.
- **Borders:** [The Bezel Project](https://github.com/thebezelproject/bezelproject-SNES) (USA and World games) and its
  [Super Famicom set](https://github.com/thebezelproject/bezelproject-SFC) (Japan, Europe and the other regions),
  downloaded on the console, not included; only the list of its file names is built in
  (`ps5/frontend/data/snes-border-index.txt`, from `ps5/tools/make_border_index.py`). No licence is stated for its
  pictures.
- **Covers:** [libretro-thumbnails](https://github.com/libretro-thumbnails), downloaded on the console, not
  included. **Names and CRCs:** [libretro-database](https://github.com/libretro/libretro-database) (No-Intro).
  **CRCs of fan-translation dumps, and covers libretro-thumbnails lacks:** the public SNES dump of
  [Hasheous](https://hasheous.org), taken 2026-10-17 (`ps5/tools/make_extra_crc.py`, `ps5/tools/make_db_art.py`); those
  covers are IGDB's, served by Hasheous, or [TheGamesDB](https://thegamesdb.net)'s, downloaded on the console, not
  included.
- **Port:** [github.com/MisterTemaki](https://github.com/MisterTemaki).
