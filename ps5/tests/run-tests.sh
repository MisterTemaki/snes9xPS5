#!/bin/bash
# Snes9x PS5 host tests: the real port code (main-boot, shims, frontend, Snes9x core; the installer and the
# helper) on Linux, with the PS5 calls faked by host/sce_host.cpp. A scripted pad drives the app; flips are
# de-tiled to PPM and checked.
set -u
cd "$(dirname "$0")/.."
# ONLY="41 42" bash tests/run-tests.sh runs only those groups (2.10): the set-up before group 1, the groups named, and
# from the others only their helper functions and pad constants (later groups use some of them); then the summary.
if [ -n "${ONLY:-}" ] && [ -z "${S9X_ONLY_FILTERED:-}" ]; then
	only_script=tests/.only-$$.sh
	awk -v only=" $ONLY " '
		/^echo "== [0-9]+[a-z]?\. / { match($0, /== [0-9]+[a-z]?\./); g = substr($0, RSTART + 3, RLENGTH - 4); keep = index(only, " " g " ") > 0; started = 1 }
		/^echo$/ && started { keep = 1 }
		!started || keep { print; next }
		infn { print; if ($0 ~ /^}/) infn = 0; next }
		/^[A-Za-z_][A-Za-z_0-9]*\(\) *\{/ { print; if ($0 !~ /}[^}]*$/ || $0 ~ /\{ *(#.*)?$/) infn = 1; next }
		/^[A-Z][A-Z0-9_]*=[0-9]+(; *[A-Z][A-Z0-9_]*=[0-9]+)*$/ { print }
	' "$0" >"$only_script"
	S9X_ONLY_FILTERED=1 bash "$only_script"
	rc=$?
	rm -f "$only_script"
	exit $rc
fi
BIN=$PWD/build/host/snes9x-ps5-host
INSTALLER=$PWD/build/host/snes9x-ps5-installer
HELPER=$PWD/build/host/snes9x-ps5-helper
VER=$(sed -n 's/^VERSION ?= //p' Makefile) # the release the binaries say they are
CVER=$(sed -n 's/.*"contentVersion": "\([0-9.]*\)".*/\1/p' app/sce_sys/param.json) # the same, as param.json says it
# ports nobody listens on, so the app's ordinary runs find no helper and no ELF loader
export SNES9X_HELPER_PORT=$((20000 + RANDOM % 10000)) SNES9X_ELFLDR_PORT=$((30000 + RANDOM % 10000)) SNES9X_JB_NO_OTHERS=1
# the debug logs are off by default (2.6.1): the tests read boot.log, so here a settings file without the key means on
export SNES9X_LOGS_DEFAULT=1
CHECK="python3 $PWD/tests/check_ppm.py"
WORK=${WORK:-$(mktemp -d)}
mkdir -p "$WORK" # (2.10 review) a WORK given that doesn't exist yet
PASS=0
FAIL=0

# pad bits
CROSS=4000; CIRCLE=2000; UP=10; DOWN=40; L2=100; L3R3=6; OPTIONS=8

ok() { echo "  ok: $*"; PASS=$((PASS + 1)); }
bad() { echo "  FAIL: $*"; FAIL=$((FAIL + 1)); }
expect() { if eval "$1"; then ok "$2"; else bad "$2"; fi; }

newroot() {
	local t=$WORK/$1
	rm -rf "$t" && mkdir -p "$t/root/roms" "$t/dump"
	echo "shader=0" >"$t/root/snes9x-ps5.ini" # the plain picture: the colour checks expect it (group 16 tests the shaders)
	echo "$t"
}

run() { # dir pad dumps [args...]
	local t=$1 pad=$2 dumps=$3
	shift 3
	SNES9X_HOST_OFFLINE=${OFFLINE-1} SNES9X_COVER_URL=${COVER_URL-} \
	SNES9X_PS5_ROOT=$t/root SNES9X_PS5_HOMEBREW=$t/homebrew SNES9X_HOST_DUMP_DIR=$t/dump SNES9X_HOST_DUMP=$dumps SNES9X_HOST_MAX_FLIPS=${MAXFLIPS-5000} \
		SNES9X_HOST_PAD=$pad ASAN_OPTIONS=detect_leaks=0${ASAN_EXTRA:+:$ASAN_EXTRA} timeout 120 "$BIN" "$@" >"$t/out.txt" 2>&1
	echo $?
}

echo "== 1. a ROM from the command line: picture, input, quick save, quit from the pause menu"
T=$(newroot t1)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
rc=$(run "$T" "0:0;100:$CROSS;140:0;200:$(printf %x $((0x$L2 | 0x$UP)));205:0;220:$L3R3;225:0;240:$UP;242:0;250:$CROSS;252:0" "90,130" "$T/root/roms/test.sfc")
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "$CHECK $T/dump/flip00090.ppm 960 540 255 0 0 >/dev/null" "red backdrop in the middle at flip 90"
expect "$CHECK $T/dump/flip00090.ppm 100 540 0 0 0 >/dev/null" "black border outside the 4:3 picture"
expect "$CHECK $T/dump/flip00090.ppm 245 540 255 0 0 >/dev/null" "4:3 picture starts at x=240"
expect "$CHECK $T/dump/flip00130.ppm 960 540 0 255 0 >/dev/null" "Cross -> SNES B -> green backdrop"
expect "[ -f $T/root/states/test.000 ]" "L2 + Up wrote states/test.000"
expect "grep -q 'battery save' $T/root/logs/boot.log; [ \$? = 1 ]" "no battery save for a game without SRAM"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"

echo "== 2. shelf -> game -> back to the shelf -> quit"
T=$(newroot t2)
python3 tests/make_test_rom.py "$T/root/roms/Test Game (USA).sfc" ntsc >/dev/null
mkdir -p "$T/root/roms/RPG"
rc=$(run "$T" "0:0;40:$CROSS;42:0;150:$L3R3;152:0;160:$UP;162:0;164:$UP;166:0;170:$CROSS;172:0;200:$OPTIONS;202:0;210:$CROSS;212:0" "20,35,120,190")
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "[ -f $T/dump/flip00020.ppm ]" "the shelf was shown"
expect "$CHECK $T/dump/flip00120.ppm 960 540 255 0 0 >/dev/null" "the game picked on the shelf runs"
expect "grep -q 'last_rom=.*Test Game (USA).sfc' $T/root/snes9x-ps5.ini" "the shelf remembers the last game"
expect "grep -q 'loading .*Test Game' $T/root/logs/boot.log" "loaded from the shelf"

echo "== 3. a 50 Hz (PAL) game paces on the audio clock"
T=$(newroot t3)
python3 tests/make_test_rom.py "$T/root/roms/pal.sfc" pal >/dev/null
start=$(date +%s.%N)
rc=$(run "$T" "0:0;300:$L3R3;302:0;310:$UP;312:0;320:$CROSS;322:0" "" "$T/root/roms/pal.sfc")
end=$(date +%s.%N)
secs=$(python3 -c "print(round($end - $start, 2))")
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "grep -q '50 fps, PAL' $T/root/logs/boot.log" "detected as PAL"
expect "python3 -c 'import sys; sys.exit(0 if 5.0 <= $secs <= 9.0 else 1)'" "300 frames took ${secs}s (~6 s at 50 fps)"
# no sound output (sceAudioOutOpen refused): the PAL game is paced by the clock, not left to run flat out
T=$(newroot t3b)
python3 tests/make_test_rom.py "$T/root/roms/pal.sfc" pal >/dev/null
start=$(date +%s.%N)
rc=$(SNES9X_HOST_AUDIO_FAIL=1 run "$T" "0:0;300:$L3R3;302:0;310:$UP;312:0;320:$CROSS;322:0" "" "$T/root/roms/pal.sfc")
end=$(date +%s.%N)
secs=$(python3 -c "print(round($end - $start, 2))")
expect "[ $rc = 0 ] && python3 -c 'import sys; sys.exit(0 if 5.0 <= $secs <= 9.0 else 1)'" "without sound output, 300 PAL frames still took ${secs}s (~6 s at 50 fps)"

echo "== 4. integer scale and scanlines from the settings file; load state with L2 + Down"
T=$(newroot t4)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
printf 'aspect=2\nscanlines=1\n' >>"$T/root/snes9x-ps5.ini"
rc=$(run "$T" "0:0;60:$(printf %x $((0x$L2 | 0x$UP)));62:0;80:$(printf %x $((0x$L2 | 0x$DOWN)));82:0;100:$L3R3;102:0;110:$UP;112:0;120:$CROSS;122:0" "50" "$T/root/roms/test.sfc")
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "$CHECK $T/dump/flip00050.ppm 445 540 0 0 0 >/dev/null" "integer 4x: black left of x=448"
expect "$CHECK $T/dump/flip00050.ppm 450 540 255 0 0 >/dev/null" "integer 4x: picture from x=448"
expect "$CHECK $T/dump/flip00050.ppm 960 95 127 0 0 >/dev/null" "scanline row (4th of each line) is darker"
expect "$CHECK $T/dump/flip00050.ppm 960 93 255 0 0 >/dev/null" "other rows full brightness"
expect "grep -q 'load state 0 .*: ok' $T/root/logs/boot.log" "L2 + Down loaded the state"

echo "== 5. no ROMs: the shelf explains where to put them; OPTIONS + Cross quits, Circle doesn't"
T=$(newroot t5)
rc=$(run "$T" "0:0;30:$OPTIONS;32:0;40:$CIRCLE;42:0;60:$OPTIONS;62:0;70:$CROSS;72:0" "20")
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "[ -f $T/dump/flip00020.ppm ]" "the empty shelf was shown"

echo "== 6. a zipped ROM; 60 Hz game paced by vsync keeps the sound fed"
T=$(newroot t6)
python3 tests/make_test_rom.py "$T/game.sfc" ntsc >/dev/null
python3 -c "import zipfile,sys; z=zipfile.ZipFile(sys.argv[1],'w',zipfile.ZIP_DEFLATED); z.write(sys.argv[2],'game.sfc'); z.close()" "$T/root/roms/game.zip" "$T/game.sfc"
start=$(date +%s.%N)
rc=$(SNES9X_HOST_REALTIME=1 run "$T" "0:0;300:$L3R3;302:0;310:$UP;312:0;320:$CROSS;322:0" "100" "$T/root/roms/game.zip")
end=$(date +%s.%N)
secs=$(python3 -c "print(round($end - $start, 2))")
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "$CHECK $T/dump/flip00100.ppm 960 540 255 0 0 >/dev/null" "the zipped game runs"
expect "python3 -c 'import sys; sys.exit(0 if 4.5 <= $secs <= 8.0 else 1)'" "300 frames at vsync took ${secs}s (~5 s at 60 Hz)"
u60=$(grep -o 'frame 60: .*underruns [0-9]*' "$T/root/logs/boot.log" | grep -o '[0-9]*$')
u240=$(grep -o 'frame 240: .*underruns [0-9]*' "$T/root/logs/boot.log" | grep -o '[0-9]*$')
under=$(( ${u240:-999} - ${u60:-0} ))
expect "[ $under -le 2 ]" "audio underruns between frames 60 and 240: $under"

echo "== 7. little video memory: 720p scan-out; memory busy at first: retries"
T=$(newroot t7)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
rc=$(SNES9X_HOST_DIRECT_MAX_MIB=12 run "$T" "0:0;100:$L3R3;102:0;110:$UP;112:0;120:$CROSS;122:0" "90" "$T/root/roms/test.sfc")
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "grep -q 'scan-out 1280x720' $T/root/logs/boot.log" "fell back to 1280x720"
expect "head -2 $T/dump/flip00090.ppm | grep -q '1280 720'" "the flips are 1280x720"
expect "$CHECK $T/dump/flip00090.ppm 640 360 255 0 0 >/dev/null" "game picture in the middle (720p)"
expect "$CHECK $T/dump/flip00090.ppm 100 360 0 0 0 >/dev/null" "4:3 border kept (720p)"
T=$(newroot t7b)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
rc=$(SNES9X_HOST_DIRECT_FAIL_FIRST=9 run "$T" "0:0;100:$L3R3;102:0;110:$UP;112:0;120:$CROSS;122:0" "" "$T/root/roms/test.sfc")
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "grep -q 'retrying (1)' $T/root/logs/boot.log && grep -q 'scan-out 1920x1080' $T/root/logs/boot.log" "retried, then got 1080p"

echo "== 8. Snes9xPS5.elf installs the app (icon and libc.prx included), stays as the helper, repairs"
T=$(newroot t8)
APP=$T/homebrew/PPSA99922
inst() { # dir -> runs the installer; it stays running as the helper when the port is free
	SNES9X_PS5_ROOT=$1/root SNES9X_PS5_HOMEBREW=$1/homebrew SNES9X_PS5_APPMETA=$1/appmeta ASAN_OPTIONS=detect_leaks=0 timeout 60 "$INSTALLER" >>"$1/inst.txt" 2>&1
}
waitfor() { for i in $(seq 1 50); do grep -q "$2" "$1" 2>/dev/null && return 0; sleep 0.1; done; return 1; }
stop_helpers() { pkill -f 'build/host/snes9x-ps5-(installer|helper)' 2>/dev/null; pkill -f 'received.elf' 2>/dev/null; sleep 0.3; }
stop_helpers
inst "$T" &
expect "waitfor $T/root/logs/installer.log 'listening on 127.0.0.1'" "the installer stays running as the helper"
expect "cmp -s $APP/sce_sys/icon0.png app/sce_sys/icon0.png" "icon0.png installed (the Snes9x PS5 icon)"
expect "cmp -s $APP/sce_sys/pic0.dds app/sce_sys/pic0.dds && cmp -s $APP/sce_sys/pic1.dds app/sce_sys/pic1.dds && cmp -s $APP/sce_sys/param.json app/sce_sys/param.json" "pic0.dds/pic1.dds (background) and param.json installed"
expect "cmp -s $APP/eboot.bin tests/fake-eboot.bin" "eboot.bin installed"
expect "cmp -s $APP/sce_module/libc.prx tests/fake-libc.prx" "sce_module/libc.prx installed"
expect "grep -q 'Snes9x PS5 $VER installed. Open it from the Snes9x PS5 icon' $T/inst.txt" "install notification says to open the icon"
expect "! ls $APP/*.part $APP/sce_sys/*.part $APP/sce_module/*.part 2>/dev/null | grep -q ." "no .part files left"
inst "$T"
expect "grep -q 'is up to date' $T/root/logs/installer.log && ! grep -q 'wrote' $T/root/logs/installer.log" "sent again: nothing rewritten"
expect "grep -q 'a helper is already running' $T/root/logs/installer.log" "sent again: the second copy leaves the helper to the first"
echo broken > $APP/sce_sys/icon0.png
inst "$T"
expect "cmp -s $APP/sce_sys/icon0.png app/sce_sys/icon0.png" "a damaged icon is put back"
# ShadowMountPlus registered the title with the old art (/user/appmeta/<title>): the installer brings it up to date
META=$T/appmeta/PPSA99922
mkdir -p "$META" && echo old > "$META/pic0.png" && echo old > "$META/icon0.png" && cp app/sce_sys/param.json "$META/"
echo old > "$APP/sce_sys/pic0.png"
inst "$T"
expect "cmp -s $META/pic0.dds app/sce_sys/pic0.dds && cmp -s $META/pic1.dds app/sce_sys/pic1.dds && cmp -s $META/icon0.png app/sce_sys/icon0.png" "appmeta gets the new background (pic0/pic1.dds) and icon"
expect "[ ! -f $META/pic0.png ] && [ ! -f $APP/sce_sys/pic0.png ]" "the old pic0.png is removed"
expect "grep -q 'Home screen art updated' $T/inst.txt" "the notification says the home screen art changed"
expect "grep -q 'updated to $VER' $T/inst.txt" "update notification"
# a new build is sent over the old one: the same folder is updated, nothing new appears for the home screen
echo older-build > "$APP/eboot.bin"
inst "$T"
expect "cmp -s $APP/eboot.bin tests/fake-eboot.bin && [ \"\$(ls $T/homebrew)\" = PPSA99922 ] && [ \"\$(ls $T/appmeta)\" = PPSA99922 ]" "a new build updates /data/homebrew/PPSA99922 in place: no second title folder"
expect "grep -c 'wrote' $T/root/logs/installer.log | grep -q '^1$' && grep -q 'wrote .*eboot.bin' $T/root/logs/installer.log && ! grep -q 'wrote .*param.json' $T/root/logs/installer.log" "only eboot.bin was rewritten; param.json (title, content ID, version) was left as it is"
stop_helpers
expect "[ \$(find $T -path '*PPSA99203*' | wc -l) = 0 ]" "nothing written for PS5SX2 (PPSA99203)"

echo "== 9. covers: download, git-symlink, name by CRC, your own cover first, 404 remembered"
T=$(newroot t9)
SRV=$T/srv/Named_Boxarts; mkdir -p "$SRV" "$T/root/covers"
python3 - "$SRV" "$T/root/covers" <<'PY'
import sys
from PIL import Image
srv, covers = sys.argv[1], sys.argv[2]
Image.new('RGB', (512, 357), (255, 0, 0)).save(srv + '/Super Mario World (USA).png')
Image.new('RGB', (512, 357), (0, 255, 0)).save(srv + '/Donkey Kong Country (USA).png')
open(srv + '/Donkey Kong Country (USA) (Rev 2).png', 'w').write('Donkey Kong Country (USA).png')
Image.new('RGB', (512, 357), (255, 255, 0)).save(srv + '/Final Fantasy III (USA).png')
Image.new('RGB', (360, 512), (0, 0, 255)).save(covers + '/Final Fantasy III (USA).png')
PY
for n in "Super Mario World (USA)" "Chrono Trigger (USA)" "Final Fantasy III (USA)"; do python3 tests/make_test_rom.py "$T/root/roms/$n.sfc" ntsc >/dev/null; done
python3 tests/make_test_rom.py "$T/root/roms/dkc.sfc" ntsc >/dev/null
python3 tests/forge_crc.py "$T/root/roms/dkc.sfc" $(grep -P "\tDonkey Kong Country \(USA\) \(Rev 2\)$" frontend/data/snes-nointro.tsv | cut -f1) >/dev/null
PORT=18080
(cd "$T/srv" && exec python3 -m http.server $PORT --bind 127.0.0.1 >/dev/null 2>&1) &
SRVPID=$!
sleep 1
# shelf order: Chrono Trigger, Donkey Kong Country, Final Fantasy III, Super Mario World
RIGHT=20
rc=$(OFFLINE= COVER_URL="http://127.0.0.1:$PORT/Named_Boxarts/\${name}.png" SNES9X_HOST_REALTIME=1 run "$T" \
	"0:0;180:$RIGHT;182:0;230:$RIGHT;232:0;280:$RIGHT;282:0;330:$OPTIONS;332:0;340:$CROSS;342:0" "170,220,270,320")
kill $SRVPID 2>/dev/null
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "grep -q 'dkc.sfc -> \"Donkey Kong Country (USA) (Rev 2)\" (by CRC)' $T/root/logs/boot.log" "dkc.sfc named by its CRC"
expect "[ -f '$T/root/covers/Super Mario World (USA).png' ]" "a cover was downloaded into the cache"
expect "[ -f '$T/root/covers/Chrono Trigger (USA).missing' ]" "a 404 is remembered (.missing)"
expect "grep -q 'is a link to Donkey Kong Country (USA).png' $T/root/logs/boot.log" "a git-symlink cover is followed"
expect "! grep -q 'GET .*Final%20Fantasy' $T/root/logs/boot.log" "your own cover: nothing downloaded for it"
expect "! $CHECK $T/dump/flip00170.ppm 960 420 255 0 0 >/dev/null 2>&1 && ! $CHECK $T/dump/flip00170.ppm 960 420 0 255 0 >/dev/null 2>&1" "no cover online: a placeholder card"
expect "$CHECK $T/dump/flip00220.ppm 960 420 0 255 0 >/dev/null" "Donkey Kong Country shows the linked (green) cover"
expect "$CHECK $T/dump/flip00270.ppm 960 420 0 0 255 >/dev/null" "Final Fantasy III shows your own (blue) cover, not the server's"
expect "$CHECK $T/dump/flip00320.ppm 960 420 255 0 0 >/dev/null" "Super Mario World shows the downloaded (red) cover"

echo "== 9b. covers for fan translations: the ROM's CRC, its words, and its header each find the Japanese art"
T=$(newroot t9b)
SRV=$T/srv/Named_Boxarts; mkdir -p "$SRV" "$T/root/covers"
python3 - "$SRV" <<'PY'
import sys
from PIL import Image
for name in ("Dai-4-ji Super Robot Taisen (Japan)", "Super Robot Taisen EX (Japan)", "Zelda no Densetsu - Kamigami no Triforce (Japan)"):
    Image.new('RGB', (512, 357), (255, 0, 0)).save(sys.argv[1] + "/" + name + ".png")
PY
# a file name that says nothing, forged to the CRC the extra table gives to "Super Robot Wars 4 T-Eng (2026)(Aeon Genesis)"
python3 tests/make_test_rom.py "$T/root/roms/game1.sfc" ntsc >/dev/null
python3 tests/forge_crc.py "$T/root/roms/game1.sfc" 72BBACCA >/dev/null
# a translator's name: the same words as the art
python3 tests/make_test_rom.py "$T/root/roms/Super Robot Wars EX (English).sfc" ntsc >/dev/null
# a name that says nothing, a header that does (the title is at $7FC0 of this ROM)
python3 tests/make_test_rom.py "$T/root/roms/mystery.sfc" ntsc >/dev/null
python3 - "$T/root/roms/mystery.sfc" <<'PY'
import sys
path = sys.argv[1]
rom = bytearray(open(path, 'rb').read())
rom[0x7FC0:0x7FD5] = b"ZELDANODENSETSU".ljust(21, b" ")
open(path, 'wb').write(rom)
PY
PORT=18082
(cd "$T/srv" && exec python3 -m http.server $PORT --bind 127.0.0.1 >/dev/null 2>&1) &
SRVPID=$!
sleep 1
rc=$(OFFLINE= COVER_URL="http://127.0.0.1:$PORT/Named_Boxarts/\${name}.png" SNES9X_HOST_REALTIME=1 run "$T" \
	"0:0;300:$OPTIONS;302:0;310:$CROSS;312:0" "")
kill $SRVPID 2>/dev/null
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "grep -q 'game1.sfc -> \"\"' $T/root/logs/boot.log" "game1.sfc: no name from its file name or the No-Intro table"
expect "[ -f '$T/root/covers/Dai-4-ji Super Robot Taisen (Japan).png' ]" "the CRC of a translation finds the Japanese art"
expect "[ -f '$T/root/covers/Super Robot Taisen EX (Japan).png' ]" "Super Robot Wars EX (English) finds its Japanese art by its words"
expect "[ -f '$T/root/covers/Zelda no Densetsu - Kamigami no Triforce (Japan).png' ]" "a header title finds its art"

echo "== 9c. covers a database has and libretro-thumbnails has not: found by the ROM's CRC or by its name's words"
T=$(newroot t9c)
mkdir -p "$T/srv/hasheous" "$T/srv/tgdb" "$T/srv/Named_Boxarts" "$T/root/covers"
python3 - "$T/srv" <<'PY'
import sys
from PIL import Image
# hasheous.org/api/v1/images/<id> has no file extension; TheGamesDB's is <id>-1.jpg
Image.new('RGB', (300, 400), (0, 255, 0)).save(sys.argv[1] + "/hasheous/AF768536EEED4254A29FE3F540CE879677D5FE1D", "PNG")
Image.new('RGB', (300, 400), (0, 0, 255)).save(sys.argv[1] + "/tgdb/27252-1.jpg", "JPEG")
PY
# a name that says nothing, the CRC of a dump the table has (data/snes-db-art.tsv: Aladdin 2000)
python3 tests/make_test_rom.py "$T/root/roms/mystery pirate.sfc" ntsc >/dev/null
python3 tests/forge_crc.py "$T/root/roms/mystery pirate.sfc" 752A25D3 >/dev/null
# the game's words (a database has "King of Fighters 2000, The"); and one no database lists
python3 tests/make_test_rom.py "$T/root/roms/King of Fighters 2000.sfc" ntsc >/dev/null
python3 tests/make_test_rom.py "$T/root/roms/Street Fighter III - Super Version.sfc" ntsc >/dev/null
PORT=18083
(cd "$T/srv" && exec python3 -m http.server $PORT --bind 127.0.0.1 >"$T/srv.log" 2>&1) &
SRVPID=$!
sleep 1
rc=$(OFFLINE= COVER_URL="http://127.0.0.1:$PORT/Named_Boxarts/\${name}.png" SNES9X_DBART_HASHEOUS="http://127.0.0.1:$PORT/hasheous/" \
	SNES9X_DBART_THEGAMESDB="http://127.0.0.1:$PORT/tgdb/" SNES9X_HOST_REALTIME=1 run "$T" "0:0;300:$OPTIONS;302:0;310:$CROSS;312:0" "")
kill $SRVPID 2>/dev/null
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "[ -n \"\$(find $T/root/covers -name '*.png' -size +100c | grep -e mystery -e Aladdin)\" ]" "the CRC of a dump the table has finds its cover (hasheous.org)"
is_jpeg() { [ "$(head -c 2 "$1" | od -An -tx1 | tr -d ' \n')" = ffd8 ]; }
expect "[ -f '$T/root/covers/King of Fighters 2000.png' ] && is_jpeg '$T/root/covers/King of Fighters 2000.png'" "the words of a name find its cover (TheGamesDB, a JPEG)"
expect "[ ! -e '$T/root/covers/Street Fighter III - Super Version.png' ]" "a game no database lists gets no cover"
expect "! grep '/hasheous/\|/tgdb/' $T/srv.log | grep -v 'AF768536EEED4254A29FE3F540CE879677D5FE1D\|27252-1.jpg' | grep -q ." "and nothing else is asked of either database"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"

echo "== 10. offline: no download is tried, the shelf still works"
T=$(newroot t10)
python3 tests/make_test_rom.py "$T/root/roms/Super Mario World (USA).sfc" ntsc >/dev/null
rc=$(run "$T" "0:0;30:$OPTIONS;32:0;40:$CROSS;42:0" "20")
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "grep -q 'not connected' $T/root/logs/boot.log && ! grep -q 'GET ' $T/root/logs/boot.log" "no request made without a network"

echo "== 11. the pad is shared with the system (handle 0x809b0081, as on the console)"
T=$(newroot t11)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
rc=$(SNES9X_HOST_PAD_SHARED=1 SNES9X_HOST_REALTIME=1 run "$T" "0:0;100:$CROSS;140:0;300:$L3R3;302:0;310:$UP;312:0;320:$CROSS;322:0" "130" "$T/root/roms/test.sfc")
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "grep -q 'using 809b0081 (shared with the system)' $T/root/logs/boot.log" "the system's handle is used"
expect "[ \$(grep -c 'scePadOpen' $T/root/logs/boot.log) = 1 ]" "opened once, not every 2 seconds"
expect "$CHECK $T/dump/flip00130.ppm 960 540 0 255 0 >/dev/null" "its buttons reach the game (Cross -> green)"

echo "== 12. the app asks the helper to let it out of the sandbox"
T=$(newroot t12)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
QUIT="0:0;30:$L3R3;32:0;40:$UP;42:0;50:$CROSS;52:0"
SNES9X_PS5_ROOT=$T/hroot ASAN_OPTIONS=detect_leaks=0 timeout 60 "$HELPER" >"$T/helper.txt" 2>&1 &
HPID=$!
waitfor "$T/hroot/logs/helper.log" "listening" || sleep 1
rc=$(run "$T" "$QUIT" "" "$T/root/roms/test.sfc")
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "grep -q 'Snes9x helper (port [0-9]*): ret 0' $T/root/logs/boot.log" "the helper said yes"
expect "grep -q 'jailbreak: Snes9x helper' $T/root/logs/boot.log" "logged before /data was open, written to boot.log"
expect "grep -q 'letting it out' $T/hroot/logs/helper.log" "the helper let the app's process out"
stop_helpers
T=$(newroot t12b)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
SNES9X_HOST_JB_TITLE=PPSA99203 SNES9X_PS5_ROOT=$T/hroot ASAN_OPTIONS=detect_leaks=0 timeout 60 "$HELPER" >"$T/helper.txt" 2>&1 &
HPID=$!
waitfor "$T/hroot/logs/helper.log" "listening" || sleep 1
rc=$(run "$T" "$QUIT" "" "$T/root/roms/test.sfc")
expect "grep -q 'title PPSA99203 is not Snes9x PS5' $T/hroot/logs/helper.log" "the helper lets out no other title"
stop_helpers

echo "== 13. no helper running: the app hands its own helper to the ELF loader, then asks it"
T=$(newroot t13)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
python3 - "$SNES9X_ELFLDR_PORT" "$T" <<'PY' &
import os, socket, subprocess, sys
port, t = int(sys.argv[1]), sys.argv[2]
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(('127.0.0.1', port)); s.listen(1); s.settimeout(60)
c, _ = s.accept()
data = b''
while True:
    d = c.recv(65536)
    if not d: break
    data += d
path = t + '/received.elf'
open(path, 'wb').write(data); os.chmod(path, 0o755)
env = dict(os.environ, SNES9X_PS5_ROOT=t + '/hroot', ASAN_OPTIONS='detect_leaks=0')
p = subprocess.Popen(['timeout', '30', path], env=env, stdout=open(t + '/helper.txt', 'w'), stderr=subprocess.STDOUT)
open(t + '/helper.pid', 'w').write(str(p.pid))
PY
LPID=$!
sleep 0.5
rc=$(run "$T" "$QUIT" "" "$T/root/roms/test.sfc")
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "cmp -s $T/received.elf $HELPER" "the ELF loader got the helper built into the app"
expect "grep -q 'jailbreak: Snes9x helper (started by the app)' $T/root/logs/boot.log" "then the helper it started let it out"
wait $LPID 2>/dev/null
stop_helpers

echo "== 14. no /data even so: the screen says what to do; the screen busy at first: retries"
T=$(newroot t14)
rm -rf "$T/root" && echo "not a folder" >"$T/root" # the app can't create its folders there
rc=$(run "$T" "0:0;30:$CROSS;32:0" "20")
expect "[ $rc = 2 ]" "exit code 2 (got $rc)"
expect "grep -q 'no access to /data' $T/out.txt" "logged: no access to /data"
expect "[ -f $T/dump/flip00020.ppm ]" "a message was on the screen"
T=$(newroot t14b)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
rc=$(SNES9X_HOST_VIDEO_BUSY=3 run "$T" "$QUIT" "" "$T/root/roms/test.sfc")
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "[ \$(grep -c 'sceVideoOutOpen -> .*80290009' $T/root/logs/boot.log) = 3 ] && grep -q 'scan-out 1920x1080' $T/root/logs/boot.log" "VideoOut busy three times, then opened"
expect "grep -q 'splash screen hidden' $T/root/logs/boot.log" "the splash screen is hidden"

echo "== 15. covers in the background: the helper downloads them while the shelf runs; an older helper: the prefetch"
stop_helpers
T=$(newroot t15)
SRV=$T/srv/Named_Boxarts; mkdir -p "$SRV" "$T/root/covers"
python3 -c "from PIL import Image; Image.new('RGB',(512,357),(255,0,0)).save('$SRV/Super Mario World (USA).png')"
python3 tests/make_test_rom.py "$T/root/roms/Super Mario World (USA).sfc" ntsc >/dev/null
PORT=18081
# the server answers after 2 s, so the shelf shows the card first, then the cover
SERVER_DELAY=2 python3 tests/https_server.py "$T/srv" $PORT >/dev/null 2>&1 &
SRVPID=$!
SNES9X_PS5_ROOT=$T/root ASAN_OPTIONS=detect_leaks=0 timeout 120 "$HELPER" >"$T/helper.txt" 2>&1 &
waitfor "$T/root/logs/helper.log" "listening" || sleep 1
URL="http://127.0.0.1:$PORT/Named_Boxarts/\${name}.png"
rc=$(OFFLINE= COVER_URL="$URL" SNES9X_HOST_REALTIME=1 run "$T" "0:0;300:$OPTIONS;302:0;310:$CROSS;312:0" "20,280")
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "grep -q 'the helper downloads the covers while the app runs: nothing to wait for' $T/root/logs/boot.log && ! grep -q 'restarting' $T/root/logs/boot*.log" "the app starts at once: no download before /data, no restart"
expect "grep -q 'Super Mario World (USA).png' $T/root/covers/wanted.txt" "the missing cover goes to covers/wanted.txt"
expect "grep -q 'Super Mario World (USA).png -> 200' $T/root/logs/helper.log && cmp -s '$T/root/covers/Super Mario World (USA).png' '$SRV/Super Mario World (USA).png'" "the helper downloaded it into covers/"
expect "! $CHECK $T/dump/flip00020.ppm 960 420 255 0 0 >/dev/null 2>&1 && $CHECK $T/dump/flip00280.ppm 960 420 255 0 0 >/dev/null" "the shelf showed its card, then the cover once it landed"
expect "grep -q '^0 1 idle' $T/root/covers/progress.txt" "covers/progress.txt: nothing left, 1 fetched"
kill $SRVPID 2>/dev/null
stop_helpers
# an older helper (2.1's protocol: the list without "covers: background"): the prefetch before /data, as before
T=$(newroot t15b)
mkdir -p "$T/srv/Named_Boxarts" "$T/root/covers"
cp "$SRV/Super Mario World (USA).png" "$T/srv/Named_Boxarts/"
python3 tests/make_test_rom.py "$T/root/roms/Super Mario World (USA).sfc" ntsc >/dev/null
(cd "$T/srv" && exec python3 -m http.server $PORT --bind 127.0.0.1 >/dev/null 2>&1) &
SRVPID=$!
printf 'Super Mario World (USA).png\thttp://127.0.0.1:%s/Named_Boxarts/Super%%20Mario%%20World%%20%%28USA%%29.png\n' $PORT >"$T/wanted.txt"
python3 - "$SNES9X_HELPER_PORT" "$T/wanted.txt" <<'PY' &
import socket, struct, sys, time
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(('127.0.0.1', int(sys.argv[1]))); s.listen(4); s.settimeout(60)
text = open(sys.argv[2], 'rb').read()
end = time.time() + 60
while time.time() < end:
    try:
        c, _ = s.accept()
    except OSError:
        break
    req = b''
    while len(req) < 0xA10:
        d = c.recv(0xA10 - len(req))
        if not d: break
        req += d
    if len(req) == 0xA10:
        magic, cmd, pid, ret = struct.unpack_from('<IiiI', req, 0)
        out = bytearray(req)
        if cmd == 6:
            struct.pack_into('<i', out, 12, len(text)); c.sendall(bytes(out) + text)
        elif cmd == 5:
            struct.pack_into('<i', out, 12, 0); out[16:18] = b'ok'; c.sendall(bytes(out))
    c.close()
PY
OLDPID=$!
sleep 0.5
rc=$(OFFLINE= COVER_URL="$URL" run "$T" "0:0;30:$OPTIONS;32:0;40:$CROSS;42:0" "")
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "grep -q '\[prefetch\] 1 of 1 fetched' $T/root/logs/boot.log && cmp -s '$T/root/covers/Super Mario World (USA).png' '$SRV/Super Mario World (USA).png'" "an older helper: the cover is prefetched before /data and saved"
kill $OLDPID $SRVPID 2>/dev/null
stop_helpers

echo "== 16. CRT shaders: CRT Easymode style by default, every shader draws, the choice is kept"
# (Up held for one flip only: under a slow shader (the host's sanitizer build), the pause menu redraws the game through it
# at every flip, two flips pass the key repeat's 0.4 s and Up would move twice)
QUITAT() { echo "$1:$L3R3;$(($1 + 5)):0;$(($1 + 20)):$UP;$(($1 + 21)):0;$(($1 + 30)):$CROSS;$(($1 + 31)):0"; }
SHADERS=("Off" "CRT Easymode style" "crt-lottes" "crt-lottes-fast" "crt-1tap" "crt-2tap" "crt-hyllian-fast" "crt-nobody" "newpixie-mini" "crt-blurPi-sharp" "crt-blurPi-soft" "monoCRT" "ScaleFX + rAA + AA style")
T=$(newroot t16)
rm -f "$T/root/snes9x-ps5.ini" # a first start: no settings file yet
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
rc=$(run "$T" "0:0;100:$CROSS;140:0;$(QUITAT 160)" "90,130" "$T/root/roms/test.sfc")
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "grep -q 'shader CRT Easymode style' $T/root/logs/boot.log" "a first start draws the game through CRT Easymode style"
expect "python3 - $T/dump/flip00090.ppm <<'PY'
import sys
d = open(sys.argv[1], 'rb').read().split(b'\n', 3)
w, h = map(int, d[1].split()); px = d[3]
R = lambda x, y: px[(y * w + x) * 3]
col = [R(960, y) for y in range(400, 460)] # down the middle: scanlines
row = [R(x, 540) for x in range(900, 960)] # across: the aperture grille
sys.exit(0 if max(col) > 150 and min(col) < 0.9 * max(col) and len(set(row)) > 1 else 1)
PY" "scanlines and a phosphor mask on the red picture"
expect "python3 -c \"import sys; d=open('$T/dump/flip00130.ppm','rb').read().split(b'\\n',3); w=int(d[1].split()[0]); p=d[3]; sys.exit(0 if max(p[(y*w+960)*3+1] for y in range(520,560)) > 150 else 1)\"" "Cross -> green through the shader"
expect "grep -q 'shader [0-9.]* ms' $T/root/logs/boot.log" "the shader's drawing time is logged"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"
for s in $(seq 1 12); do
	T=$(newroot t16s$s)
	echo "shader=$s" >"$T/root/snes9x-ps5.ini"
	python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
	rc=$(run "$T" "0:0;$(QUITAT 100)" "90" "$T/root/roms/test.sfc")
	expect "[ $rc = 0 ] && grep -q 'shader ${SHADERS[$s]} ->' $T/root/logs/boot.log && python3 -c \"import sys; d=open('$T/dump/flip00090.ppm','rb').read().split(b'\\n',3); w=int(d[1].split()[0]); p=d[3]; sys.exit(0 if max(p[(y*w+960)*3] for y in range(500,580)) > 60 else 1)\"" "${SHADERS[$s]} draws the picture"
	expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "${SHADERS[$s]}: no sanitizer reports"
done
# ScaleFX keeps the picture's own colours: a flat red screen stays exactly red (no scanlines, no mask, no blur)
expect "$CHECK $T/../t16s12/dump/flip00090.ppm 960 540 255 0 0 2 >/dev/null && $CHECK $T/../t16s12/dump/flip00090.ppm 250 100 255 0 0 2 >/dev/null" "ScaleFX + rAA + AA style: a flat colour stays exactly that colour"
T=$(newroot t16m)
python3 tests/make_test_rom.py "$T/root/roms/Alpha (USA).sfc" ntsc >/dev/null
# Triangle -> settings, the first row is Shader: Right three times -> crt-lottes-fast; Circle -> back; Options + Cross -> quit
TRIANGLE=1000; RIGHT=20
rc=$(run "$T" "0:0;30:$TRIANGLE;32:0;40:$RIGHT;42:0;46:$RIGHT;48:0;52:$RIGHT;54:0;60:$CIRCLE;62:0;70:$OPTIONS;72:0;80:$CROSS;82:0" "50")
expect "grep -q '^shader=3$' $T/root/snes9x-ps5.ini" "the settings screen's Shader row is saved (shader=0 -> 3)"
# in a game: L3 + R3, Down seven times (Save, Load, Slot, Cheats, Shortcuts, Netplay, Shader), Right -> CRT Easymode style
T=$(newroot t16p)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
rc=$(run "$T" "0:0;60:$L3R3;65:0;80:$DOWN;82:0;86:$DOWN;88:0;92:$DOWN;94:0;98:$DOWN;100:0;104:$DOWN;106:0;110:$DOWN;112:0;116:$DOWN;118:0;126:$RIGHT;128:0;136:$CIRCLE;138:0;$(QUITAT 200)" "" "$T/root/roms/test.sfc")
expect "[ $rc = 0 ] && grep -q '^shader=1$' $T/root/snes9x-ps5.ini" "the pause menu's Shader row changes it in the game (saved)"
expect "grep -q 'shader CRT Easymode style' $T/root/logs/boot.log && [ \$(grep -c '\[video\] picture' $T/root/logs/boot.log) -le 4 ]" "the game is drawn through it; the menu doesn't flood boot.log"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"

echo "== 17. MSU-1: a patched ROM plays its CD-quality track (files beside it, or a .msu1 pack); without them, silence"
msu_pcm() { python3 -c "
import struct,sys
pcm=b''.join(struct.pack('<hh',v,v) for v in (4000 if (i//50)%2 else -4000 for i in range(44100)))
open(sys.argv[1],'wb').write(b'MSU1'+struct.pack('<I',0)+pcm)" "$1"; }
msu_run() { # dir -> the last "non-zero samples" count of the host's audio output
	SNES9X_HOST_AUDIO_STATS=1 run "$1" "0:0;300:$L3R3;305:0;320:$UP;322:0;330:$CROSS;332:0" "" "$1/root/roms/Sub/Msu Test.sfc" >/dev/null
	grep '\[host\] audio' "$1/out.txt" | tail -1 | sed 's/.*played, \([0-9]*\) non-zero.*/\1/'
}
T=$(newroot t17)
mkdir -p "$T/root/roms/Sub"
python3 tests/make_test_rom.py "$T/root/roms/Sub/Msu Test.sfc" msu >/dev/null
: >"$T/root/roms/Sub/Msu Test.msu"
msu_pcm "$T/root/roms/Sub/Msu Test-1.pcm"
n=$(msu_run "$T")
expect "grep -q 'Using msu file .*/roms/Sub/Msu Test.msu' $T/out.txt" "the .msu beside the ROM (in a subfolder, a name with a space) is found"
expect "[ \"${n:-0}\" -gt 100000 ]" "track 1 reaches the console's audio output (${n:-0} non-zero samples)"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"
T=$(newroot t17z)
mkdir -p "$T/root/roms/Sub"
python3 tests/make_test_rom.py "$T/root/roms/Sub/Msu Test.sfc" msu >/dev/null
msu_pcm "$T/track.pcm"
python3 -c "import zipfile,sys; z=zipfile.ZipFile(sys.argv[1],'w'); z.writestr('Msu Test.msu',b''); z.write(sys.argv[2],'Msu Test-1.pcm'); z.close()" "$T/root/roms/Sub/Msu Test.msu1" "$T/track.pcm"
n=$(msu_run "$T")
expect "[ \"${n:-0}\" -gt 100000 ]" "a .msu1 pack (zip) beside the ROM plays too (${n:-0} non-zero samples)"
T=$(newroot t17n)
mkdir -p "$T/root/roms/Sub"
python3 tests/make_test_rom.py "$T/root/roms/Sub/Msu Test.sfc" msu >/dev/null
n=$(msu_run "$T")
expect "[ \"${n:-1}\" -eq 0 ]" "without the MSU-1 files the same ROM is silent (${n:-?} non-zero samples)"
# 2.13: a track picked and not playing when a state is saved: after the state's load, a play command alone plays it (the
# load opens it again, as a quick load does: netplay loads both ways, and two consoles must play the same). With
# run-ahead (a quick load every frame) the track picked stays open too, track 0 included (picked first after a reset,
# its place was 0, inside the file's header, and taken for no track picked)
msu_stop() { # dir pad -> the last "non-zero samples" count
	SNES9X_HOST_AUDIO_STATS=1 run "$1" "$2" "" "$1/root/roms/Msu Stop.sfc" >/dev/null
	grep '\[host\] audio' "$1/out.txt" | tail -1 | sed 's/.*played, \([0-9]*\) non-zero.*/\1/'
}
QUIT17="330:$L3R3;335:0;350:$UP;352:0;360:$CROSS;362:0"
for v in load none ahead ahead0; do
	T=$(newroot t17s$v)
	rom=msustop; track=1; [ $v = ahead0 ] && rom=msustop0 && track=0
	python3 tests/make_test_rom.py "$T/root/roms/Msu Stop.sfc" $rom >/dev/null
	: >"$T/root/roms/Msu Stop.msu"
	msu_pcm "$T/root/roms/Msu Stop-$track.pcm"
	case $v in
		load) pad="0:0;60:110;62:0;120:140;122:0;180:$CROSS;300:0;$QUIT17" ;; # L2 + Up, L2 + Down, then B
		none) pad="0:0;$QUIT17" ;;
		*) printf 'run_ahead=1\n' >>"$T/root/snes9x-ps5.ini"; pad="0:0;180:$CROSS;300:0;$QUIT17" ;;
	esac
	eval "n_$v=\$(msu_stop \"$T\" \"$pad\")"
done
expect "grep -q 'load state 0 .*: ok' $(dirname $T)/t17sload/root/logs/boot.log && [ \"${n_load:-0}\" -gt 20000 ] && [ \"${n_none:-1}\" -eq 0 ]" "a track picked but not playing in a state: after its load, B's play command plays it (${n_load:-0} non-zero samples; ${n_none:-?} without B)"
expect "grep -q 'run-ahead ready' $(dirname $T)/t17sahead/root/logs/boot.log && grep -q 'run-ahead ready' $(dirname $T)/t17sahead0/root/logs/boot.log && ! grep -q 'run-ahead: off' $(dirname $T)/t17sahead/root/logs/boot.log $(dirname $T)/t17sahead0/root/logs/boot.log && [ \"${n_ahead:-0}\" -gt 20000 ] && [ \"${n_ahead0:-0}\" -gt 20000 ]" "with run-ahead, the track picked (1, and 0) plays on B's play command (${n_ahead:-0} and ${n_ahead0:-0} non-zero samples)"

echo "== 18. debug logs off: nothing written (app and helper), earlier logs kept; the setting switches them at once"
TRIANGLE=1000
SHELFQUIT_AT() { echo "$1:$OPTIONS;$(($1 + 2)):0;$(($1 + 10)):$CROSS;$(($1 + 12)):0"; }
T=$(newroot t18)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
echo "debug_logs=0" >>"$T/root/snes9x-ps5.ini"
mkdir -p "$T/root/logs" && echo "OLD RUN" >"$T/root/logs/boot.log"
rc=$(run "$T" "0:0;100:$L3R3;105:0;120:$UP;122:0;130:$CROSS;132:0" "90" "$T/root/roms/test.sfc")
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "$CHECK $T/dump/flip00090.ppm 960 540 255 0 0 >/dev/null" "the game runs"
expect "[ \"\$(cat $T/root/logs/boot.log)\" = 'OLD RUN' ] && [ ! -e $T/root/logs/boot.prev.log ]" "the earlier boot.log is kept as it was, nothing new written"
expect "! grep -q '^\[snes9x-ps5' $T/out.txt" "nothing on stdout either"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"
# the default (2.6.1): no debug_logs key and no test override -> nothing written, and the settings file says 0
T=$(newroot t18z)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
rc=$(SNES9X_LOGS_DEFAULT= run "$T" "0:0;100:$L3R3;105:0;120:$UP;122:0;130:$CROSS;132:0" "90" "$T/root/roms/test.sfc")
expect "[ $rc = 0 ] && $CHECK $T/dump/flip00090.ppm 960 540 255 0 0 >/dev/null" "the game runs"
expect "[ ! -e $T/root/logs/boot.log ] && ! grep -q '^\[snes9x-ps5' $T/out.txt" "debug logs off by default: no boot.log, nothing on stdout"
expect "grep -q '^debug_logs=0' $T/root/snes9x-ps5.ini" "the settings file has debug_logs=0"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"
# Settings (Triangle) -> Debug logs (Up eight times from Shader: Back, RetroAchievements, Download all borders, Repair missing covers, Controller shortcuts, Network shares, Updates, Debug logs) -> Off
T=$(newroot t18b)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
rc=$(run "$T" "0:0;30:$TRIANGLE;32:0;45:$UP;47:0;50:$UP;52:0;60:$UP;62:0;70:$UP;72:0;80:$UP;82:0;90:$UP;92:0;100:$UP;102:0;110:$UP;112:0;120:$CROSS;122:0;140:$CIRCLE;142:0;$(SHELFQUIT_AT 170)" "")
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "grep -q '^debug_logs=0' $T/root/snes9x-ps5.ini" "Debug logs Off saved"
expect "tail -1 $T/root/logs/boot.log | grep -q 'debug logs turned off'" "the last line of boot.log says the logs were turned off"
# and back on: logging starts again in the same boot.log
T=$(newroot t18c)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
echo "debug_logs=0" >>"$T/root/snes9x-ps5.ini"
rc=$(run "$T" "0:0;30:$TRIANGLE;32:0;45:$UP;47:0;50:$UP;52:0;60:$UP;62:0;70:$UP;72:0;80:$UP;82:0;90:$UP;92:0;100:$UP;102:0;110:$UP;112:0;120:$CROSS;122:0;140:$CIRCLE;142:0;$(SHELFQUIT_AT 170)" "")
expect "grep -q '^debug_logs=1' $T/root/snes9x-ps5.ini" "Debug logs On saved"
expect "head -1 $T/root/logs/boot.log | grep -q 'debug logs turned on'" "boot.log starts at the switch (nothing from before it)"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"
# the helper follows the setting too
stop_helpers
T=$(newroot t18d)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
mkdir -p "$T/hroot" && echo "debug_logs=0" >"$T/hroot/snes9x-ps5.ini"
SNES9X_PS5_ROOT=$T/hroot ASAN_OPTIONS=detect_leaks=0 timeout 60 "$HELPER" >"$T/helper.txt" 2>&1 &
sleep 1.5
rc=$(run "$T" "0:0;30:$L3R3;32:0;40:$UP;42:0;50:$CROSS;52:0" "" "$T/root/roms/test.sfc")
expect "grep -q 'Snes9x helper (port [0-9]*): ret 0' $T/root/logs/boot.log" "the helper still lets the app out"
expect "[ ! -e $T/hroot/logs/helper.log ] && ! grep -q 'helper\]' $T/helper.txt" "with debug logs off the helper writes no log"
stop_helpers

echo "== 19. audit: the helper refuses unknown titles and slow clients; saves and states survive a failed write;"
echo "       Resume doesn't press B; odd library files; 720p edges; Square never loses a cover"
SQUARE=8000; RIGHT=20
waitfor() { for i in $(seq 1 50); do grep -q "$2" "$1" 2>/dev/null && return 0; sleep 0.1; done; return 1; }
stop_helpers() { pkill -f 'build/host/snes9x-ps5-(installer|helper)' 2>/dev/null; pkill -f 'received.elf' 2>/dev/null; sleep 0.3; }
stop_helpers
# a process whose title can't be read is not let out (fail closed)
T=$(newroot t19)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
SNES9X_HOST_JB_TITLE= SNES9X_PS5_ROOT=$T/hroot ASAN_OPTIONS=detect_leaks=0 timeout 60 "$HELPER" >"$T/helper.txt" 2>&1 &
waitfor "$T/hroot/logs/helper.log" "listening" || sleep 1
rc=$(run "$T" "0:0;30:$L3R3;32:0;40:$UP;42:0;50:$CROSS;52:0" "" "$T/root/roms/test.sfc")
expect "grep -q 'title unknown: not Snes9x PS5' $T/hroot/logs/helper.log && ! grep -q 'letting it out' $T/hroot/logs/helper.log" "a process of unknown title is refused (fail closed)"
stop_helpers
# a client sending one byte a second doesn't hold the helper
T=$(newroot t19b)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
SNES9X_PS5_ROOT=$T/hroot ASAN_OPTIONS=detect_leaks=0 timeout 60 "$HELPER" >"$T/helper.txt" 2>&1 &
waitfor "$T/hroot/logs/helper.log" "listening" || sleep 1
python3 - "$SNES9X_HELPER_PORT" <<'PY' &
import socket, sys, time
s = socket.create_connection(('127.0.0.1', int(sys.argv[1])))
try:
    for i in range(20):
        s.send(b'x'); time.sleep(1)
except OSError:
    pass
PY
DRIP=$!
sleep 0.5
start=$(date +%s)
rc=$(run "$T" "0:0;30:$L3R3;32:0;40:$UP;42:0;50:$CROSS;52:0" "" "$T/root/roms/test.sfc")
secs=$(( $(date +%s) - start ))
expect "grep -q 'Snes9x helper (port [0-9]*): ret 0' $T/root/logs/boot.log && [ $secs -lt 15 ]" "with a slow client connected, the app is still let out at once (${secs}s)"
kill $DRIP 2>/dev/null
stop_helpers
# covers/wanted.txt as a symbolic link: not followed
T=$(newroot t19c)
mkdir -p "$T/hroot/covers"
echo "secret" >"$T/secret.txt"
ln -s "$T/secret.txt" "$T/hroot/covers/wanted.txt"
SNES9X_PS5_ROOT=$T/hroot ASAN_OPTIONS=detect_leaks=0 timeout 60 "$HELPER" >"$T/helper.txt" 2>&1 &
waitfor "$T/hroot/logs/helper.log" "listening" || sleep 1
python3 - "$SNES9X_HELPER_PORT" "$T/answer.bin" <<'PY'
import socket, struct, sys
s = socket.create_connection(('127.0.0.1', int(sys.argv[1])))
req = bytearray(0xA10)
struct.pack_into('<IiI', req, 0, 0xDEADBEEF, 6, 1234)
s.sendall(req)
data = b''
while True:
    d = s.recv(65536)
    if not d: break
    data += d
open(sys.argv[2], 'wb').write(data)
PY
expect "! grep -q secret $T/answer.bin" "a wanted.txt that is a symbolic link is not followed"
stop_helpers
# battery save: written; then a write that fails (full disk: files limited to 1 KiB) leaves it as it was
T=$(newroot t19d)
python3 tests/make_test_rom.py "$T/root/roms/save.sfc" sram >/dev/null
QUIT="0:0;100:$L3R3;102:0;110:$UP;112:0;120:$CROSS;122:0"
rc=$(run "$T" "$QUIT" "" "$T/root/roms/save.sfc")
S=$T/root/saves/save.srm
expect "[ \"\$(stat -c %s $S 2>/dev/null)\" = 2048 ] && [ \"\$(head -c1 $S | od -An -tx1 | tr -d ' ')\" = 42 ] && [ ! -e $S.part ]" "the battery save holds what the game wrote (2 KiB, \$42)"
python3 tests/make_test_rom.py "$T/root/roms/save.sfc" sram2 >/dev/null
rc=$( (ulimit -f 1; trap '' XFSZ; run "$T" "$QUIT" "" "$T/root/roms/save.sfc") )
expect "[ \"\$(stat -c %s $S 2>/dev/null)\" = 2048 ] && [ \"\$(head -c1 $S | od -An -tx1 | tr -d ' ')\" = 42 ]" "a battery save that can't be written whole leaves the old one intact"
expect "[ ! -e $S.part ]" "and no .part is left behind"
# a state: saved; then a failed save keeps the slot's old state
T=$(newroot t19e)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
L2UP=$(printf %x $((0x$L2 | 0x$UP)))
rc=$(run "$T" "0:0;60:$L2UP;62:0;100:$L3R3;102:0;110:$UP;112:0;120:$CROSS;122:0" "" "$T/root/roms/test.sfc")
cp "$T/root/states/test.000" "$T/state.before"
rc=$( (ulimit -f 2; trap '' XFSZ; run "$T" "0:0;90:$L2UP;92:0;100:$L3R3;102:0;110:$UP;112:0;120:$CROSS;122:0" "" "$T/root/roms/test.sfc") )
expect "cmp -s $T/root/states/test.000 $T/state.before && [ ! -e $T/root/states/test.000.part ]" "a state that can't be written whole leaves the slot's old state intact"
rc=$(run "$T" "0:0;60:$(printf %x $((0x$L2 | 0x$DOWN)));62:0;100:$L3R3;102:0;110:$UP;112:0;120:$CROSS;122:0" "" "$T/root/roms/test.sfc")
expect "grep -q 'load state 0 .*: ok' $T/root/logs/boot.log" "and it still loads"
# Resume with Cross: while Cross is still held the game doesn't see B (the picture stays red)
T=$(newroot t19f)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
rc=$(run "$T" "0:0;100:$L3R3;102:0;120:$CROSS;200:0;250:$L3R3;252:0;260:$UP;262:0;270:$CROSS;272:0" "190" "$T/root/roms/test.sfc")
expect "[ $rc = 0 ] && $CHECK $T/dump/flip00190.ppm 960 540 255 0 0 >/dev/null" "Cross held after Resume doesn't reach the game"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"
# the library: a FIFO doesn't hang the scan; a zip entry name of 600 characters; deleted ROMs leave the CRC cache
T=$(newroot t19g)
mkfifo "$T/root/roms/pipe.sfc"
python3 tests/make_test_rom.py "$T/root/roms/a.sfc" ntsc >/dev/null
python3 tests/make_test_rom.py "$T/root/roms/b.sfc" pal >/dev/null
python3 - "$T/root/roms/long.zip" "$T/root/roms/a.sfc" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], 'w') as z:
    z.writestr('x' * 600 + '.txt', b'\0' * 1024)
    z.write(sys.argv[2], 'inner.sfc')
PY
SHELFQUIT="0:0;30:$OPTIONS;32:0;40:$CROSS;42:0"
rc=$(run "$T" "$SHELFQUIT" "")
expect "[ $rc = 0 ] && ! grep -q 'pipe.sfc' $T/root/logs/boot.log" "a FIFO doesn't hang the shelf, and isn't listed"
expect "grep -q 'long.zip ->' $T/root/logs/boot.log" "a zip with a 600-character entry name is still listed"
expect "grep -q '/b.sfc' $T/root/covers/crc-cache.txt" "the CRC cache holds b.sfc"
rm -f "$T/root/roms/b.sfc"
rc=$(run "$T" "$SHELFQUIT" "")
expect "! grep -q '/b.sfc' $T/root/covers/crc-cache.txt" "a deleted ROM leaves the CRC cache"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"
# 720p: the picture follows the game to its edges
T=$(newroot t19h)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
rc=$(SNES9X_HOST_DIRECT_MAX_MIB=12 run "$T" "0:0;100:$CROSS;140:0;160:$L3R3;162:0;170:$UP;172:0;180:$CROSS;182:0" "130" "$T/root/roms/test.sfc")
expect "$CHECK $T/dump/flip00130.ppm 170 360 0 255 0 >/dev/null && $CHECK $T/dump/flip00130.ppm 1110 360 0 255 0 >/dev/null" "720p: Cross turns the picture green to its edges"
# Square (fetch the cover again): offline, or the server without it, the cover stays; with it, it's replaced
T=$(newroot t19i)
SRV=$T/srv/Named_Boxarts; mkdir -p "$SRV" "$T/root/covers"
python3 tests/make_test_rom.py "$T/root/roms/Super Mario World (USA).sfc" ntsc >/dev/null
python3 -c "from PIL import Image; Image.new('RGB',(512,357),(0,0,255)).save('$T/root/covers/Super Mario World (USA).png'); Image.new('RGB',(512,357),(255,0,0)).save('$T/red.png')"
cp "$T/root/covers/Super Mario World (USA).png" "$T/blue.png"
SQ="0:0;40:$SQUARE;42:0;200:$OPTIONS;202:0;210:$CROSS;212:0"
rc=$(run "$T" "$SQ" "")
expect "cmp -s '$T/root/covers/Super Mario World (USA).png' $T/blue.png" "offline: Square keeps the cover"
PORT=18093
(cd "$T/srv" && exec python3 -m http.server $PORT --bind 127.0.0.1 >/dev/null 2>&1) &
SRVPID=$!
sleep 1
URL="http://127.0.0.1:$PORT/Named_Boxarts/\${name}.png"
rc=$(OFFLINE= COVER_URL="$URL" SNES9X_HOST_REALTIME=1 run "$T" "$SQ" "")
expect "cmp -s '$T/root/covers/Super Mario World (USA).png' $T/blue.png && [ ! -e '$T/root/covers/Super Mario World (USA).refetch' ]" "the server has none (404): the cover stays"
cp "$T/red.png" "$SRV/Super Mario World (USA).png"
rm -f "$T/root/covers/"*.missing
rc=$(OFFLINE= COVER_URL="$URL" SNES9X_HOST_REALTIME=1 run "$T" "$SQ" "")
kill $SRVPID 2>/dev/null
expect "cmp -s '$T/root/covers/Super Mario World (USA).png' '$SRV/Super Mario World (USA).png' && [ ! -e '$T/root/covers/Super Mario World (USA).refetch' ]" "the server has it: the new cover replaces the old one"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"

echo "== 20. the helper's own HTTPS (Mbed TLS): certificate checked, kept connection, chunks, redirects, 404"
stop_helpers20() { pkill -f 'build/host/snes9x-ps5-(installer|helper)' 2>/dev/null; sleep 0.3; }
stop_helpers20
C=$WORK/t20-certs; rm -rf "$C"; mkdir -p "$C"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "$C/ca.key" -out "$C/ca.pem" -days 30 -subj "/CN=Snes9x Test CA" 2>/dev/null
openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "$C/srv.key" -out "$C/srv.csr" -subj "/CN=localhost" 2>/dev/null
printf 'subjectAltName=DNS:localhost\nbasicConstraints=CA:FALSE\n' >"$C/ext.cnf"
openssl x509 -req -in "$C/srv.csr" -CA "$C/ca.pem" -CAkey "$C/ca.key" -CAcreateserial -out "$C/srv.pem" -days 30 -extfile "$C/ext.cnf" 2>/dev/null
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "$C/other.key" -out "$C/other.pem" -days 30 -subj "/CN=localhost" -addext "subjectAltName=DNS:localhost" 2>/dev/null
SRVROOT=$WORK/t20-srv; rm -rf "$SRVROOT"; mkdir -p "$SRVROOT/Repo/Named_Boxarts"
python3 -c "
from PIL import Image
for n,c in [('A b',(255,0,0)),('B',(0,255,0)),('C',(0,0,255))]: Image.new('RGB',(512,357),c).save('$SRVROOT/Repo/Named_Boxarts/'+n+'.png')"
PORT=18443
tls_case() { # name cert key mode host -> $T with the helper's run in it
	T=$(newroot "t20-$1")
	mkdir -p "$T/root/covers"
	python3 tests/https_server.py "$SRVROOT" $PORT "$2" "$3" "$4" 2>"$T/server.txt" &
	local sp=$!
	sleep 0.6
	local u="https://$5:$PORT"
	printf 'A.png\t%s/Repo/Named_Boxarts/A%%20b.png\nB.png\t%s/chunked/Repo/Named_Boxarts/B.png\nC.png\t%s/moved/Repo/Named_Boxarts/C.png\nD.png\t%s/Repo/Named_Boxarts/D.png\n' "$u" "$u" "$u" "$u" >"$T/root/covers/wanted.txt"
	SNES9X_EXTRA_CA=$C/ca.pem SNES9X_PS5_ROOT=$T/root ASAN_OPTIONS=detect_leaks=0 timeout ${6:-6} "$HELPER" >"$T/helper.txt" 2>&1
	kill $sp 2>/dev/null; wait $sp 2>/dev/null
	stop_helpers20
}
tls_case good "$C/srv.pem" "$C/srv.key" keep localhost
H="$T/root/logs/helper.log"; D="$T/root/covers"; S="$SRVROOT/Repo/Named_Boxarts"
expect "grep -q '\[https\] Mbed TLS 3\.6\.[0-9]*: [0-9]* CA certificate(s), + the extra CA' $H" "Mbed TLS set up with Mozilla's CA list (+ the test CA)"
expect "cmp -s '$D/A.png' '$S/A b.png'" "a cover over HTTPS (Content-Length)"
expect "cmp -s '$D/B.png' '$S/B.png'" "a chunked answer"
expect "cmp -s '$D/C.png' '$S/C.png' && grep -q 'GET /moved/' $T/server.txt" "a redirect followed"
expect "[ -f '$D/D.missing' ] && [ ! -f '$D/D.png' ]" "a 404: marked missing"
expect "[ \$(grep -c 'kept connection' $H) = 3 ]" "one connection for the four requests"
expect "! grep -q '\[http\] ' $H" "the helper doesn't use libSceHttp2"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/helper.txt" "no sanitizer reports"
tls_case untrusted "$C/other.pem" "$C/other.key" keep localhost 4
H="$T/root/logs/helper.log"; D="$T/root/covers"
expect "grep -q 'Certificate verification failed' $H && [ -z \"\$(ls $D 2>/dev/null | grep -v -e wanted.txt -e progress.txt -e priority.txt)\" ]" "a certificate from an unknown CA: refused, nothing saved, nothing marked missing"
tls_case wrongname "$C/srv.pem" "$C/srv.key" keep 127.0.0.1 4
H="$T/root/logs/helper.log"; D="$T/root/covers"
expect "grep -q 'Certificate verification failed' $H && [ -z \"\$(ls $D 2>/dev/null | grep -v -e wanted.txt -e progress.txt -e priority.txt)\" ]" "a certificate for another name: refused"
tls_case closing "$C/srv.pem" "$C/srv.key" drop localhost
D="$T/root/covers"
expect "[ -f '$D/A.png' ] && [ -f '$D/B.png' ] && [ -f '$D/C.png' ]" "a server that closes kept connections: a new one each time"


echo "== 21. manually copied EarthBound (USA).cht loads with EarthBound.zip"
T=$(newroot t21)
mkdir -p "$T/root/cheats"
python3 tests/make_test_rom.py "$T/earthbound.sfc" ntsc >/dev/null
python3 - "$T/earthbound.sfc" "$T/root/roms/EarthBound.zip" <<'PY'
import sys,zipfile
with zipfile.ZipFile(sys.argv[2],"w",zipfile.ZIP_DEFLATED) as z:
    z.write(sys.argv[1],"EarthBound.sfc")
PY
cat > "$T/root/cheats/EarthBound (USA).cht" <<'CHEATS'
cheats = 2
cheat0_desc = "Infinite Health"
cheat0_code = "8251-57D6"
cheat0_enable = false
cheat1_desc = "Raw Action Replay"
cheat1_code = "7E0DBE63"
cheat1_enable = false
CHEATS
rc=$(run "$T" "0:0;100:$L3R3;102:0;110:$UP;112:0;120:$CROSS;122:0" "" "$T/root/roms/EarthBound.zip")
expect "[ $rc = 0 ]" "EarthBound.zip launched and exited"
expect "grep -q 'Loaded 2 cheats from EarthBound (USA).cht' '$T/root/logs/boot.log'" "manual EarthBound (USA).cht recognized for EarthBound.zip"
expect "! grep -q 'no supported codes' '$T/root/logs/boot.log'" "EarthBound sample uses supported SNES codes"


echo "== 22. previously missing artwork is retried after URL matching improves"
T=$(newroot t22)
mkdir -p "$T/root/covers" "$T/srv/Named_Boxarts"
python3 tests/make_test_rom.py "$T/root/roms/Super Mario World (USA).sfc" ntsc >/dev/null
python3 - "$T/srv/Named_Boxarts/Super Mario World (USA).png" <<'PY'
from PIL import Image
import sys
Image.new('RGB',(512,357),(255,0,0)).save(sys.argv[1])
PY
echo 'https://old.example.invalid/no-such-cover.png' > "$T/root/covers/Super Mario World (USA).missing"
PORT=18086
(cd "$T/srv" && exec python3 -m http.server $PORT --bind 127.0.0.1 >/dev/null 2>&1) &
SRVPID=$!
sleep 1
rc=$(OFFLINE= COVER_URL="http://127.0.0.1:$PORT/Named_Boxarts/\${name}.png" SNES9X_HOST_REALTIME=1 run "$T" \
    "0:0;330:$OPTIONS;332:0;340:$CROSS;342:0" "")
kill $SRVPID 2>/dev/null
expect "[ $rc = 0 ]" "game shelf opens even when an old missing-cover marker is present"
expect "[ -f '$T/root/covers/Super Mario World (USA).png' ]" "improved artwork URL bypasses obsolete 30-day 404 marker"


echo "== 23. English-patched ZIPs download matched artwork (real shelf + local server)"
T=$(newroot t23)
mkdir -p "$T/root/roms" "$T/srv/Named_Boxarts"
python3 tests/make_test_rom.py "$T/source.sfc" ntsc >/dev/null
python3 - "$T/source.sfc" "$T/root/roms" "$T/srv/Named_Boxarts" <<'PY'
import sys,zipfile,os
from PIL import Image
aliases = [
    ("Final Fantasy 6 (ENG) # SNES", "Final Fantasy VI (Japan)"),
    ("Dragon-Ball-Z - Super Gokuden 2 (ENG) # SNES", "Dragon Ball Z - Super Gokuu Den - Kakusei Hen (Japan)"),
    ("Dragon-Ball Z - Super Butouden 3 (ENG) # SNES", "Dragon Ball Z - Super Butouden 3 (Japan)"),
    ("Dragon-Ball Z - Super Butouden (ENG) # SNES", "Dragon Ball Z - Super Butouden (Japan)"),
    ("Dragon-Ball Z - Hyper Dimension (ENG) # SNES", "Dragon Ball Z - Hyper Dimension (Japan)"),
    ("Dragon Quest 1 and 2 (ENG) # SNES", "Dragon Quest I _ II (Japan)"),
    ("Dai 3 Ji - Super Robot Taisen (ENG) # SNES", "Dai-3-ji Super Robot Taisen (Japan)"),
    ("Bahamut Lagoon (ENG) # SNES", "Bahamut Lagoon (Japan)"),
    ("Pokemon Gold & Silver", "Pokemon Gold _ Silver"),
    ("Aladdin 2000", "Aladdin 2000"),
]
for idx,(title,cover) in enumerate(aliases):
    with zipfile.ZipFile(os.path.join(sys.argv[2],title+".zip"),"w",zipfile.ZIP_DEFLATED) as z:
        z.write(sys.argv[1],"game.sfc")
    Image.new('RGB',(512,357),(20+idx*18,30,40)).save(os.path.join(sys.argv[3],cover+".png"))
PY
PORT=18087
(cd "$T/srv" && exec python3 -m http.server $PORT --bind 127.0.0.1 >/dev/null 2>&1) &
SRVPID=$!
sleep 1
rc=$(OFFLINE= COVER_URL="http://127.0.0.1:$PORT/Named_Boxarts/\${name}.png" SNES9X_HOST_REALTIME=1 run "$T" \
    "0:0;780:$OPTIONS;782:0;790:$CROSS;792:0" "")
kill $SRVPID 2>/dev/null
expect "[ $rc = 0 ]" "all photographed English-patched ZIPs scanned by the shelf"
expect "grep -q '10 ROM(s)' '$T/root/logs/boot.log'" "all ten ZIP titles scanned"
for cover in \
    "Final Fantasy VI (Japan)" \
    "Dragon Ball Z - Super Gokuu Den - Kakusei Hen (Japan)" \
    "Dragon Ball Z - Super Butouden 3 (Japan)" \
    "Dragon Ball Z - Super Butouden (Japan)" \
    "Dragon Ball Z - Hyper Dimension (Japan)" \
    "Dragon Quest I _ II (Japan)" \
    "Dai-3-ji Super Robot Taisen (Japan)" \
    "Bahamut Lagoon (Japan)"; do
    expect "[ -f '$T/root/covers/$cover.png' ]" "matched art downloaded for $cover"
done
expect "[ -f '$T/root/covers/Pokemon Gold _ Silver.png' ]" "Pokemon bootleg gets its own distinct image filename"
expect "[ -f '$T/root/covers/Aladdin 2000.png' ]" "Aladdin bootleg gets its own distinct image filename"

echo "== 24. the new title ID (PPSA99922): nothing under the old one (PPSA99009) is touched; our old version is named"
NEWID=PPSA99922; OLDID=PPSA99009
OURS="UP9000-${OLDID}_00-SNES9XPS50000001"; OTHER="UP9000-${OLDID}_00-ANOTHERAPP000001"
stop21() { pkill -f 'build/host/snes9x-ps5-(installer|helper)' 2>/dev/null; sleep 0.3; }
waitfor21() { for i in $(seq 1 80); do grep -q "$2" "$1" 2>/dev/null && return 0; sleep 0.1; done; return 1; }
oldapp() { # dir content-id -> an app folder under the old ID: ours (as 2.3 to 2.5 left it) or another app's
	mkdir -p "$1/homebrew/$OLDID/sce_sys" "$1/homebrew/$OLDID/sce_module"
	sed "s/$NEWID/$OLDID/g; s/$OURS/$2/" app/sce_sys/param.json >"$1/homebrew/$OLDID/sce_sys/param.json"
	echo old-eboot >"$1/homebrew/$OLDID/eboot.bin"; echo old-icon >"$1/homebrew/$OLDID/sce_sys/icon0.png"
}
snap() { (cd "$1/homebrew/$OLDID" && find . -type f -exec md5sum {} + | sort); }
inst21() {
	SNES9X_PS5_ROOT=$1/root SNES9X_PS5_HOMEBREW=$1/homebrew SNES9X_PS5_APPMETA=$1/appmeta ASAN_OPTIONS=detect_leaks=0 timeout 60 "$INSTALLER" >>"$1/inst.txt" 2>&1
}
stop21
# a: our old version under the old ID: left exactly as it is, the new one installed beside it, the notification names it
T=$(newroot t21a); oldapp "$T" "$OURS"; mkdir -p "$T/appmeta/$OLDID"; echo old >"$T/appmeta/$OLDID/icon0.png"
snap "$T" >"$T/before.txt"
inst21 "$T" &
expect "waitfor21 $T/root/logs/installer.log 'listening on 127.0.0.1'" "installed, then stays as the helper"
expect "cmp -s $T/homebrew/$NEWID/eboot.bin tests/fake-eboot.bin && grep -q '\"titleId\": \"$NEWID\"' $T/homebrew/$NEWID/sce_sys/param.json" "the app installed as $NEWID"
expect "snap $T | cmp -s - $T/before.txt && grep -q old $T/appmeta/$OLDID/icon0.png" "the old folder $OLDID and its home-screen art: untouched"
expect "grep -q 'Its title ID is now $NEWID. The old version ($OLDID) is left alone: to remove it, delete its folder /data/homebrew/$OLDID' $T/inst.txt" "the notification names the old version and how to delete it"
stop21
# b: another app's folder under the old ID: untouched, and not named
T=$(newroot t21b); oldapp "$T" "$OTHER"; snap "$T" >"$T/before.txt"
inst21 "$T" &
expect "waitfor21 $T/root/logs/installer.log 'listening on 127.0.0.1'" "installed"
expect "snap $T | cmp -s - $T/before.txt && grep -q 'another app.s folder, left as it is' $T/root/logs/installer.log" "another app's $OLDID folder: untouched"
expect "! grep -q 'title ID is now' $T/inst.txt && cmp -s $T/homebrew/$NEWID/eboot.bin tests/fake-eboot.bin" "nothing said about it; ours installed as $NEWID"
stop21
# c: nothing under the old ID: a plain install
T=$(newroot t21c)
inst21 "$T" &
expect "waitfor21 $T/root/logs/installer.log 'listening on 127.0.0.1'" "installed"
expect "[ ! -e $T/homebrew/$OLDID ] && ! grep -q 'title ID is now' $T/inst.txt" "no old version: nothing made or said under $OLDID"
stop21
# d: our other copies under any folder name: two other title IDs, and a second folder for the same title; untouched, named
T=$(newroot t21d)
for id in PPSA99010 PPSA99011; do
	mkdir -p "$T/homebrew/$id/sce_sys"; sed "s/$NEWID/$id/g" app/sce_sys/param.json >"$T/homebrew/$id/sce_sys/param.json"
done
mkdir -p "$T/homebrew/snes9x-copy/sce_sys"; cp app/sce_sys/param.json "$T/homebrew/snes9x-copy/sce_sys/param.json"
snapd() { (cd "$1/homebrew" && find PPSA99010 PPSA99011 snes9x-copy -type f -exec md5sum {} + | sort); }
snapd "$T" >"$T/before.txt"
inst21 "$T" &
expect "waitfor21 $T/root/logs/installer.log 'listening on 127.0.0.1'" "installed"
expect "snapd $T | cmp -s - $T/before.txt" "the other copies' folders: untouched"
expect "grep -q 'The old versions (PPSA99010, PPSA99011) are left alone: to remove them, delete their folders /data/homebrew/PPSA99010, /data/homebrew/PPSA99011 (FTP), then their icons' $T/inst.txt" "the notification names both old versions"
expect "grep -q 'Another folder holds this app too (/data/homebrew/snes9x-copy)' $T/inst.txt" "the notification names the second folder for the same title"
expect "! grep -q 'runtime error\|AddressSanitizer' $WORK/t21a/inst.txt $WORK/t21b/inst.txt $WORK/t21c/inst.txt $T/inst.txt" "no sanitizer reports"
stop21

echo "== 25. updates from GitHub's releases (Settings, Updates): the helper checks, downloads, checks every file, installs"
T=$(newroot t22)
UPD="python3 tests/update_client.py $SNES9X_HELPER_PORT"
stop22() { pkill -f 'build/host/snes9x-ps5-(installer|helper)' 2>/dev/null; pkill -f 'http.server 1[89][0-9][0-9][0-9]' 2>/dev/null; sleep 0.3; }
waitfor22() { for i in $(seq 1 80); do grep -q "$2" "$1" 2>/dev/null && return 0; sleep 0.1; done; return 1; }
stop22
SRV=$T/srv; mkdir -p "$SRV" "$T/appmeta/PPSA99922"; echo old >"$T/appmeta/PPSA99922/icon0.png"
SPORT=$((18000 + RANDOM % 1900))
(cd "$SRV" && exec python3 -m http.server $SPORT --bind 127.0.0.1 >/dev/null 2>&1) &
# the release: the installed app with a new eboot, a newer param.json, a new file; the old manifest lists a file that goes
release() { # tag contentVersion [bad]
	rm -rf "$T/rel" && mkdir -p "$T/rel" && cp -r "$T/homebrew/PPSA99922" "$T/rel/PPSA99922" && rm -f "$T/rel/PPSA99922/manifest.sha256" "$T/rel/PPSA99922/sce_sys/old.bin"
	echo "eboot $1" >"$T/rel/PPSA99922/eboot.bin"; echo "new art" >"$T/rel/PPSA99922/sce_sys/icon0.png"; echo extra >"$T/rel/PPSA99922/sce_sys/extra.bin"
	sed -i "s/\"contentVersion\": \"[0-9.]*\"/\"contentVersion\": \"$2\"/" "$T/rel/PPSA99922/sce_sys/param.json"
	python3 tools/make_release_zip.py "$T/rel/PPSA99922" PPSA99922 "$SRV/Snes9xPS5-$1-PPSA99922.zip" >/dev/null
	local sha size
	sha=$(sha256sum "$SRV/Snes9xPS5-$1-PPSA99922.zip" | cut -c1-64); size=$(stat -c %s "$SRV/Snes9xPS5-$1-PPSA99922.zip")
	[ -n "${3:-}" ] && sha=0000${sha:4}
	printf '{"tag_name":"%s","name":"Genesis Plus GX PS5 %s","assets":[{"name":"Snes9xPS5-%s.elf","size":1,"browser_download_url":"http://127.0.0.1:%s/x.elf"},{"name":"Snes9xPS5-%s-PPSA99922.zip","size":%s,"digest":"sha256:%s","browser_download_url":"http://127.0.0.1:%s/Snes9xPS5-%s-PPSA99922.zip"}]}' \
		"$1" "$1" "$1" $SPORT "$1" $size $sha $SPORT "$1" >"$SRV/latest.json"
}
# the app installed by the payload (2.6), which then stays as the helper; the updater asks the test server
SNES9X_UPDATE_API=http://127.0.0.1:$SPORT/latest.json SNES9X_PS5_ROOT=$T/root SNES9X_PS5_HOMEBREW=$T/homebrew SNES9X_PS5_APPMETA=$T/appmeta \
	ASAN_OPTIONS=detect_leaks=0 timeout 120 "$INSTALLER" >"$T/inst.txt" 2>&1 &
expect "waitfor22 $T/root/logs/installer.log 'listening on 127.0.0.1'" "the payload installed 2.6 and serves as the helper"
expect "[ \"\$($UPD status 2.6 | cut -d'|' -f1)\" = idle ]" "the updater answers: idle"
release v2.6 02.060.000
expect "$UPD check 2.6 --until uptodate,failed | grep -q '^uptodate|2.6|'" "the newest release is this version: up to date"
echo gone >"$T/homebrew/PPSA99922/sce_sys/old.bin"
printf '%s *sce_sys/old.bin\n' "$(sha256sum <"$T/homebrew/PPSA99922/sce_sys/old.bin" | cut -c1-64)" >"$T/homebrew/PPSA99922/manifest.sha256"
release v9.9 99.000.000 bad
expect "$UPD check 2.6 --until available,failed | grep -q '^available|9.9|'" "a newer release (9.9): available, with its size"
cp "$T/homebrew/PPSA99922/eboot.bin" "$T/eboot.before"
expect "$UPD install 2.6 --until done,failed | grep -q \"^failed|.*SHA-256 doesn't match\"" "a download whose SHA-256 isn't GitHub's: refused"
expect "cmp -s $T/homebrew/PPSA99922/eboot.bin $T/eboot.before && [ -z \"\$(find $T/homebrew -name '*.new')\" ]" "and nothing was changed"
release v9.9 99.000.000
expect "$UPD check 2.6 --until available,failed | grep -q '^available|9.9|'" "checked again"
expect "$UPD install 2.6 --until done,failed | grep -q '^done|9.9|'" "downloaded, every file checked, installed"
expect "grep -q 'eboot v9.9' $T/homebrew/PPSA99922/eboot.bin && grep -q '\"contentVersion\": \"99.000.000\"' $T/homebrew/PPSA99922/sce_sys/param.json" "the new eboot.bin and param.json in place"
expect "[ -f $T/homebrew/PPSA99922/sce_sys/extra.bin ] && [ ! -e $T/homebrew/PPSA99922/sce_sys/old.bin ] && grep -q 'sce_sys/extra.bin' $T/homebrew/PPSA99922/manifest.sha256" "a new file added, one the old manifest had removed, the manifest kept"
expect "grep -q 'new art' $T/appmeta/PPSA99922/icon0.png && [ -z \"\$(find $T/homebrew -name '*.new')\" ]" "the home screen's copy of the art refreshed; no .new files left"
expect "$UPD status 9.9 | grep -q '^done|'" "the result stays until the app is opened again"
stop22
(cd "$SRV" && exec python3 -m http.server $SPORT --bind 127.0.0.1 >/dev/null 2>&1) &
# the old payload sent again (an autoload): the newer version is left alone
SNES9X_UPDATE_API=http://127.0.0.1:$SPORT/latest.json SNES9X_PS5_ROOT=$T/root SNES9X_PS5_HOMEBREW=$T/homebrew SNES9X_PS5_APPMETA=$T/appmeta \
	ASAN_OPTIONS=detect_leaks=0 timeout 120 "$INSTALLER" >"$T/inst2.txt" 2>&1 &
expect "waitfor22 $T/inst2.txt 'a newer version is installed'" "an older payload sent again: says a newer version is installed"
expect "grep -q 'eboot v9.9' $T/homebrew/PPSA99922/eboot.bin && grep -q 'new art' $T/appmeta/PPSA99922/icon0.png" "and leaves the update (and its art) as they are"
expect "$UPD check 9.9 --until uptodate,available,failed | grep -q '^uptodate|9.9|'" "the app says which version it is: an older helper finds it up to date"
stop22
# the app: at start the daily check (the helper finds 9.9); Settings (Triangle), Up seven times to "Updates" (Back, RetroAchievements, Download all borders, Repair missing covers, Controller shortcuts, Network shares) (it shows
# "Install 9.9"), Cross: the helper installs it
T2=$(newroot t22b)
(cd "$SRV" && exec python3 -m http.server $SPORT --bind 127.0.0.1 >/dev/null 2>&1) &
SNES9X_UPDATE_API=http://127.0.0.1:$SPORT/latest.json SNES9X_PS5_ROOT=$T2/root SNES9X_PS5_HOMEBREW=$T2/homebrew SNES9X_PS5_APPMETA=$T2/appmeta \
	ASAN_OPTIONS=detect_leaks=0 timeout 120 "$INSTALLER" >"$T2/inst.txt" 2>&1 &
waitfor22 $T2/root/logs/installer.log 'listening on 127.0.0.1'
python3 tests/make_test_rom.py "$T2/root/roms/test.sfc" ntsc >/dev/null
rc=$(SNES9X_HOST_REALTIME=1 SNES9X_PS5_APPMETA=$T2/appmeta run "$T2" "0:0;30:$TRIANGLE;32:0;36:$UP;38:0;40:$UP;42:0;46:$UP;48:0;52:$UP;54:0;58:$UP;60:0;64:$UP;66:0;70:$UP;72:0;78:$CROSS;80:0;150:$CIRCLE;152:0;170:$OPTIONS;172:0;180:$CROSS;182:0" "70,140")
expect "grep -q 'daily check asked of the helper' $T2/root/logs/boot.log && [ -f $T2/root/update-check.txt ]" "at start: the daily check asked of the helper"
expect "grep -q 'update install' $T2/root/logs/installer.log && grep -q 'eboot v9.9' $T2/homebrew/PPSA99922/eboot.bin" "Cross on \"Install 9.9\": the helper installs it"
expect "grep -q 'is available: Settings, Updates' $T2/inst.txt $T2/root/logs/installer.log" "the daily check found 9.9: a notification says so"
expect "! grep -q 'runtime error\|AddressSanitizer' $T2/out.txt $T2/inst.txt $T/inst.txt $T/inst2.txt" "no sanitizer reports"
stop22

echo "== 26. a big library of unknown ROMs: the scan stays quick (the fuzzy name match looks only at likely names)"
T=$(newroot t26)
python3 - "$T/root/roms" <<'PY'
import os, random, sys
random.seed(7)
words = "Super Mario Zelda Final Fantasy Dragon Quest Kirby Star Metroid Castle Mega Man Street Fighter Donkey Kong Chrono Secret Mana".split()
for i in range(1000):
    with open(os.path.join(sys.argv[1], " ".join(random.sample(words, 3)) + " %04d (Hack) [T+Eng].sfc" % i), "wb") as f:
        f.write(b"\0" * 4096)
PY
rc=$(run "$T" "0:0;100:$OPTIONS;102:0;110:$CROSS;112:0" "")
expect "[ $rc = 0 ] && grep -q '\[games\] 1000 ROM(s)' $T/root/logs/boot.log" "1000 ROMs found"
expect "python3 - $T/root/logs/boot.log <<'PY'
import re, sys
t = {}
for line in open(sys.argv[1], errors='replace'):
    m = re.match(r'\[\s*([0-9.]+)\] \[(emu|games)\] (core ready|1000 ROM)', line)
    if m: t[m.group(2)] = float(m.group(1))
sys.exit(0 if 'emu' in t and 'games' in t and t['games'] - t['emu'] < 3.0 else 1)
PY" "the scan (with a CRC of each) took under 3 seconds"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"

echo "== 27. netfs: share addresses and redaction, routing, the libc --wrap layer, minizip and zlib on a share, the watchdog (in-memory share)"
NETFS_OUT=$(ASAN_OPTIONS=detect_leaks=1 timeout 120 "$PWD/build/host/test-netfs" 2>&1)
NETFS_RC=$?
echo "$NETFS_OUT" | sed 's/^/  /'
expect "[ $NETFS_RC = 0 ]" "netfs: every check passes"
expect "! echo \"\$NETFS_OUT\" | grep -q 'runtime error\|Sanitizer'" "no sanitizer reports"

echo "== 28. netfs end to end: a share in shares.txt, its games on the shelf, a launch and an MSU-1 track over it"
# host/netfs_dirbackend.cpp turns every address in shares.txt into a folder on this machine; the app is the real one.
# The shelf looks for a connected share twice a second of wall time, so these runs are paced (SNES9X_HOST_REALTIME).
net_prepare() { # dir -> the share is <dir>/share, shares.txt names it
	mkdir -p "$1/share/Sub"
	python3 tests/make_test_rom.py "$1/share/Sub/Msu Test.sfc" msu >/dev/null
	: >"$1/share/Sub/Msu Test.msu"
	msu_pcm "$1/share/Sub/Msu Test-1.pcm"
	echo "smb://10.0.0.5/games" >"$1/root/shares.txt"
}
net_play() { # dir -> the last "non-zero samples" count; the game is started from the shelf, no local ROM exists
	SNES9X_HOST_REALTIME=1 MAXFLIPS=900 SNES9X_HOST_NETFS_DIR="$1/share" SNES9X_HOST_AUDIO_STATS=1 run "$1" "0:0;150:$CROSS;152:0;450:$L3R3;455:0;470:$UP;472:0;480:$CROSS;482:0" "" >/dev/null
	grep '\[host\] audio' "$1/out.txt" | tail -1 | sed 's/.*played, \([0-9]*\) non-zero.*/\1/'
}
T=$(newroot t28)
net_prepare "$T"
n=$(net_play "$T")
expect "grep -q '\[net\] 1 share(s) in shares.txt' $T/root/logs/boot.log" "shares.txt was read"
expect "grep -q '\[net\] Connected to smb://10.0.0.5/games' $T/root/logs/boot.log" "the share connected"
expect "grep -q 'Using msu file /smb/10.0.0.5/games/Sub/Msu Test.msu' $T/out.txt" "the game was launched from the share and found its .msu there"
expect "grep -q 'prefetch for Msu Test.sfc: 1/1 track heads' $T/root/logs/boot.log" "the track head was fetched before the first frame"
expect "[ \"${n:-0}\" -gt 100000 ]" "track 1 plays from the share (${n:-0} non-zero samples)"
expect "! grep -q 'audio underrun' $T/root/logs/boot.log" "and without an underrun"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"
T=$(newroot t28s)
net_prepare "$T"
n=$(SNES9X_HOST_NETFS_DELAY_MS=200 net_play "$T")
expect "[ \"${n:-0}\" -gt 100000 ]" "the same with 200 ms on every read (${n:-0} non-zero samples)"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"
T=$(newroot t28f)
echo "smb://10.0.0.5/games" >"$T/root/shares.txt"
rc=$(SNES9X_HOST_REALTIME=1 SNES9X_HOST_NETFS_DIR="$T/nothing" run "$T" "0:0;100:$OPTIONS;102:0;110:$CROSS;112:0" "")
expect "[ $rc = 0 ] && grep -q '\[games\] 0 ROM(s)' $T/root/logs/boot.log" "a share that does not connect leaves the shelf working"
expect "grep -q '\[net\] The folder games is not on 10.0.0.5' $T/root/logs/boot.log" "and says why"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"

echo "== 29. netfs: a ROM on a share with a made-up file name is named by its CRC in the background, and its cover follows"
T=$(newroot t29)
SRV=$T/srv/Named_Boxarts; mkdir -p "$SRV" "$T/share"
python3 - "$SRV" <<'PY'
import sys
from PIL import Image
srv = sys.argv[1]
Image.new('RGB', (512, 357), (0, 255, 0)).save(srv + '/Donkey Kong Country (USA).png')
open(srv + '/Donkey Kong Country (USA) (Rev 2).png', 'w').write('Donkey Kong Country (USA).png')
PY
python3 tests/make_test_rom.py "$T/share/dkc.sfc" ntsc >/dev/null
python3 tests/forge_crc.py "$T/share/dkc.sfc" $(grep -P "\tDonkey Kong Country \(USA\) \(Rev 2\)$" frontend/data/snes-nointro.tsv | cut -f1) >/dev/null
echo "smb://10.0.0.5/games" >"$T/root/shares.txt"
PORT=18081
(cd "$T/srv" && exec python3 -m http.server $PORT --bind 127.0.0.1 >/dev/null 2>&1) &
SRVPID=$!
sleep 1
OFFLINE= COVER_URL="http://127.0.0.1:$PORT/Named_Boxarts/\${name}.png" SNES9X_HOST_REALTIME=1 MAXFLIPS=420 SNES9X_HOST_NETFS_DIR="$T/share" \
	run "$T" "0:0" "400" >/dev/null
kill $SRVPID 2>/dev/null
expect "grep -q '\[games\] naming 1 network ROM(s) by CRC' $T/root/logs/boot.log" "the pass was started for the ROM the file name could not name"
expect "grep -q 'dkc.sfc -> \"Donkey Kong Country (USA) (Rev 2)\" (by CRC)' $T/root/logs/boot.log" "the next scan names it by its CRC"
expect "grep -q '/smb/10.0.0.5/games/dkc.sfc' $T/root/covers/crc-cache.txt" "and the CRC is kept for the next start"
expect "[ -f '$T/root/covers/Donkey Kong Country (USA) (Rev 2).png' ]" "the cover of the game that came late was downloaded"
expect "$CHECK $T/dump/flip00400.ppm 960 420 0 255 0 >/dev/null" "the shelf shows that cover (green)"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"

echo "== 31. the Network shares screen: add, change, test and remove a share with the on-screen keyboard (Settings, Network shares)"
# tests/osk_pad.py turns the steps into a pad script (the keyboard's layout is its model). Settings is Triangle on the shelf; Up six times from
# Shader reaches Network shares (Back, RetroAchievements (2.11), Download all borders, Repair missing covers, Controller shortcuts, Network shares). Every run ends: Circle twice, OPTIONS, Cross.
net_pad() { python3 tests/osk_pad.py 2>/dev/null; }
net_quit='press CIRCLE 2
press OPTIONS
wait 8
press CROSS'
# a. a new share: server, share, folder with a space, user, a password that needs Shift and both kinds of symbols
T=$(newroot t31)
mkdir -p "$T/share"
PAD=$(net_pad <<STEPS
frame 40
press TRIANGLE
press UP 6
press CROSS
press CROSS
field 10.0.0.5
press DOWN
field games
press DOWN
field Super Nintendo
press DOWN
field jason
press DOWN
field Zq9@pw&1
press DOWN 6
press CROSS
wait 20
$net_quit
STEPS
)
rc=$(SNES9X_HOST_NETFS_DIR="$T/share" run "$T" "$PAD" "")
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "[ \"\$(tail -n 1 $T/root/shares.txt)\" = 'smb://jason@10.0.0.5/games/Super%20Nintendo?password=Zq9%40pw%261' ]" "the share is written as one escaped line"
expect "grep -q '^# Snes9x PS5 network shares' $T/root/shares.txt" "after the comments the app wrote"
expect "grep -q '\[net\] shares.txt: saved smb://jason@10.0.0.5/games/Super%20Nintendo' $T/root/logs/boot.log" "the log says what was saved"
expect "grep -q '\[net\] Connected to smb://jason@10.0.0.5/games/Super%20Nintendo' $T/root/logs/boot.log" "and the share connects at once, without a restart"
expect "! grep -rqE 'Zq9|pw%26' $T/root/logs $T/out.txt" "the password is in no log and not on stdout"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"
# b. change one share (its note stays), test the connection, remove the other
T=$(newroot t31b)
mkdir -p "$T/share/Sub" && echo x >"$T/share/a.sfc"
printf '# my shares\nsmb://old/x   # my note\nnfs://nas/export/snes\n' >"$T/root/shares.txt"
PAD=$(net_pad <<STEPS
frame 40
press TRIANGLE
press UP 6
press CROSS
press CROSS
press DOWN 3
field bob
press DOWN 6
press CROSS
wait 120
press DOWN
press CROSS
wait 20
press DOWN
press CROSS
press DOWN 7
press CROSS
wait 8
press UP
press CROSS
wait 20
$net_quit
STEPS
)
rc=$(SNES9X_HOST_REALTIME=1 SNES9X_HOST_NETFS_DIR="$T/share" run "$T" "$PAD" "")
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "[ \"\$(cat $T/root/shares.txt)\" = \"\$(printf '# my shares\nsmb://bob@old/x   # my note')\" ]" "one line changed (note kept), the other was removed, the comment stays"
expect "grep -q '\[net\] test of smb://bob@old/x: Connected. The folder has 1 file and 1 folder.' $T/root/logs/boot.log" "Test connection reports what is in the folder"
expect "grep -q '\[net\] shares.txt: removed nfs://nas/export/snes' $T/root/logs/boot.log" "the removal is logged"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"
# c. Save with nothing filled in changes nothing
T=$(newroot t31c)
PAD=$(net_pad <<STEPS
frame 40
press TRIANGLE
press UP 6
press CROSS
press CROSS
press DOWN 10
press CROSS
wait 8
press CIRCLE
$net_quit
STEPS
)
rc=$(run "$T" "$PAD" "")
expect "[ $rc = 0 ] && ! grep -q '^smb://\|^nfs://' $T/root/shares.txt" "an empty form is not saved (and Circle on a form with no changes leaves it at once)"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"

echo "== 32. shelf tabs: Internal and Network apart, L1 / R1 between them, the last tab kept, Square on Network scans again"
# The tab bar sits at the top: the open tab's pill is the accent colour (78,62,170), the other one dark (32,30,58); (795,60) is
# inside the Internal pill and (1120,60) inside the Network pill (no text there). The share connects within a few seconds of wall time.
L1=400; R1=800; SQUARE=8000
tab_pills() { # dump the active tab: Internal | Network
	local f=$1 on=$2
	if [ "$on" = Internal ]; then
		$CHECK "$f" 795 60 78 62 170 >/dev/null && $CHECK "$f" 1120 60 32 30 58 >/dev/null
	else
		$CHECK "$f" 795 60 32 30 58 >/dev/null && $CHECK "$f" 1120 60 78 62 170 >/dev/null
	fi
}
T=$(newroot t32)
mkdir -p "$T/share"
python3 tests/make_test_rom.py "$T/root/roms/Local Game (USA).sfc" ntsc >/dev/null
python3 tests/make_test_rom.py "$T/share/Net Game (USA).sfc" ntsc >/dev/null
echo "smb://10.0.0.5/games" >"$T/root/shares.txt"
rc=$(SNES9X_HOST_REALTIME=1 SNES9X_HOST_NETFS_DIR="$T/share" run "$T" "0:0;220:$R1;222:0;300:$SQUARE;302:0;380:$L1;382:0;420:$OPTIONS;422:0;430:$CROSS;432:0" "200,260,400")
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "tab_pills $T/dump/flip00200.ppm Internal" "the shelf opens on the Internal tab"
expect "tab_pills $T/dump/flip00260.ppm Network" "R1 goes to the Network tab"
expect "tab_pills $T/dump/flip00400.ppm Internal" "L1 comes back"
expect "grep -q '\[shelf\] tab Network: 1 game' $T/root/logs/boot.log" "the Network tab holds the game on the share"
expect "grep -q '\[shelf\] tab Internal: 1 game' $T/root/logs/boot.log" "and the Internal tab only the local one"
expect "grep -q '\[shelf\] network tab: scan again\$' $T/root/logs/boot.log" "Square on the Network tab scans again"
expect "[ \$(grep -c '\[games\] 2 ROM' $T/root/logs/boot.log) -ge 2 ]" "and the scan found both games again"
expect "grep -q 'last_tab=0' $T/root/snes9x-ps5.ini" "the tab left on is kept (Internal)"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"
T=$(newroot t32b)
mkdir -p "$T/share"
python3 tests/make_test_rom.py "$T/root/roms/Local Game (USA).sfc" ntsc >/dev/null
python3 tests/make_test_rom.py "$T/share/Net Game (USA).sfc" ntsc >/dev/null
echo "smb://10.0.0.5/games" >"$T/root/shares.txt"
echo "last_tab=2" >>"$T/root/snes9x-ps5.ini"
rc=$(SNES9X_HOST_REALTIME=1 SNES9X_HOST_NETFS_DIR="$T/share" run "$T" "0:0;300:$OPTIONS;302:0;310:$CROSS;312:0" "40,250")
expect "[ $rc = 0 ] && tab_pills $T/dump/flip00040.ppm Network" "with last_tab=2 and a share set up the shelf opens on Network, before the share is up"
expect "tab_pills $T/dump/flip00250.ppm Network" "and stays there when its games arrive"
expect "grep -q 'last_tab=2' $T/root/snes9x-ps5.ini" "and keeps the tab on quit"
T=$(newroot t32c)
python3 tests/make_test_rom.py "$T/root/roms/Local Game (USA).sfc" ntsc >/dev/null
echo "last_tab=2" >>"$T/root/snes9x-ps5.ini"
rc=$(run "$T" "0:0;60:$R1;62:0;70:$SQUARE;72:0;90:$L1;92:0;120:$OPTIONS;122:0;130:$CROSS;132:0" "40,80,110")
expect "[ $rc = 0 ] && tab_pills $T/dump/flip00040.ppm Internal" "last_tab=2 without a share set up opens on the games instead"
expect "tab_pills $T/dump/flip00080.ppm Network && grep -q '\[shelf\] tab Network: 0 game' $T/root/logs/boot.log" "R1 shows the empty Network tab"
expect "grep -q '\[shelf\] network tab: scan again\$' $T/root/logs/boot.log" "Square on it scans again, with no share to ask"
expect "tab_pills $T/dump/flip00110.ppm Internal && grep -q 'last_tab=0' $T/root/snes9x-ps5.ini" "L1 goes back and the tab is kept"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"
T=$(newroot t32d)
echo "smb://10.0.0.5/games" >"$T/root/shares.txt"
rc=$(SNES9X_HOST_REALTIME=1 SNES9X_HOST_NETFS_DIR="$T/nothing" run "$T" "0:0;150:$SQUARE;152:0;330:$OPTIONS;332:0;340:$CROSS;342:0" "100")
expect "[ $rc = 0 ] && tab_pills $T/dump/flip00100.ppm Network" "a share that is down leaves a shelf with no games on the Network tab"
expect "grep -q '\[shelf\] network tab: scan again, reconnecting' $T/root/logs/boot.log" "Square connects it again"
expect "[ \$(grep -c 'The folder games is not on 10.0.0.5' $T/root/logs/boot.log) -ge 2 ]" "and says why each time"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"

echo "== 33. cheats follow their file: a code added while the game runs is applied at once, with no restart"
# the game keeps running (paced, SNES9X_HOST_REALTIME) while this script writes <rom>.cht as an FTP upload would: all of
# it at once. The cheats write to the battery RAM ($70:0000, 1, 2), which the exit saves, so the .srm shows what ran.
T=$(newroot t33)
python3 tests/make_test_rom.py "$T/root/roms/save.sfc" sram >/dev/null # writes $42 to $70:0000 at boot
mkdir -p "$T/root/cheats"
CHT=$T/root/cheats/save.cht
putcht() { cat >"$T/new.cht" && mv "$T/new.cht" "$CHT"; }
waitlog() { for i in $(seq 1 300); do grep -q "$1" "$T/root/logs/boot.log" 2>/dev/null && return 0; sleep 0.1; done; return 1; }
cht() { printf 'cheat\n  name: %s\n  code: %s\n  enable\n\n' "$1" "$2"; }
L2R3=104
( SNES9X_HOST_REALTIME=1 MAXFLIPS=2000 run "$T" "0:0;450:$L2R3;453:0;700:$CIRCLE;703:0;780:$L3R3;785:0;800:$UP;802:0;810:$CROSS;812:0" "" "$T/root/roms/save.sfc" >"$T/rc.txt" ) &
GAME=$!
waitlog '\[emu\] frame 60:'
expect "! grep -q '\[cheats\]' $T/root/logs/boot.log" "the game started with no cheat file"
cht "Byte 0" "700000=99" | putcht
waitlog 'reloaded: 1 cheat groups'
expect "grep -q 'reloaded: 1 cheat groups from save.cht' $T/root/logs/boot.log" "a cheat file that appeared while the game runs was loaded"
{ cht "Byte 0" "700000=99"; cht "Byte 1" "700001=77"; } | putcht
waitlog 'reloaded: 2 cheat groups'
expect "grep -q 'reloaded: 2 cheat groups from save.cht' $T/root/logs/boot.log" "a cheat added to the file was loaded"
echo "this is not a cheat file" | putcht
waitlog 'has no usable cheat'
expect "grep -q 'save.cht has no usable cheat: the 2 that run stay' $T/root/logs/boot.log" "a file with no usable cheat leaves the running cheats alone"
{ cht "Byte 0" "700000=99"; cht "Byte 1" "700001=77"; cht "Byte 2" "700002=55"; } | putcht
waitlog 'reloaded: 3 cheat groups'
expect "grep -q 'reloaded: 3 cheat groups from save.cht' $T/root/logs/boot.log" "and the file written next is loaded too"
wait $GAME
rc=$(cat "$T/rc.txt")
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "[ \"\$(head -c3 $T/root/saves/save.srm | od -An -tx1 | tr -d ' ')\" = 997755 ]" "the three cheats ran in the game (battery RAM \$99 \$77 \$55)"
expect "grep -q 'name: Byte 2' $CHT" "the cheat file still holds all three after the game closed"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"

echo "== 34. border packs: a game finds its border (own file name, the cover matcher), then default.png, then the built-in frame"
T=$(newroot t34)
B=$T/root/borders
python3 - "$T" <<'PY'
import sys
from PIL import Image
root = sys.argv[1] + "/root"
def border(path, win=(261, 21, 1659, 1059)):
    im = Image.new("RGBA", (1920, 1080), (0, 0, 255, 255))
    im.paste((0, 0, 0, 0), win)
    im.save(path)
import os
os.makedirs(root + "/borders/games", exist_ok=True)
border(root + "/borders/games/Super Mario World (USA).png")
border(root + "/borders/games/Super Robot Taisen EX (Japan).png", (300, 60, 1600, 1000))
border(root + "/borders/default.png", (200, 40, 1700, 1040))
PY
python3 tests/make_test_rom.py "$T/root/roms/Super Mario World.sfc" ntsc >/dev/null
python3 tests/make_test_rom.py "$T/root/roms/Super Robot Wars EX (English).sfc" ntsc >/dev/null
python3 tests/make_test_rom.py "$T/root/roms/Unknown Game.sfc" ntsc >/dev/null
bordercase() { # ROM file name: starts the game and quits from the pause menu
	run "$T" "0:0;60:$L3R3;62:0;70:$UP;72:0;80:$CROSS;82:0" "" "$T/root/roms/$1"
}
expect "[ -d $B/games ]" "the app creates /data/snes9x/borders/games at boot"
rc=$(bordercase "Super Mario World.sfc")
expect "[ $rc = 0 ] && ! grep -q '\[border\]' $T/root/logs/boot.log" "Border Off (the default): the pack is not read, nothing is logged"
printf 'border=1\naspect=2\n' >>"$T/root/snes9x-ps5.ini" # Integer scale: every window is cut to the 4x picture, 1024x896 (group 35 f), margins in proportion
rc=$(bordercase "Super Mario World.sfc")
expect "[ $rc = 0 ]" "Auto: exit code 0 (got $rc)"
expect "grep -q '\[border\] Super Mario World -> Super Mario World (USA).png (matched): window 448,92 1024x896' $T/root/logs/boot.log" "a ROM named loosely finds its game's border through the cover matcher"
rc=$(bordercase "Super Robot Wars EX (English).sfc")
expect "grep -q '\[border\] Super Robot Wars EX (English) -> Super Robot Taisen EX (Japan).png (matched): window 434,79 1024x896' $T/root/logs/boot.log" "a translation finds the Japanese game's border by its words"
rc=$(bordercase "Unknown Game.sfc")
expect "grep -q '\[border\] Unknown Game -> default.png (default.png): window 427,92 1024x896' $T/root/logs/boot.log" "a game with no border of its own gets default.png"
cp "$B/games/Super Mario World (USA).png" "$B/games/Super Mario World.png"
echo "window=100,100,900,600" >"$B/games/Super Mario World.ini"
rc=$(bordercase "Super Mario World.sfc")
expect "grep -q '\[border\] Super Mario World -> Super Mario World.png (own file): window 138,132 512x448' $T/root/logs/boot.log" "games/<ROM name>.png wins, and its .ini gives the window"
echo "off=1" >"$B/games/Super Mario World.ini"
rc=$(bordercase "Super Mario World.sfc")
expect "grep -q '\[border\] Super Mario World: none, an .ini says off=1' $T/root/logs/boot.log" "off=1 in the .ini: no border for that game"
rm "$B/games/Super Mario World.ini" "$B/games/Super Mario World.png"
echo "garbage" >"$B/games/Super Mario World (USA).png"
rc=$(bordercase "Super Mario World.sfc")
expect "grep -q '\[border\] games/Super Mario World (USA).png: not a PNG' $T/root/logs/boot.log && grep -q 'Super Mario World -> default.png (default.png)' $T/root/logs/boot.log" "a broken file is logged and skipped: default.png"
rm "$B/default.png"
rc=$(bordercase "Unknown Game.sfc")
expect "[ $rc = 0 ] && grep -q '\[border\] Unknown Game -> built-in (built-in): window ' $T/root/logs/boot.log" "no default.png: the frame built into the app"
sed -i 's/^border=1/border=2/' "$T/root/snes9x-ps5.ini"
cp "$T/root/borders/games/Super Robot Taisen EX (Japan).png" "$B/default.png"
rc=$(bordercase "Super Robot Wars EX (English).sfc")
expect "grep -q '\[border\] Super Robot Wars EX (English) -> default.png (default.png)' $T/root/logs/boot.log" "Default frame: the game's own border is not looked for"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"

echo "== 35. borders: Off changes nothing; Auto draws the game's border around the picture (the pause menu darkens both); Default frame is built in; the Border row"
# A border is a 1920x1080 PNG with a clear window (261,21 1398x1038, the picture fills it). The test one is blue with a clear window; the
# test ROM's picture is red. The pause menu darkens the whole surface twice (a quarter of each colour: red 255 -> 63).
LEFT=80
mkborder() { # file: a blue border with a clear window, named for the game it is for
	mkdir -p "$(dirname "$1")"
	python3 -c "
import sys
from PIL import Image
im = Image.new('RGBA', (1920, 1080), (0, 0, 255, 255))
im.paste((0, 0, 0, 0), (261, 21, 1659, 1059))
im.save(sys.argv[1])" "$1"
}
border_around() { # dump: blue outside the window, the picture inside it, all the way to its edges
	local f=$1
	$CHECK "$f" 100 540 0 0 255 >/dev/null && $CHECK "$f" 250 540 0 0 255 >/dev/null && $CHECK "$f" 270 540 255 0 0 >/dev/null \
		&& $CHECK "$f" 1650 540 255 0 0 >/dev/null && $CHECK "$f" 1665 540 0 0 255 >/dev/null \
		&& $CHECK "$f" 960 15 0 0 255 >/dev/null && $CHECK "$f" 960 25 255 0 0 >/dev/null \
		&& $CHECK "$f" 960 1050 255 0 0 >/dev/null && $CHECK "$f" 960 1065 0 0 255 >/dev/null
}
# a. Border Off (the default): a border in the pack is not drawn; the picture is the 4:3 one of group 1
T=$(newroot t35a)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
mkborder "$T/root/borders/games/test.png"
rc=$(run "$T" "0:0;$(QUITAT 120)" "90" "$T/root/roms/test.sfc")
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "$CHECK $T/dump/flip00090.ppm 100 540 0 0 0 >/dev/null && $CHECK $T/dump/flip00090.ppm 245 540 255 0 0 >/dev/null" "Border Off: black bars, the 4:3 picture from x=240, whatever is in borders/"
expect "! grep -q 'border' $T/root/logs/boot.log" "Border Off: nothing about borders in boot.log"
# b. Auto: the game's own file (test.png for test.sfc); the pause menu darkens it with the picture; Resume restores it
T=$(newroot t35b)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
mkborder "$T/root/borders/games/test.png"
echo "border=1" >>"$T/root/snes9x-ps5.ini"
rc=$(run "$T" "0:0;60:$L3R3;65:0;100:$CIRCLE;102:0;$(QUITAT 160)" "50,90,130" "$T/root/roms/test.sfc")
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "border_around $T/dump/flip00050.ppm" "Border Auto: the game's border outside the window, the picture inside it, edge to edge"
expect "$CHECK $T/dump/flip00090.ppm 100 100 0 0 63 >/dev/null && $CHECK $T/dump/flip00090.ppm 300 100 63 0 0 >/dev/null" "the pause menu darkens the border and the picture together"
expect "border_around $T/dump/flip00130.ppm" "Resume: the border and the picture are back, undarkened"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"
# c. Default frame: the built-in one, even with a border of the game's own in the pack; Auto with nothing in the pack falls back to it
def_frame=$(python3 -c "
from PIL import Image
r, g, b, a = Image.open('frontend/assets/borders/default.png').convert('RGBA').getpixel((30, 540))
print(r * a // 255, g * a // 255, b * a // 255)")
for mode in "2 with" "1 without"; do
	set -- $mode
	T=$(newroot t35c$1)
	python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
	[ "$2" = with ] && mkborder "$T/root/borders/games/test.png"
	echo "border=$1" >>"$T/root/snes9x-ps5.ini"
	rc=$(run "$T" "0:0;$(QUITAT 120)" "90" "$T/root/roms/test.sfc")
	expect "[ $rc = 0 ] && $CHECK $T/dump/flip00090.ppm 30 540 $def_frame 2 >/dev/null && $CHECK $T/dump/flip00090.ppm 960 540 255 0 0 >/dev/null" "border=$1, $2 a border of the game's own: the built-in frame around the picture"
done
# d. the Settings row on the shelf: Triangle, Down twice (Shader, Aspect ratio, Border), Right twice: Off -> Auto -> Default frame; Right wraps to Off
T=$(newroot t35d)
python3 tests/make_test_rom.py "$T/root/roms/Alpha (USA).sfc" ntsc >/dev/null
rc=$(run "$T" "0:0;30:$TRIANGLE;32:0;40:$DOWN;42:0;46:$DOWN;48:0;52:$RIGHT;54:0;58:$RIGHT;60:0;66:$CIRCLE;68:0;76:$OPTIONS;78:0;86:$CROSS;88:0" "")
expect "[ $rc = 0 ] && grep -q '^border=2$' $T/root/snes9x-ps5.ini" "Settings > Border: Right twice is Default frame (border=2)"
rc=$(run "$T" "0:0;30:$TRIANGLE;32:0;40:$DOWN;42:0;46:$DOWN;48:0;52:$RIGHT;54:0;60:$CIRCLE;62:0;70:$OPTIONS;72:0;80:$CROSS;82:0" "")
expect "[ $rc = 0 ] && grep -q '^border=0$' $T/root/snes9x-ps5.ini" "Right again wraps round to Off (border=0)"
rc=$(run "$T" "0:0;30:$TRIANGLE;32:0;40:$DOWN;42:0;46:$DOWN;48:0;52:$LEFT;54:0;60:$CIRCLE;62:0;70:$OPTIONS;72:0;80:$CROSS;82:0" "")
expect "[ $rc = 0 ] && grep -q '^border=2$' $T/root/snes9x-ps5.ini" "and Left from Off wraps to Default frame (border=2)"
# e. the pause menu has the row too (Resume, Save, Load, Slot, Cheats, Shortcuts, Netplay, Shader, Aspect ratio, Border: Down nine times) and it works at once
T=$(newroot t35e)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
mkborder "$T/root/borders/games/test.png"
pad="0:0;60:$L3R3;65:0"; t=80
for i in 1 2 3 4 5 6 7 8 9; do pad="$pad;$t:$DOWN;$((t + 2)):0"; t=$((t + 6)); done
rc=$(run "$T" "$pad;$((t + 6)):$RIGHT;$((t + 8)):0;$((t + 16)):$CIRCLE;$((t + 18)):0;$(QUITAT $((t + 70)))" "50,$((t + 60))" "$T/root/roms/test.sfc")
expect "[ $rc = 0 ] && grep -q '^border=1$' $T/root/snes9x-ps5.ini" "the pause menu's Border row sets Auto (border=1, saved)"
expect "$CHECK $T/dump/flip00050.ppm 100 540 0 0 0 >/dev/null" "before: no border"
expect "border_around $T/dump/flip$(printf %05d $((t + 60))).ppm" "after Resume the game's border is there, without restarting the game"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"

# f. the window follows the Aspect ratio setting: the game's border is stretched so its window has the picture's shape, and the
# picture fills it. The test border is 261,21 1398x1038 (4:3); Stretch (aspect=3) makes it 104,59 1712x963 (16:9: the side margins
# squeeze to 40%), Pixel perfect (aspect=1) 367,21 1186x1038 (8:7), Integer scale (aspect=2) 448,92 1024x896 (exactly the 4x picture).
# Blue outside the window, the red picture inside, ten pixels either side.
border_fits() { # dump x0 y0 x1 y1 (the window, x1 and y1 just past its end)
	local f=$1 x0=$2 y0=$3 x1=$4 y1=$5
	$CHECK "$f" $((x0 - 10)) 540 0 0 255 >/dev/null && $CHECK "$f" $((x0 + 10)) 540 255 0 0 >/dev/null \
		&& $CHECK "$f" $((x1 - 10)) 540 255 0 0 >/dev/null && $CHECK "$f" $((x1 + 10)) 540 0 0 255 >/dev/null \
		&& $CHECK "$f" 960 $((y0 - 10)) 0 0 255 >/dev/null && $CHECK "$f" 960 $((y0 + 10)) 255 0 0 >/dev/null \
		&& $CHECK "$f" 960 $((y1 - 10)) 255 0 0 >/dev/null && $CHECK "$f" 960 $((y1 + 10)) 0 0 255 >/dev/null
}
for mode in "3 104 59 1816 1022 16:9" "1 367 21 1553 1059 8:7" "2 448 92 1472 988 1024x896 (4x)"; do
	set -- $mode
	T=$(newroot t35f$1)
	python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
	mkborder "$T/root/borders/games/test.png"
	printf 'border=1\naspect=%s\n' "$1" >>"$T/root/snes9x-ps5.ini"
	rc=$(run "$T" "0:0;$(QUITAT 120)" "90" "$T/root/roms/test.sfc")
	expect "[ $rc = 0 ] && border_fits $T/dump/flip00090.ppm $2 $3 $4 $5" "aspect=$1: the border's window is ${*:6} ($2,$3 to $4,$5) and the picture fills it"
	expect "grep -q '\[border\] test -> test.png (own file): window $2,$3 $(($4 - $2))x$(($5 - $3))' $T/root/logs/boot.log" "aspect=$1: boot.log names the fitted window"
	expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"
done
# g. the pause menu's Aspect ratio row (Down eight times) changes it while the game runs: 4:3 -> 8:7 (Right, one flip: picking the border
# takes longer than the key repeat's delay on the host, which would step again), the border follows at once
T=$(newroot t35g)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
mkborder "$T/root/borders/games/test.png"
echo "border=1" >>"$T/root/snes9x-ps5.ini"
pad="0:0;60:$L3R3;65:0"; t=80
for i in 1 2 3 4 5 6 7 8; do pad="$pad;$t:$DOWN;$((t + 2)):0"; t=$((t + 6)); done
rc=$(run "$T" "$pad;$((t + 6)):$RIGHT;$((t + 7)):0;$((t + 16)):$CIRCLE;$((t + 18)):0;$(QUITAT $((t + 70)))" "50,$((t + 60))" "$T/root/roms/test.sfc")
expect "[ $rc = 0 ] && grep -q '^aspect=1$' $T/root/snes9x-ps5.ini" "the pause menu's Aspect ratio row sets 8:7 (aspect=1, saved)"
expect "border_around $T/dump/flip00050.ppm" "before: the 4:3 window"
expect "border_fits $T/dump/flip$(printf %05d $((t + 60))).ppm 367 21 1553 1059" "after Resume the border's window is 8:7 and the picture fills it, without restarting the game"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"

echo "== 36. border downloads: Auto asks the helper for the game's border, it lands in borders/games and goes up while the game runs; Settings, Download all borders queues the library"
# The Bezel Project's SNES picture for the game is served by a local HTTP server (SNES9X_BORDER_URL moves the app's base address there; the
# helper just follows the address in borders/priority.txt). The first flips show the built-in frame, the later ones the downloaded border.
stop_helpers
T=$(newroot t36a)
SRV=$T/srv/GameBezels
mkborder "$SRV/Super Mario World (USA).png"
python3 tests/make_test_rom.py "$T/root/roms/Super Mario World.sfc" ntsc >/dev/null
echo "border=1" >>"$T/root/snes9x-ps5.ini"
PORT=18136
SERVER_DELAY=1 python3 tests/https_server.py "$T/srv" $PORT >/dev/null 2>&1 &
SRVPID=$!
SNES9X_PS5_ROOT=$T/root ASAN_OPTIONS=detect_leaks=0 timeout 120 "$HELPER" >"$T/helper.txt" 2>&1 &
waitfor "$T/root/logs/helper.log" "listening" || sleep 1
export SNES9X_BORDER_URL="http://127.0.0.1:$PORT/GameBezels/"
rc=$(OFFLINE= SNES9X_HOST_REALTIME=1 run "$T" "0:0;$(QUITAT 400)" "30,380" "$T/root/roms/Super Mario World.sfc")
unset SNES9X_BORDER_URL
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "grep -q '\[border\] Super Mario World: asking the helper for Super Mario World (USA).png' $T/root/logs/boot.log" "Auto, no border in the pack: the app asks the helper for The Bezel Project's name for the game"
expect "grep -q 'Super Mario World (USA).png' $T/root/borders/priority.txt" "borders/priority.txt names it"
expect "grep -q '\[borders\] Super Mario World (USA).png -> 200' $T/root/logs/helper.log && cmp -s '$T/root/borders/games/Super Mario World (USA).png' '$SRV/Super Mario World (USA).png'" "the helper downloaded it into borders/games/"
expect "$CHECK $T/dump/flip00030.ppm 30 540 $def_frame 2 >/dev/null" "the game started with the built-in frame"
expect "grep -q '\[border\] Super Mario World -> Super Mario World (USA).png (downloaded): window 261,21 1398x1038' $T/root/logs/boot.log" "the downloaded border is loaded while the game runs"
expect "border_around $T/dump/flip00380.ppm" "and drawn around the picture"
expect "grep -q '^0 1 idle' $T/root/borders/progress.txt" "borders/progress.txt: nothing left, 1 fetched"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"
kill $SRVPID 2>/dev/null
stop_helpers
# the next start: the file is in the pack, found at once, the helper is not asked
rm -f "$T/root/borders/priority.txt"
rc=$(run "$T" "0:0;$(QUITAT 60)" "" "$T/root/roms/Super Mario World.sfc")
expect "[ $rc = 0 ] && grep -q '\[border\] Super Mario World -> Super Mario World (USA).png (matched)' $T/root/logs/boot.log && ! grep -q 'asking the helper' $T/root/logs/boot.log && [ ! -e $T/root/borders/priority.txt ]" "the next start finds the downloaded border in the pack and asks for nothing"
# border_download=0: Auto never asks
T=$(newroot t36b)
python3 tests/make_test_rom.py "$T/root/roms/Super Mario World.sfc" ntsc >/dev/null
printf 'border=1\nborder_download=0\n' >>"$T/root/snes9x-ps5.ini"
rc=$(run "$T" "0:0;$(QUITAT 60)" "" "$T/root/roms/Super Mario World.sfc")
expect "[ $rc = 0 ] && ! grep -q 'asking the helper' $T/root/logs/boot.log && [ ! -e $T/root/borders/priority.txt ] && grep -q '^border_download=0$' $T/root/snes9x-ps5.ini" "border_download=0: the helper is not asked (and the setting is kept)"
# Settings > Download all borders (2.11: Up three times from the top: Back, RetroAchievements, Download all borders), with two ROMs of one game, the same game's Europe
# release (The Bezel Project has a border for each region), a Japan-only game (its border is in The Bezel Project's Super Famicom
# repository) and one ROM without a border
T=$(newroot t36c)
python3 tests/make_test_rom.py "$T/root/roms/Super Mario World (USA).sfc" ntsc >/dev/null
python3 tests/make_test_rom.py "$T/root/roms/Super Mario World.sfc" ntsc >/dev/null
python3 tests/make_test_rom.py "$T/root/roms/Super Mario World (Europe).sfc" pal >/dev/null
python3 tests/make_test_rom.py "$T/root/roms/Star Ocean (Japan).sfc" ntsc >/dev/null
python3 tests/make_test_rom.py "$T/root/roms/Totally Unknown Homebrew.sfc" ntsc >/dev/null
export SNES9X_BORDER_URL="http://127.0.0.1:$PORT/GameBezels/"
rc=$(run "$T" "0:0;30:$TRIANGLE;32:0;36:$UP;38:0;40:$UP;42:0;46:$UP;48:0;52:$CROSS;54:0;66:$CIRCLE;68:0;76:$OPTIONS;78:0;86:$CROSS;88:0" "")
unset SNES9X_BORDER_URL
expect "[ $rc = 0 ] && grep -q '\[border\] user asked for the borders of the library: 3 to download' $T/root/logs/boot.log" "Download all borders: three pictures for the library (two ROMs share one, the Europe release and the Japan-only game have their own, the unknown one has none)"
expect "[ \$(wc -l <$T/root/borders/wanted.txt) = 3 ] && grep -q '^Super Mario World (USA).png.http://127.0.0.1:$PORT/GameBezels/Super%20Mario%20World%20%28USA%29.png\$' $T/root/borders/wanted.txt && grep -q '^Super Mario World (Europe).png.http://127.0.0.1:$PORT/GameBezels/Super%20Mario%20World%20%28Europe%29.png\$' $T/root/borders/wanted.txt && grep -q '^Star Ocean (Japan).png.http://127.0.0.1:$PORT/GameBezels/Star%20Ocean%20%28Japan%29.png\$' $T/root/borders/wanted.txt" "borders/wanted.txt lists all three for the helper"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"

echo "== 37. languages: English by default; Spanish, Portuguese (Brazil), French and German translated"
TRIANGLE=1000; RIGHT=20
expect "python3 $PWD/tests/check_i18n.py $PWD/frontend/fe_i18n.cpp >/dev/null" "every translation has its five languages and the English format specifiers"
for L in 1 2 3 4; do
	T=$(newroot t27_$L)
	echo "language=$L" >>"$T/root/snes9x-ps5.ini"
	python3 tests/make_test_rom.py "$T/root/roms/Alpha (USA).sfc" ntsc >/dev/null
	# the settings (every row, the Border row's values, the Network shares screen, the controller shortcuts, Download all
	# borders), the shelf's Network tab, a game: quick save, the pause menu (every row, a state saved, the cheat
	# manager), then quit from it
	key() { pad="$pad;$f:$1;$((f + 2)):0"; f=$((f + ${2:-6})); } # one press, then the next one $2 flips later
	pad="0:0;20:$TRIANGLE;22:0"; f=30
	key $DOWN; key $DOWN
	key $RIGHT; key $RIGHT; key $RIGHT 10 # Border: Off -> Auto -> Default frame -> Off (as group 35 d)
	for i in $(seq 1 16); do key $DOWN; done # to Network shares (2.13: past Run-ahead, Rewind, Fast forward, HD Mode 7 and CPU overclock too)
	# Network shares (as group 31): Add a share, Cross on Server opens the keyboard, Circle closes it; Up to the
	# share type, Right (NFS: its rows), Circle asks to discard, Up + Cross discards; Connect again; Circle back
	key $CROSS 20; key $CROSS 20; key $CROSS 20; key $CIRCLE 20
	key $UP; key $RIGHT 20; key $CIRCLE 20; key $UP; key $CROSS 20
	key $DOWN; key $CROSS 20; key $CIRCLE 20
	key $DOWN; key $CROSS 20; key $CIRCLE 10
	key $DOWN; key $DOWN; key $CROSS 20 # Download all borders: "1 queued"
	key $DOWN; key $CIRCLE 30
	# the shelf's Network tab (as group 32 c): R1, Square scans again, L1 back to the game
	key $R1 20; key $SQUARE 30; key $L1 30
	pad="$pad;$f:$CROSS;$((f + 2)):0"; f=$((f + 150))
	pad="$pad;$f:$(printf %x $((0x$L2 | 0x$UP)));$((f + 4)):0"; f=$((f + 20))
	pad="$pad;$f:$L3R3;$((f + 4)):0"; f=$((f + 15))
	pad="$pad;$f:$DOWN;$((f + 2)):0;$((f + 8)):$CROSS;$((f + 10)):0"; f=$((f + 20))
	for i in $(seq 1 3); do pad="$pad;$f:$DOWN;$((f + 2)):0"; f=$((f + 6)); done
	pad="$pad;$f:$CROSS;$((f + 2)):0;$((f + 20)):$CIRCLE;$((f + 22)):0"; f=$((f + 30))
	for i in $(seq 1 22); do pad="$pad;$f:$DOWN;$((f + 2)):0"; f=$((f + 6)); done # to Quit Snes9x (2.13: Run-ahead, Rewind, Fast forward, HD Mode 7, CPU overclock)
	pad="$pad;$((f + 4)):$CROSS;$((f + 6)):0"
	rm -f $T/missing.txt
	rc=$(SNES9X_HOST_I18N_MISSING=$T/missing.txt run "$T" "$pad" "")
	# what was shown untranslated: only names (the shaders') and texts without words
	python3 - $T/missing.txt <<'PY' >$T/untranslated.txt
import re, sys
names = {'CRT Easymode style', 'crt-lottes', 'crt-lottes-fast', 'crt-1tap', 'crt-2tap', 'crt-hyllian-fast', 'crt-nobody',
         'newpixie-mini', 'crt-blurPi-sharp', 'crt-blurPi-soft', 'monoCRT'}
try:
    lines = open(sys.argv[1], encoding='utf-8').read().splitlines()
except FileNotFoundError:
    lines = []
for t in lines:
    if t not in names and re.search('[A-Za-z]{2}', t):
        print(t)
PY
	expect "[ $rc = 0 ] && [ -s $T/missing.txt ] && [ ! -s $T/untranslated.txt ]" "language $L: every menu text shown is translated ($(head -c 200 $T/untranslated.txt | tr '\n' '|'))"
	expect "grep -q '^language=$L$' $T/root/snes9x-ps5.ini && ls $T/root/states/*.000 >/dev/null 2>&1" "language $L: kept in the settings file; the walk reached the game (a state saved)"
	expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "language $L: no sanitizer reports"
done
# English stays the default: no setting, English on the screen (the texts pass through as they are)
T=$(newroot t27en)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
rc=$(SNES9X_HOST_I18N_MISSING=$T/missing.txt run "$T" "0:0;100:$L3R3;105:0;120:$UP;122:0;130:$CROSS;132:0" "" "$T/root/roms/test.sfc")
expect "[ $rc = 0 ] && [ ! -s $T/missing.txt ] && grep -q '^language=0$' $T/root/snes9x-ps5.ini" "English by default (language=0): nothing is looked up"
# Settings, Language (Up nine times from Shader: Back, RetroAchievements (2.11), Download all borders, Repair missing
# covers, Controller shortcuts, Network shares, Updates, Debug logs, Language), Right: Spanish, saved
T=$(newroot t27b)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
pad="0:0;30:$TRIANGLE;32:0"; f=50
for i in $(seq 1 9); do pad="$pad;$f:$UP;$((f + 2)):0"; f=$((f + 8)); done
pad="$pad;$f:$RIGHT;$((f + 2)):0;$((f + 20)):$CIRCLE;$((f + 22)):0;$((f + 40)):$OPTIONS;$((f + 42)):0;$((f + 50)):$CROSS;$((f + 52)):0"
rc=$(run "$T" "$pad" "")
expect "[ $rc = 0 ] && grep -q '^language=1$' $T/root/snes9x-ps5.ini" "Settings, Language, Right: Spanish (language=1) saved"

echo "== 38. Smooth picture (2.8): bilinear scaling when the picture isn't a whole multiple, shader Off; the Settings row"
# a. the Settings row (Triangle, Down four times: Shader, Aspect ratio, Border, Scanlines, Smooth picture), Right: on, saved
T=$(newroot t38a)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
pad="0:0;30:$TRIANGLE;32:0"; f=50
for i in 1 2 3 4; do pad="$pad;$f:$DOWN;$((f + 2)):0"; f=$((f + 8)); done
pad="$pad;$f:$RIGHT;$((f + 2)):0;$((f + 20)):$CIRCLE;$((f + 22)):0;$((f + 40)):$OPTIONS;$((f + 42)):0;$((f + 50)):$CROSS;$((f + 52)):0"
rc=$(run "$T" "$pad" "")
expect "[ $rc = 0 ] && grep -q '^smooth=1$' $T/root/snes9x-ps5.ini" "Settings, Smooth picture, Right: on (smooth=1) saved"
# b. 4:3 with smooth=1: the picture is filtered (boot.log says so) and still fills 240..1680 in the game's colour, edges included
T=$(newroot t38b)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
echo "smooth=1" >>"$T/root/snes9x-ps5.ini"
rc=$(run "$T" "0:0;$(QUITAT 100)" "60" "$T/root/roms/test.sfc")
expect "[ $rc = 0 ] && grep -q '\[video\] picture 256x224, 4:3, smooth -> 240,0 1440x1080' $T/root/logs/boot.log" "4:3 with Smooth picture: boot.log says smooth"
expect "$CHECK $T/dump/flip00060.ppm 236 540 0 0 0 >/dev/null && $CHECK $T/dump/flip00060.ppm 241 540 255 0 0 >/dev/null && $CHECK $T/dump/flip00060.ppm 1678 1079 255 0 0 >/dev/null && $CHECK $T/dump/flip00060.ppm 1683 540 0 0 0 >/dev/null" "the picture keeps its place and colour up to its edges"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"
# c. Integer scale (a whole multiple): sharp as before, even with smooth=1
T=$(newroot t38c)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
printf 'smooth=1\naspect=2\nscanlines=1\n' >>"$T/root/snes9x-ps5.ini"
rc=$(run "$T" "0:0;$(QUITAT 100)" "60" "$T/root/roms/test.sfc")
expect "[ $rc = 0 ] && grep -q '\[video\] picture 256x224, Integer[^,]*, scanlines -> 448,92' $T/root/logs/boot.log" "Integer scale: not filtered (a whole multiple)"
expect "$CHECK $T/dump/flip00060.ppm 960 95 127 0 0 >/dev/null && $CHECK $T/dump/flip00060.ppm 960 93 255 0 0 >/dev/null" "scanlines as before"

echo "== 39. 7-Zip archives (2.9): a .7z is named by the CRC it stores and covered like its .zip twin, plays the same picture, finds its cheats, works on a share; a CD image, a password and a cut archive are refused with the reason"
# (tests/make_7z.py packs with the standard library; the 7z reader's own test, test-7z, reads py7zr's archives)
# a. the shelf: one ROM (forged to Donkey Kong Country (USA) (Rev 2)) as a/twin.7z and as b/twin.zip; a ROM behind a
#    512-byte copier header in hdr.7z (forged to Chrono Trigger (USA)). Shelf order: Chrono Trigger, DKC (7z), DKC (zip).
T=$(newroot t39a)
T39A=$T
SRV=$T/srv/Named_Boxarts; mkdir -p "$SRV" "$T/root/roms/a" "$T/root/roms/b"
python3 - "$SRV" <<'PY'
import sys
from PIL import Image
Image.new('RGB', (512, 357), (0, 255, 0)).save(sys.argv[1] + '/Donkey Kong Country (USA) (Rev 2).png')
PY
python3 tests/make_test_rom.py "$T/dkc.sfc" ntsc >/dev/null
python3 tests/forge_crc.py "$T/dkc.sfc" $(grep -P "\tDonkey Kong Country \(USA\) \(Rev 2\)$" frontend/data/snes-nointro.tsv | cut -f1) >/dev/null
python3 tests/make_7z.py "$T/root/roms/a/twin.7z" "dkc.sfc=$T/dkc.sfc"
python3 -c "import zipfile,sys; z=zipfile.ZipFile(sys.argv[1],'w',zipfile.ZIP_DEFLATED); z.write(sys.argv[2],'dkc.sfc'); z.close()" "$T/root/roms/b/twin.zip" "$T/dkc.sfc"
python3 tests/make_test_rom.py "$T/ct.sfc" ntsc >/dev/null
head -c 1020 /dev/zero >>"$T/ct.sfc" # forged below to 33 KiB: with the header, 512 past a whole KiB
python3 tests/forge_crc.py "$T/ct.sfc" $(grep -P "\tChrono Trigger \(USA\)$" frontend/data/snes-nointro.tsv | cut -f1) >/dev/null
(head -c 512 /dev/zero; cat "$T/ct.sfc") >"$T/ct.smc"
python3 tests/make_7z.py "$T/root/roms/hdr.7z" "readme.txt=$PWD/tests/make_7z.py" "ct.smc=$T/ct.smc"
PORT=18082
(cd "$T/srv" && exec python3 -m http.server $PORT --bind 127.0.0.1 >/dev/null 2>&1) &
SRVPID=$!
sleep 1
RIGHT=20
rc=$(OFFLINE= COVER_URL="http://127.0.0.1:$PORT/Named_Boxarts/\${name}.png" SNES9X_HOST_REALTIME=1 run "$T" \
	"0:0;180:$RIGHT;182:0;230:$RIGHT;232:0;280:$OPTIONS;282:0;290:$CROSS;292:0" "220,270")
kill $SRVPID 2>/dev/null
expect "[ $rc = 0 ]" "exit code 0 (got $rc)"
expect "grep -q 'a/twin.7z -> \"Donkey Kong Country (USA) (Rev 2)\" (by CRC)' $T/root/logs/boot.log && grep -q 'b/twin.zip -> \"Donkey Kong Country (USA) (Rev 2)\" (by CRC)' $T/root/logs/boot.log" "the .7z is named by its stored CRC, as its .zip twin"
c7=$(grep -F "$T/root/roms/a/twin.7z" "$T/root/covers/crc-cache.txt" | cut -f4); cz=$(grep -F "$T/root/roms/b/twin.zip" "$T/root/covers/crc-cache.txt" | cut -f4)
expect "[ -n '$c7' ] && [ '$c7' = '$cz' ]" "the CRC cache keeps the same CRC for both ($c7 / $cz)"
expect "grep -q 'hdr.7z -> \"Chrono Trigger (USA)\" (by CRC)' $T/root/logs/boot.log" "a ROM with a copier header in a .7z: named by the CRC of its data (header left out)"
expect "[ -f '$T/root/covers/Donkey Kong Country (USA) (Rev 2).png' ]" "the cover was downloaded"
expect "$CHECK $T/dump/flip00220.ppm 960 420 0 255 0 >/dev/null && $CHECK $T/dump/flip00270.ppm 960 420 0 255 0 >/dev/null" "the .7z and the .zip show the same (green) cover"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"
# b. played: EarthBound.7z and its EarthBound.zip twin give the same picture; the .7z finds EarthBound (USA).cht
pic() { # dir archive -> plays it, flip 90 dumped
	mkdir -p "$1/root/cheats"
	printf 'cheats = 2\ncheat0_desc = "Infinite Health"\ncheat0_code = "8251-57D6"\ncheat0_enable = false\ncheat1_desc = "Raw Action Replay"\ncheat1_code = "7E0DBE63"\ncheat1_enable = false\n' >"$1/root/cheats/EarthBound (USA).cht"
	run "$1" "0:0;$(QUITAT 120)" "90" "$2"
}
T=$(newroot t39b)
python3 tests/make_test_rom.py "$T/eb.sfc" ntsc >/dev/null
python3 tests/make_7z.py "$T/root/roms/EarthBound.7z" "EarthBound.sfc=$T/eb.sfc"
rc=$(pic "$T" "$T/root/roms/EarthBound.7z")
T2=$(newroot t39b2)
python3 -c "import zipfile,sys; z=zipfile.ZipFile(sys.argv[1],'w',zipfile.ZIP_DEFLATED); z.write(sys.argv[2],'EarthBound.sfc'); z.close()" "$T2/root/roms/EarthBound.zip" "$T/eb.sfc"
rc2=$(pic "$T2" "$T2/root/roms/EarthBound.zip")
expect "[ $rc = 0 ] && [ $rc2 = 0 ]" "both launched and quit (got $rc, $rc2)"
expect "grep -q '\[emu\] 7z .*EarthBound.7z: EarthBound.sfc, 32768 bytes' $T/root/logs/boot.log" "the ROM was unpacked from the .7z"
expect "$CHECK $T/dump/flip00090.ppm 960 540 255 0 0 >/dev/null && cmp -s $T/dump/flip00090.ppm $T2/dump/flip00090.ppm" "the game runs: the same picture as the .zip's"
expect "grep -q 'Loaded 2 cheats from EarthBound (USA).cht' $T/root/logs/boot.log" "EarthBound.7z finds EarthBound (USA).cht"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt $T2/out.txt" "no sanitizer reports"
# c. refused, the reason in the notification and the message (Spanish for the password, to see it translated)
refuse() { # dir archive -> exit code; the message is dismissed with Cross, then the shelf quits
	run "$1" "0:0;60:$CROSS;62:0;100:$OPTIONS;102:0;110:$CROSS;112:0" "50" "$2"
}
T=$(newroot t39c)
printf 'FILE "Game.bin" BINARY\n  TRACK 01 MODE1/2352\n    INDEX 01 00:00:00\n' >"$T/game.cue"
python3 tests/make_7z.py "$T/root/roms/Disc Game.7z" "Game.cue=$T/game.cue" "Game.bin=$T39A/dkc.sfc"
rc=$(refuse "$T" "$T/root/roms/Disc Game.7z")
expect "[ $rc = 0 ] && grep -q 'notify.*could not open .*Disc Game.7z - The 7z archive holds a CD image' $T/root/logs/boot.log" "a CD image in a .7z: refused, and the notification says why"
expect "! $CHECK $T/dump/flip00050.ppm 960 540 0 0 0 >/dev/null 2>&1" "the message box is up (flip 50)"
T=$(newroot t39d)
echo "language=1" >>"$T/root/snes9x-ps5.ini"
cp tests/7z/enc-header.7z "$T/root/roms/Locked.7z"
rc=$(refuse "$T" "$T/root/roms/Locked.7z")
expect "[ $rc = 0 ] && grep -q 'Locked.7z - El archivo 7z tiene contraseña' $T/root/logs/boot.log" "a password: refused, the reason in Spanish"
T=$(newroot t39e)
head -c 200 "$T39A/root/roms/a/twin.7z" >"$T/root/roms/Cut.7z"
rc=$(refuse "$T" "$T/root/roms/Cut.7z")
expect "[ $rc = 0 ] && grep -q 'Cut.7z - The 7z archive is damaged' $T/root/logs/boot.log" "a cut archive: refused as damaged"
expect "! grep -q 'runtime error\|AddressSanitizer' $WORK/t39c/out.txt $WORK/t39d/out.txt $T/out.txt" "no sanitizer reports"
# d. on a share: a .7z there is listed, named in the background by the CRC it stores, and plays (read through netfs)
T=$(newroot t39f)
mkdir -p "$T/share"
cp "$T39A/root/roms/a/twin.7z" "$T/share/twin.7z"
echo "smb://10.0.0.5/games" >"$T/root/shares.txt"
rc=$(SNES9X_HOST_REALTIME=1 MAXFLIPS=700 SNES9X_HOST_NETFS_DIR="$T/share" run "$T" "0:0;150:$CROSS;152:0;$(QUITAT 450)" "300")
expect "[ $rc = 0 ] && grep -q '\[emu\] 7z /smb/10.0.0.5/games/twin.7z: dkc.sfc, 32772 bytes' $T/root/logs/boot.log" "the .7z on the share was launched from the shelf and unpacked"
expect "$CHECK $T/dump/flip00300.ppm 960 540 255 0 0 >/dev/null" "and it runs"
expect "grep -q '/smb/10.0.0.5/games/twin.7z.*$c7' $T/root/covers/crc-cache.txt" "its stored CRC was read over the share and kept"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"

echo "== 40. network naming (2.9): a read error on a share is not remembered as a failure; Settings pauses the CRC pass; a rescan that changes nothing leaves the covers alone"
# a. every read of the two ROMs fails with EIO while the share stays connected (SNES9X_HOST_NETFS_EIO): the pass tries both,
#    remembers no failure, and the rescan its end brings (nothing changed) does not start the covers again
T=$(newroot t40a)
mkdir -p "$T/share"
python3 tests/make_test_rom.py "$T/share/dkc.sfc" ntsc >/dev/null
python3 tests/forge_crc.py "$T/share/dkc.sfc" $(grep -P "\tDonkey Kong Country \(USA\) \(Rev 2\)$" frontend/data/snes-nointro.tsv | cut -f1) >/dev/null
python3 tests/make_7z.py "$T/share/twin.7z" "dkc.sfc=$T/share/dkc.sfc"
echo "smb://10.0.0.5/games" >"$T/root/shares.txt"
rc=$(SNES9X_HOST_NETFS_EIO=dkc.sfc,twin.7z SNES9X_HOST_REALTIME=1 MAXFLIPS=420 SNES9X_HOST_NETFS_DIR="$T/share" run "$T" "0:0" "")
expect "grep -q 'network CRC pass: 2 ROM(s) read\$' $T/root/logs/boot.log" "read errors: the pass tried both"
expect "! grep -qs 'dkc.sfc.*fail' $T/root/covers/crc-cache.txt && ! grep -qs 'twin.7z.*fail' $T/root/covers/crc-cache.txt" "and remembered no failure"
after=$(sed -n '/network CRC pass/,$p' "$T/root/logs/boot.log")
expect "echo \"\$after\" | grep -q '\[games\] [0-9]* ROM(s)' && ! echo \"\$after\" | grep -q '\[covers\] [0-9]* game(s)'" "the rescan after the pass changed nothing: the covers were not started again"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"
rc=$(SNES9X_HOST_REALTIME=1 MAXFLIPS=420 SNES9X_HOST_NETFS_DIR="$T/share" run "$T" "0:0" "")
expect "grep -q 'dkc.sfc -> \"Donkey Kong Country (USA) (Rev 2)\" (by CRC)' $T/root/logs/boot.log && grep -q 'twin.7z -> \"Donkey Kong Country (USA) (Rev 2)\" (by CRC)' $T/root/logs/boot.log" "the next start reads both again and names them"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"
# b. Settings (Triangle) while the pass reads a ROM (3 s a read): the pass stops first (Settings > Network shares may connect the
#    shares again, which needs no other netfs call running); the ROM it was reading is read again once Settings is left
T=$(newroot t40b)
mkdir -p "$T/share"
python3 tests/make_test_rom.py "$T/share/dkc.sfc" ntsc >/dev/null
python3 tests/forge_crc.py "$T/share/dkc.sfc" $(grep -P "\tDonkey Kong Country \(USA\) \(Rev 2\)$" frontend/data/snes-nointro.tsv | cut -f1) >/dev/null
echo "smb://10.0.0.5/games" >"$T/root/shares.txt"
TRIANGLE=1000
rc=$(SNES9X_HOST_NETFS_DELAY_MS=3000 SNES9X_HOST_REALTIME=1 MAXFLIPS=900 SNES9X_HOST_NETFS_DIR="$T/share" run "$T" "0:0;60:$TRIANGLE;62:0;90:$CIRCLE;92:0" "")
expect "grep -q 'network CRC pass: 0 ROM(s) read (stopped)' $T/root/logs/boot.log" "Settings stops the pass while it reads"
expect "grep -q 'dkc.sfc -> \"Donkey Kong Country (USA) (Rev 2)\" (by CRC)' $T/root/logs/boot.log" "and, once Settings is left, the ROM it was reading is read again and named"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"

echo "== 41. the 2.10 audit: the eboot's imports and C++ runtime, the version reaches every object, a failed allocation throws, the helper's HTTP limits, the shelf without threads, the crash report, ShadowMount+'s folder, 2.10 after 2.9"
SDKLIB=${PS5_PAYLOAD_SDK:-/opt/ps5-payload-sdk}/target/lib
stop41() { pkill -f 'build/host/snes9x-ps5-(installer|helper)' 2>/dev/null; pkill -f 'http.server 1[89][0-9][0-9][0-9]' 2>/dev/null; sleep 0.3; }
waitfor41() { for i in $(seq 1 100); do grep -q "$2" "$1" 2>/dev/null && return 0; sleep 0.1; done; return 1; }
QUIT41() { echo "$1:$L3R3;$(($1 + 5)):0;$(($1 + 20)):$UP;$(($1 + 21)):0;$(($1 + 30)):$CROSS;$(($1 + 31)):0"; }
# a. the PIE of the last make ps5 (build/app/snes9x-pie.elf): the eleven modules 2.9 loads, no C++ runtime import, and its
#    own personality routine, which every CIE names through a slot relocated to it (2.9: an R_X86_64_64 to the import)
if [ -f build/app/snes9x-pie.elf ] && [ -d "$SDKLIB" ]; then
	python3 tools/check_imports.py build/app/snes9x-pie.elf "$SDKLIB" >"$WORK/imports.txt" 2>&1
	rc=$?
	expect "[ $rc = 0 ] && grep -q '^check_imports: ok' $WORK/imports.txt && ! grep -q 'libkernel_sys\|libkernel_web' $WORK/imports.txt" "the app's PIE: only allowed modules, every import found in one of them, no C++ runtime import"
	if command -v llvm-dwarfdump-18 >/dev/null && command -v llvm-readelf-18 >/dev/null; then
		P=build/app/snes9x-pie.elf
		pers=$(llvm-readelf-18 -sW $P | awk '$NF=="__gxx_personality_v0" && $2 != "0000000000000000" {print $2}' | sed 's/^0*//' | head -1)
		slots=$(llvm-dwarfdump-18 --eh-frame $P 2>/dev/null | awk '/Personality Address/ {print $3}' | sed 's/^0*//' | sort -u)
		hdr=$(llvm-readelf-18 -SW $P | awk '$2==".eh_frame_hdr" {print $4}' | sed 's/^0*//')
		ok=1
		[ -n "$pers" ] && [ -n "$slots" ] || ok=0
		for s in $slots; do llvm-readelf-18 -rW $P | grep -qi "^0*$s .*R_X86_64_RELATIVE *0*$pers\$" || ok=0; done
		llvm-readelf-18 -sW $P | awk '$NF=="__eh_frame_hdr_start" {print $2}' | grep -qi "0*$hdr\$" || ok=0
		expect "[ $ok = 1 ]" "the eboot's exceptions: its own __gxx_personality_v0 (0x$pers), every CIE's personality slot ($(echo $slots | tr ' ' ,)) relocated to it"
		expect "llvm-readelf-18 -sW $P | awk '\$NF==\"_Znwm\" && \$5==\"LOCAL\"' | grep -q . && llvm-readelf-18 -sW $P | awk '\$NF==\"__cxa_throw\" && \$5==\"LOCAL\"' | grep -q ." "operator new and __cxa_throw are the eboot's own"
	fi
else
	echo "  (skipped: build/app/snes9x-pie.elf or the SDK isn't there -- make ps5 first)"
fi
# the check itself refuses what crashed the other ports: statfs (libkernel_sys), the personality routine, __dynamic_cast
if [ -d "$SDKLIB" ] && command -v ld.lld >/dev/null && command -v clang >/dev/null; then
	mkdir -p "$WORK/imp"
	printf 'int statfs(const char*, void*);\nint _start(void) { return statfs("/", 0); }\n' >"$WORK/imp/bad.c"
	clang -fPIC -c -o "$WORK/imp/bad.o" "$WORK/imp/bad.c" &&
		ld.lld -pie --no-dynamic-linker -e _start -o "$WORK/imp/bad.elf" "$WORK/imp/bad.o" --as-needed "$SDKLIB/libkernel.so" "$SDKLIB/libkernel_sys.so"
	python3 tools/check_imports.py "$WORK/imp/bad.elf" "$SDKLIB" >"$WORK/imp/out.txt" 2>&1
	rc=$?
	expect "[ $rc = 1 ] && grep -q 'NEEDED libkernel_sys.sprx: not a module the app may load' $WORK/imp/out.txt && grep -q 'import statfs: not in an allowed module (only in libkernel_sys.so)' $WORK/imp/out.txt" "a PIE importing statfs: refused, naming libkernel_sys"
	for sym in __gxx_personality_v0 __dynamic_cast __cxa_get_globals; do
		printf 'extern char %s;\nvoid* p = &%s;\nint _start(void) { return p != 0; }\n' $sym $sym >"$WORK/imp/$sym.c"
		clang -fPIC -c -o "$WORK/imp/$sym.o" "$WORK/imp/$sym.c" &&
			ld.lld -pie --no-dynamic-linker -e _start -o "$WORK/imp/$sym.elf" "$WORK/imp/$sym.o" --as-needed "$SDKLIB/libkernel.so" "$SDKLIB/libSceLibcInternal.so"
		python3 tools/check_imports.py "$WORK/imp/$sym.elf" "$SDKLIB" >"$WORK/imp/$sym.txt" 2>&1
		rc=$?
		expect "[ $rc = 1 ] && grep -q 'import $sym: the C++ runtime .* must be the eboot.s own' $WORK/imp/$sym.txt" "a PIE importing $sym from the system: refused"
	done
	make -s --eval 'print-app-stubs: ; @echo $(APP_STUBS)' print-app-stubs >"$WORK/imp/stubs.txt" 2>&1
	expect "grep -q '/libkernel.so' $WORK/imp/stubs.txt && ! grep -q 'libkernel_sys\|libkernel_web' $WORK/imp/stubs.txt" "the app's link takes no libkernel_sys / libkernel_web stub"
	expect "make -n -p build/app/snes9x-pie.elf 2>/dev/null | grep -A2 '^build/app/snes9x-pie.elf:' | grep -q check_imports.py" "make ps5 runs the check on every link of the PIE"
else
	echo "  (skipped: no SDK, ld.lld or clang for the check's own test)"
fi
# b. a new VERSION (TITLE_ID, UPDATE_REPO) rebuilds what is built with it; the same one rebuilds nothing; an asset rebuilds
#    the object it is built into (2.9: recipe-less pattern rules, nothing)
cp -p build/defs.stamp "$WORK/defs.stamp.keep" 2>/dev/null
make -n build/host/snes9x-ps5-host build/host/snes9x-ps5-installer VERSION=9.8.7 >"$WORK/t41-make-new.txt" 2>&1
[ -f "$WORK/defs.stamp.keep" ] && cp -p "$WORK/defs.stamp.keep" build/defs.stamp
make -n build/host/snes9x-ps5-host build/host/snes9x-ps5-installer >"$WORK/t41-make-same.txt" 2>&1
[ -f "$WORK/defs.stamp.keep" ] && cp -p "$WORK/defs.stamp.keep" build/defs.stamp
expect "grep -q 'main-boot.cpp' $WORK/t41-make-new.txt && grep -q 'installer_main.cpp' $WORK/t41-make-new.txt && grep -q 'fe_shelf.cpp' $WORK/t41-make-new.txt && ! grep -q 'memmap.cpp' $WORK/t41-make-new.txt" "a new VERSION: the objects that carry it are built again, not the core (make -n)"
expect "! grep -q 'main-boot.cpp\|installer_main.cpp' $WORK/t41-make-same.txt" "... the same VERSION: nothing built again"
make -s --eval 'audit-rm-stamp: ; @rm -f build/defs.stamp' audit-rm-stamp build/defs.stamp >"$WORK/t41-make-clean.txt" 2>&1
rc=$?
stamp=$(cat build/defs.stamp 2>/dev/null)
[ -f "$WORK/defs.stamp.keep" ] && cp -p "$WORK/defs.stamp.keep" build/defs.stamp
expect "[ $rc = 0 ] && [ \"$stamp\" = \"$VER PPSA99922 MisterTemaki/snes9xPS5\" ]" "the stamp removed during the run (make clean <target>): made again (exit $rc)"
deps_ok=1
for pair in frontend/data/cacert.pem:fe_tlshttp frontend/data/snes-nointro.tsv:fe_games frontend/data/snes-cover-index.txt:fe_covers \
	frontend/assets/borders/default.png:fe_border frontend/data/snes-border-index.txt:fe_borderfetch \
	frontend/assets/fonts/Roboto-Regular.ttf:fe_text third_party/lzma7z/7z.h:fe_7z; do
	make -n -W "${pair%%:*}" "build/host/port/frontend/${pair##*:}.o" 2>&1 | grep -q "frontend/${pair##*:}.cpp" || { deps_ok=0; echo "    not rebuilt: ${pair##*:}.o for ${pair%%:*}"; }
done
expect "[ $deps_ok = 1 ]" "a changed table, CA list, font, border or LZMA header rebuilds the object it is built into"
# c. the eboot's operator new (mitrt/src/ps5rt_new.cpp): a failed allocation is std::bad_alloc
mkdir -p "$WORK/t41-new"
cat >"$WORK/t41-new/main.cpp" <<'EOF'
#include <cstdint>
#include <cstdio>
#include <new>
int main()
{
	int caught = 0;
	volatile size_t huge = SIZE_MAX / 2 + 1;
	try { void* p = ::operator new(huge); ::operator delete(p); } catch (const std::bad_alloc&) { caught++; }
	try { char* p = new char[huge]; delete[] p; } catch (const std::bad_alloc&) { caught++; }
	try { void* p = ::operator new(huge, std::align_val_t(64)); ::operator delete(p, std::align_val_t(64)); } catch (const std::bad_alloc&) { caught++; }
	void* q = ::operator new(huge, std::nothrow);
	void* r = ::operator new(16);
	::operator delete(r);
	std::printf("caught %d, nothrow %s\n", caught, q ? "allocated" : "null");
	return caught == 3 && !q ? 0 : 1;
}
EOF
g++ -std=c++20 -O1 -fno-rtti -o "$WORK/t41-new/rt" "$WORK/t41-new/main.cpp" mitrt/src/ps5rt_new.cpp -Wno-alloc-size-larger-than >"$WORK/t41-new/build.txt" 2>&1
"$WORK/t41-new/rt" >"$WORK/t41-new/out.txt" 2>&1
rc=$?
expect "[ $rc = 0 ] && grep -q 'caught 3, nothrow null' $WORK/t41-new/out.txt" "the eboot's operator new: a failed allocation throws std::bad_alloc (new, new[], aligned), nothrow gives null (got $rc: $(head -c 80 $WORK/t41-new/out.txt))"
# c2. the MIT runtime (mitrt/, ps5-native-runtime-mit 67bb3df, 2.12): its own host tests (the start-up entered as the
# loader would, every operator new / delete form, netdb on a fake resolver, a libc.prx written twice and checked) and
# the platform layer's (the C locale functions among them); the boilerplate's start-up, allocator and libc.prx builder
# are gone; the last PS5 link has mitrt's objects, none of the boilerplate's, and of the SDK's libc.a only the
# allow-listed members (no GPL no-locale.o or netdb.o)
sh mitrt/tests/host_test.sh "$WORK/t41-mitrt" >"$WORK/t41-mitrt.txt" 2>&1
rc=$?
expect "[ $rc = 0 ] && grep -q '^test_start: ok' $WORK/t41-mitrt.txt && grep -q '^test_new: ok' $WORK/t41-mitrt.txt && grep -q '^test_netdb: ok' $WORK/t41-mitrt.txt && grep -q '^host_test: ok' $WORK/t41-mitrt.txt" "mitrt's host tests: start-up order and exit status, operator new / delete, netdb on a fake resolver, libc.prx (got $rc: $(grep -m1 '^FAIL' $WORK/t41-mitrt.txt))"
sh mitrt/platform/tests/host_test.sh "$WORK/t41-platform" >"$WORK/t41-platform.txt" 2>&1
rc=$?
expect "[ $rc = 0 ] && grep -q 'platform host_test: ok' $WORK/t41-platform.txt" "mitrt's platform layer's host tests (the C locale functions the eboot links: ps5rt_locale.c) (got $rc: $(grep -m1 '^FAIL' $WORK/t41-platform.txt))"
expect "! git ls-files --error-unmatch proto/native/tooling/native/app_crt.cpp proto/native/tooling/native/app_cpp_runtime.cpp proto/native/tooling/native/libc_builder.cpp >/dev/null 2>&1" "the boilerplate's start-up, allocator and libc.prx builder are gone from the tree"
if [ -f build/app/snes9x-pie.trace ] && [ -f build/app/libc.raw.elf ]; then
	TR=build/app/snes9x-pie.trace
	expect "grep -q '^build/app/ps5rt_start.o\$' $TR && grep -q '^build/app/ps5rt_new.o\$' $TR && grep -q '^build/app/ps5rt_netdb.o\$' $TR && grep -q '^build/app/ps5rt_locale.o\$' $TR && ! grep -q 'proto/native/\|app_crt\.o\|app_cpp_runtime\.o' $TR" "the last PS5 link: mitrt's start-up, allocator, netdb and C locale linked, no object of the boilerplate"
	members=$(grep -F 'libc.a(' $TR | sed 's|.*libc\.a(\([^)]*\)).*|\1|' | sort -u | tr '\n' ' ')
	expect "[ -n \"$members\" ] && [ -z \"\$(echo $members | tr ' ' '\\n' | grep -vxF -e assert.o -e arc4random.o -e emutls.o)\" ] && ! grep -q 'libc\\.a(no-locale\\.o)\\|libc\\.a(netdb\\.o)' $TR" "the last PS5 link: of the SDK's libc.a only assert.o, arc4random.o and emutls.o (no GPL no-locale.o or netdb.o; linked: ${members:-none})"
	expect "(cd build/app && sha256sum --check --strict --status $(pwd)/mitrt/libc.prx.sha256) && python3 -B mitrt/tests/check_prx.py build/app/libc.raw.elf mitrt/libc/exports.txt >$WORK/t41-prx.txt" "the last PS5 build's libc.prx: checked and the pinned digest"
else
	echo "  (skipped: no PS5 build here, so no link trace or libc.prx to check: make ps5 first)"
fi
expect "! git ls-files --error-unmatch proto/native/tooling/native/ps5-pie.ld proto/native/tooling/native/ehframe.ld proto/native/tooling/native/app-symbols.map proto/native/tooling/native/localize.map >/dev/null 2>&1 && grep -q 'PIE_LD := \$(MITRT)/platform/link/ps5rt-pie.ld' Makefile" "the app's PIE is laid out by mitrt's linker scripts (MIT), the boilerplate's are gone"
# d. the start-up self-test (debug logs on): our throw and libc++'s caught (bad_alloc only on the console)
T=$(newroot t41-exc)
rc=$(run "$T" "0:0;30:$OPTIONS;32:0;40:$CROSS;42:0" "")
expect "grep -q \"\[boot\] exceptions: ok (our throw caught, libc++'s std::invalid_argument caught, operator new's std::bad_alloc not tried on the host)\" $T/root/logs/boot.log" "the start-up self-test: exceptions: ok"
# e. the helper's HTTP client: a chunk size near 2^64 is over the limit at once (it wrapped round and read on)
stop41
T=$(newroot t41-chunk)
mkdir -p "$T/root/covers"
OPORT=$((18000 + RANDOM % 1900))
python3 tests/odd_http_server.py $OPORT bigchunk 2>"$T/server.txt" &
osp=$!
sleep 0.5
printf 'Big.png\thttp://127.0.0.1:%s/big.png\n' $OPORT >"$T/root/covers/wanted.txt"
SNES9X_PS5_ROOT=$T/root ASAN_OPTIONS=detect_leaks=0 timeout 8 "$HELPER" >"$T/helper.txt" 2>&1
kill $osp 2>/dev/null; wait $osp 2>/dev/null
stop41
H="$T/root/logs/helper.log"
expect "grep -q 'GET http://127.0.0.1:$OPORT/big.png -> -2,' $H && ! grep -q 'a chunk stopped' $H" "a chunk bigger than the answer may be: refused at once as too big (-2), not read on"
expect "[ \$(grep -c 'GET /big.png' $T/server.txt) = 1 ] && [ ! -e $T/root/covers/Big.png ]" "... asked once, nothing saved"
# f. a redirect from HTTPS down to plain HTTP isn't followed
C=$WORK/t41-certs; rm -rf "$C"; mkdir -p "$C"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "$C/ca.key" -out "$C/ca.pem" -days 30 -subj "/CN=Snes9x PS5 Test CA" 2>/dev/null
openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "$C/srv.key" -out "$C/srv.csr" -subj "/CN=localhost" 2>/dev/null
printf 'subjectAltName=DNS:localhost\nbasicConstraints=CA:FALSE\n' >"$C/ext.cnf"
openssl x509 -req -in "$C/srv.csr" -CA "$C/ca.pem" -CAkey "$C/ca.key" -CAcreateserial -out "$C/srv.pem" -days 30 -extfile "$C/ext.cnf" 2>/dev/null
T=$(newroot t41-down)
mkdir -p "$T/root/covers"
HPORT=$((18000 + RANDOM % 1900))
python3 tests/odd_http_server.py $HPORT bigchunk 2>"$T/plain.txt" &
p1=$!
python3 tests/odd_http_server.py $((HPORT + 1)) downgrade "$C/srv.pem" "$C/srv.key" "http://127.0.0.1:$HPORT/big.png" 2>"$T/tls.txt" &
p2=$!
sleep 0.6
printf 'Down.png\thttps://localhost:%s/down.png\n' $((HPORT + 1)) >"$T/root/covers/wanted.txt"
SNES9X_EXTRA_CA=$C/ca.pem SNES9X_PS5_ROOT=$T/root ASAN_OPTIONS=detect_leaks=0 timeout 6 "$HELPER" >"$T/helper.txt" 2>&1
kill $p1 $p2 2>/dev/null; wait $p1 $p2 2>/dev/null
stop41
H="$T/root/logs/helper.log"
expect "grep -q 'GET /down.png' $T/tls.txt && grep -q 'from HTTPS to plain HTTP: not followed' $H && ! grep -q 'GET' $T/plain.txt" "a redirect from https:// to http://: not followed, the plain server never asked"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/helper.txt" "no sanitizer reports"
# g. the shelf when the system refuses every new thread: it draws, and a game starts (its render pool counted threads that
#    never started and waited for them for ever)
T=$(newroot t41-nothreads)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
rc=$(SNES9X_HOST_NO_THREADS=1 MAXFLIPS=600 run "$T" "0:0;60:$CROSS;62:0;$(QUIT41 200)" "")
expect "[ $rc = 0 ] && grep -q 'loading .*test.sfc' $T/root/logs/boot.log && grep -q '\[emu\] start: running' $T/root/logs/boot.log" "no threads at all: the shelf works and the game starts (exit $rc)"
# h. the crash report with rbp holding no frame (-O3 code): the stack scan first, the report whole
T=$(newroot t41-crash)
SNES9X_HOST_CRASH_HANDLER=1 SNES9X_HOST_CRASH_TEST=1 SNES9X_PS5_ROOT=$T/root SNES9X_PS5_HOMEBREW=$T/homebrew \
	ASAN_OPTIONS=detect_leaks=0:handle_segv=0:allow_user_segv_handler=1 timeout 30 "$BIN" >"$T/out.txt" 2>&1
rc=$?
B=$T/root/logs/boot.log
expect "[ $rc = 1 ] && grep -q '== CRASH ==' $B && grep -q 'signal 11 (SIGSEGV)' $B && grep -q 'stage\[boot\] = crash test' $B && grep -q '== END CRASH ==' $B" "a fault with a garbage rbp: the crash report is written whole (exit $rc)"
# i. ShadowMount+: the payload and the helper's updates go to the folder the console runs the app from (here a USB drive's
#    folder, nullfs-mounted on /system_ex/app/PPSA99922), never a second copy in /data/homebrew; an image is said, not written
stop41
T=$(newroot t41-place)
# the mount table's names are cut at 87 bytes, as the console's: with a long work dir the folders live under a short one
M=$T; [ ${#T} -le 56 ] || M=$(mktemp -d /tmp/snes41.XXXXXX)
SX=$M/sysex; U=$M/usb0/homebrew/PPSA99922
SNES9X_PS5_ROOT=$T/root SNES9X_PS5_HOMEBREW=$T/homebrew SNES9X_PS5_APPMETA=$T/appmeta ASAN_OPTIONS=detect_leaks=0 timeout 60 "$INSTALLER" >"$T/inst0.txt" 2>&1 &
waitfor41 $T/root/logs/installer.log 'listening on 127.0.0.1'
stop41
rm -rf $SX $M/usb0 && mkdir -p $SX/app $M/usb0/homebrew && cp -r $T/homebrew/PPSA99922 $U
sums41() { ( cd $1 && find . -type f | sort | xargs sha256sum ); }
ver41() { sed -i "s/\"contentVersion\": \"[0-9.]*\"/\"contentVersion\": \"$2\"/" $1/sce_sys/param.json; }
ln -s $U $SX/app/PPSA99922
MNT="$SX/app/PPSA99922|nullfs|$U|rw;$M/usb0|exfatfs|/dev/da0s1|rw"
echo "eboot usb old" >$U/eboot.bin; ver41 $U 00.900.000
env SNES9X_SYSTEM_EX=$SX SNES9X_SHADOWMNT=$M/shadowmnt SNES9X_USER_APP=$M/userapp SNES9X_PS5_ROOT=$T/root SNES9X_PS5_HOMEBREW=$M/hb2 \
	SNES9X_PS5_APPMETA=$T/appmeta SNES9X_HOST_MOUNTS="$MNT" ASAN_OPTIONS=detect_leaks=0 timeout 60 "$INSTALLER" >"$T/inst1.txt" 2>&1 &
waitfor41 $T/inst1.txt 'listening on 127.0.0.1'
stop41
expect "grep -q \"updated to $VER (in $U, the copy ShadowMount+ runs)\" $T/inst1.txt && ! grep -q 'eboot usb old' $U/eboot.bin && grep -q '\"contentVersion\": \"$CVER\"' $U/sce_sys/param.json && [ ! -e $M/hb2 ]" "the payload: the copy ShadowMount+ runs (a USB folder) updated through the mount, no second copy"
SRV=$T/srv; mkdir -p $SRV
SPORT=$((18000 + RANDOM % 1900))
(cd "$SRV" && exec python3 -m http.server $SPORT --bind 127.0.0.1 >/dev/null 2>&1) &
rel41() { # tag contentVersion: a release of the USB copy with that tag, served as the newest
	rm -rf $T/rel && mkdir -p $T/rel && cp -r $U $T/rel/PPSA99922 && rm -f $T/rel/PPSA99922/manifest.sha256
	echo "eboot $1" >$T/rel/PPSA99922/eboot.bin; ver41 $T/rel/PPSA99922 $2
	python3 tools/make_release_zip.py $T/rel/PPSA99922 PPSA99922 $SRV/Snes9xPS5-$1-PPSA99922.zip >/dev/null
	local sha size
	sha=$(sha256sum $SRV/Snes9xPS5-$1-PPSA99922.zip | cut -c1-64); size=$(stat -c %s $SRV/Snes9xPS5-$1-PPSA99922.zip)
	printf '{"tag_name":"%s","assets":[{"name":"Snes9xPS5-%s-PPSA99922.zip","size":%s,"digest":"sha256:%s","browser_download_url":"http://127.0.0.1:%s/Snes9xPS5-%s-PPSA99922.zip"}]}' $1 $1 $size $sha $SPORT $1 >$SRV/latest.json
}
rel41 v9.9 99.000.000
sums41 $T/homebrew/PPSA99922 >$T/home.sums
UPD="python3 tests/update_client.py $SNES9X_HELPER_PORT"
helper41() { # the helper with env ($@)
	rm -f $T/root/logs/helper.log
	env SNES9X_UPDATE_API=http://127.0.0.1:$SPORT/latest.json SNES9X_SYSTEM_EX=$SX SNES9X_SHADOWMNT=$M/shadowmnt SNES9X_USER_APP=$M/userapp SNES9X_PS5_ROOT=$T/root SNES9X_PS5_HOMEBREW=$T/homebrew SNES9X_PS5_APPMETA=$T/appmeta "$@" ASAN_OPTIONS=detect_leaks=0 timeout 120 "$HELPER" >"$T/helper.txt" 2>&1 &
	sleep 0.3
	waitfor41 $T/root/logs/helper.log 'listening on 127.0.0.1'
}
helper41 SNES9X_HOST_MOUNTS="$MNT"
expect "$UPD check $VER --until available,failed | grep -q '^available|9.9|' && $UPD install $VER --until done,failed | grep -q '^done|9.9|'" "the helper: 9.9 found, installed"
expect "grep -q \"$SX/app/PPSA99922 is a nullfs mount of $U (on $M/usb0, exfatfs, from /dev/da0s1): files go through $SX/app/PPSA99922\" $T/root/logs/helper.log" "the app runs from a USB drive's folder (a nullfs mount): found, written through the mount"
expect "grep -q 'eboot v9.9' $U/eboot.bin && grep -q '\"contentVersion\": \"99.000.000\"' $U/sce_sys/param.json" "... the update is in that folder"
expect "sums41 $T/homebrew/PPSA99922 | cmp -s - $T/home.sums" "... /data/homebrew's copy untouched (no second copy written)"
pkill -f 'build/host/snes9x-ps5-(installer|helper)' 2>/dev/null; sleep 0.3
I=$M/shadowmnt/img1/PPSA99922
rm -rf $M/shadowmnt $SX/app/PPSA99922 && mkdir -p $M/shadowmnt/img1 && cp -r $U $I && ln -s $I $SX/app/PPSA99922
sums41 $I >$T/img.sums
helper41 SNES9X_HOST_MOUNTS="$SX/app/PPSA99922|nullfs|$I|rw;$M/shadowmnt/img1|ufs|/dev/lvd2|ro"
rel41 v9.10 99.100.000
expect "$UPD check 9.9 --until available,failed | grep -q '^available|9.10|' && $UPD install 9.9 --until done,failed | grep -q '^failed|.*image ShadowMount+ mounted'" "an image ShadowMount+ mounted can't take the update: refused, saying why"
expect "sums41 $I | cmp -s - $T/img.sums && [ -z \"\$(find $M -name '*.new')\" ]" "... nothing written into it"
# (2.10 review) the app shows why in the interface's language (German, the longest), on two lines: Settings (Triangle), Up six
# times to Updates ("Install 9.10", the start's daily check found it), Cross; the screen dumped for the report
T3=$T/de; mkdir -p $T3/root/roms $T3/dump; printf 'shader=0\nlanguage=4\n' >$T3/root/snes9x-ps5.ini
python3 tests/make_test_rom.py "$T3/root/roms/test.sfc" ntsc >/dev/null
rc=$(SNES9X_HOST_I18N_MISSING=$T3/missing.txt SNES9X_HOST_REALTIME=1 run "$T3" "0:0;30:$TRIANGLE;32:0;36:$UP;38:0;40:$UP;42:0;46:$UP;48:0;52:$UP;54:0;58:$UP;60:0;64:$UP;66:0;70:$UP;72:0;78:$CROSS;80:0;150:$CIRCLE;152:0;170:$OPTIONS;172:0;180:$CROSS;182:0" "140")
expect "[ $rc = 0 ] && grep -q 'update install' $T/root/logs/helper.log && grep -q 'not installed: Snes9x PS5 runs from an image' $T/root/logs/helper.log" "the app asked for the install; the helper refused it (an image)"
expect "! grep -q 'runs from\|ShadowMount' $T3/missing.txt 2>/dev/null" "the reason is shown translated (German)"
UPDERR=$T3/dump/flip00140.ppm
if [ -n "${SHOTS:-}" ] && [ -f "$UPDERR" ]; then
	mkdir -p "$SHOTS" && python3 -c "import sys; from PIL import Image; Image.open(sys.argv[1]).save(sys.argv[2])" "$UPDERR" "$SHOTS/4-update-error.png" && echo "  (screen saved: $SHOTS/4-update-error.png)"
fi
# (2.10 review) a read-only mount of a folder whose own file system takes files (nullfs ro over /data/homebrew/PPSA99922):
# the payload writes the folder itself, as 2.9 did (2.10 before the review: "read-only", nothing written)
pkill -f 'build/host/snes9x-ps5-(installer|helper)' 2>/dev/null; sleep 0.3
H3=$M/hb3/PPSA99922; rm -rf $M/hb3 $SX/app/PPSA99922 && mkdir -p $M/hb3 && cp -r $U $H3 && ver41 $H3 00.900.000 && echo "eboot old" >$H3/eboot.bin
ln -s $H3 $SX/app/PPSA99922
env SNES9X_SYSTEM_EX=$SX SNES9X_SHADOWMNT=$M/shadowmnt SNES9X_USER_APP=$M/userapp SNES9X_PS5_ROOT=$T/root SNES9X_PS5_HOMEBREW=$M/hb3 \
	SNES9X_PS5_APPMETA=$T/appmeta SNES9X_HOST_MOUNTS="$SX/app/PPSA99922|nullfs|$H3|ro" ASAN_OPTIONS=detect_leaks=0 timeout 60 "$INSTALLER" >"$T/inst-ro.txt" 2>&1 &
waitfor41 $T/inst-ro.txt 'listening on 127.0.0.1'
stop41
(cd "$SRV" && exec python3 -m http.server $SPORT --bind 127.0.0.1 >/dev/null 2>&1) &
expect "grep -q 'the mount is read-only, the folder itself is written' $T/inst-ro.txt && grep -q '\"contentVersion\": \"$CVER\"' $H3/sce_sys/param.json && ! grep -q 'eboot old' $H3/eboot.bin" "a read-only mount of a writable folder: the folder itself is brought up to date"
# (2.10 review) a mount that isn't ShadowMount+'s (not nullfs, no nullfs layer): /data/homebrew/PPSA99922, as 2.9 wrote
pkill -f 'build/host/snes9x-ps5-(installer|helper)' 2>/dev/null; sleep 0.3
rm -rf $M/hb4 $SX/app/PPSA99922 && ln -s $U $SX/app/PPSA99922
env SNES9X_SYSTEM_EX=$SX SNES9X_SHADOWMNT=$M/shadowmnt SNES9X_USER_APP=$M/userapp SNES9X_PS5_ROOT=$T/root SNES9X_PS5_HOMEBREW=$M/hb4 \
	SNES9X_PS5_APPMETA=$T/appmeta SNES9X_HOST_MOUNTS="$SX/app/PPSA99922|unionfs|<above>|rw" ASAN_OPTIONS=detect_leaks=0 timeout 60 "$INSTALLER" >"$T/inst-un.txt" 2>&1 &
waitfor41 $T/inst-un.txt 'listening on 127.0.0.1'
stop41
(cd "$SRV" && exec python3 -m http.server $SPORT --bind 127.0.0.1 >/dev/null 2>&1) &
expect "grep -q 'as 2.9 wrote them' $T/inst-un.txt && grep -q '\"contentVersion\": \"$CVER\"' $M/hb4/PPSA99922/sce_sys/param.json && grep -q 'Snes9x PS5 $VER installed' $T/inst-un.txt" "a mount that can't be read as ShadowMount+'s: the payload installs in /data/homebrew, as 2.9 did"
rm -f $SX/app/PPSA99922
# j. 2.10 after 2.9 (every comparison is by number: as text or as a decimal, 2.10 would come before 2.9)
pkill -f 'build/host/snes9x-ps5-(installer|helper)' 2>/dev/null; sleep 0.3
rm -rf $SX/app/PPSA99922
helper41
rel41 v2.10 02.100.000
expect "$UPD check 2.9 --until available,uptodate,failed | grep -q '^available|2.10|'" "the updater: an app at 2.9 is offered 2.10"
rel41 v2.9 02.090.000
expect "$UPD check 2.10 --until available,uptodate,failed | grep -q '^uptodate|2.9|'" "... an app at 2.10 isn't offered 2.9"
stop41
want_cver=$(python3 -c "v='$VER'.split('.'); print('%02d.%03d.000' % (int(v[0]), int(v[1]) * 10 + (int(v[2]) if len(v) > 2 else 0)))")
expect "[ \"$CVER\" = \"$want_cver\" ]" "param.json's contentVersion ($CVER) is the Makefile's VERSION $VER as the installer compares it ($want_cver; 2.9 was 02.090.000)"
T2=$T/inst29; mkdir -p $T2/root $T2/homebrew; cp -r $T/homebrew/PPSA99922 $T2/homebrew/; ver41 $T2/homebrew/PPSA99922 02.090.000
SNES9X_PS5_ROOT=$T2/root SNES9X_PS5_HOMEBREW=$T2/homebrew SNES9X_PS5_APPMETA=$T2/appmeta ASAN_OPTIONS=detect_leaks=0 timeout 60 "$INSTALLER" >"$T2/inst.txt" 2>&1 &
waitfor41 $T2/inst.txt 'listening on 127.0.0.1'
stop41
expect "grep -q '\"contentVersion\": \"$CVER\"' $T2/homebrew/PPSA99922/sce_sys/param.json && ! grep -q 'a newer version is installed' $T2/inst.txt" "the payload over a 2.9 app (02.090.000): installs this version, not \"a newer version is installed\""
expect "! grep -q 'runtime error\|AddressSanitizer' $T/inst1.txt $T/helper.txt $T2/inst.txt $T/inst-ro.txt $T/inst-un.txt $T3/out.txt" "no sanitizer reports"
[ "$M" != "$T" ] && rm -rf "$M"
# k. (2.10 review) a damaged state declaring a 2 GiB block: the load fails and the game goes on; nothing that big is
#    allocated (ASan capped at 256 MiB: up to the review, snapshot.cpp's `new char[rem]` asked for it and ASan stopped the app)
T=$(newroot t41-state)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
rc=$(run "$T" "0:0;100:$(printf %x $((0x$L2 | 0x$UP)));105:0;$(QUIT41 200)" "" "$T/root/roms/test.sfc")
python3 tests/damage_state.py "$T/root/states/test.000" >/dev/null
DOWN41=$(printf %x $((0x$L2 | 0x$DOWN)))
rc=$(ASAN_EXTRA=max_allocation_size_mb=256 run "$T" "0:0;100:$DOWN41;105:0;$(QUIT41 200)" "190" "$T/root/roms/test.sfc")
expect "[ $rc = 0 ] && grep -q 'load state 0 <- .*: failed' $T/root/logs/boot.log && $CHECK $T/dump/flip00190.ppm 960 540 255 0 0 >/dev/null && ! grep -q 'AddressSanitizer' $T/out.txt" "a state declaring a 2 GiB block: \"failed\", the game goes on, no huge allocation (exit $rc)"
# l. (2.10 review) an allocation that fails while the core reads a state (SNES9X_HOST_STATE_THROW=1 throws std::bad_alloc
#    with the file open): the load fails and the file is closed (the app's open files, /proc/<pid>/fd, a second after);
#    =2 leaves it open, as up to the review
for v in 1 2; do
	T=$(newroot t41-throw$v)
	python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
	rc=$(run "$T" "0:0;100:$(printf %x $((0x$L2 | 0x$UP)));105:0;$(QUIT41 200)" "" "$T/root/roms/test.sfc")
	SNES9X_HOST_STATE_THROW=$v SNES9X_HOST_OFFLINE=1 SNES9X_PS5_ROOT=$T/root SNES9X_PS5_HOMEBREW=$T/homebrew SNES9X_HOST_DUMP_DIR=$T/dump \
		SNES9X_HOST_DUMP= SNES9X_HOST_MAX_FLIPS=1000 SNES9X_HOST_REALTIME=1 SNES9X_HOST_PAD="0:0;100:$DOWN41;105:0;$(QUIT41 400)" \
		ASAN_OPTIONS=detect_leaks=0 timeout 120 "$BIN" "$T/root/roms/test.sfc" >"$T/out.txt" 2>&1 &
	apid=$!
	fd="?"
	if waitfor41 $T/root/logs/boot.log 'load state 0: out of memory'; then
		sleep 1
		cpid=$(pgrep -P $apid | head -1) # the app (timeout's child)
		ls -l /proc/$cpid/fd 2>/dev/null | grep -q 'states/test.000' && fd=open || fd=closed
	fi
	wait $apid
	echo "$fd" >$WORK/t41-throw$v.fd
	cp $T/out.txt $WORK/t41-throw$v.txt
done
expect "grep -q 'the state file closed' $WORK/t41-throw1.txt && [ \"\$(cat $WORK/t41-throw1.fd)\" = closed ]" "a std::bad_alloc while a state is read: the load fails, the state file is closed ($(cat $WORK/t41-throw1.fd 2>/dev/null))"
expect "[ \"\$(cat $WORK/t41-throw2.fd)\" = open ]" "... the same with the close left out (=2, the code before the review): the file stays open ($(cat $WORK/t41-throw2.fd 2>/dev/null))"

echo "== 42. search by name on the shelf (2.10): Circle opens the keyboard, the shelf shows the games that match (name or file name, any case, accents folded); no match says so; Cancel keeps the shelf; the search stays across tabs; the skip keys and Cross count in the filtered shelf"
# eight games; the shelf sorts them by name: Donkey Kong Country, F-Zero, Mario Paint, Pokémon Gold (Hack), Super Mario Kart,
# Super Mario World, Super Metroid, Yoshi's Island. The keyboard (tests/osk_pad.py) opens on its first key each time.
srch_pad() { python3 tests/osk_pad.py 2>/dev/null; }
srch_done() { echo "$1" | tr ';' '\n' | awk -F: '$2 == "8" {print $1}' | sed -n "${2}p"; } # pad, n: the flip of the nth OPTIONS
srch_root() {
	local t
	t=$(newroot "$1")
	echo "covers_download=0" >>"$t/root/snes9x-ps5.ini" # as on the console, where the shelf itself downloads nothing: title cards at once
	for n in "Super Mario World (USA)" "Super Mario Kart (USA)" "Super Metroid (USA)" "F-Zero (USA)" "Pokémon Gold (Hack)" \
		"Donkey Kong Country (USA)" "Mario Paint (Japan, USA)" "Yoshi's Island (USA)"; do
		python3 tests/make_test_rom.py "$t/root/roms/$n.sfc" ntsc >/dev/null
	done
	echo "$t"
}
SQUARE=8000; R1=800; R2=200; TRIANGLE=1000
# a. "MARIO" (capitals): three games; R2 (skip 10) stops on the filtered shelf's last game, Cross plays it
T=$(srch_root t42a)
PAD=$(srch_pad <<'STEPS'
frame 60
press CIRCLE
type MARIO
wait 10
press OPTIONS
wait 40
press R2
wait 30
press CROSS
STEPS
)
last=$(echo "$PAD" | sed 's/.*;\([0-9]*\):0$/\1/')
rc=$(MAXFLIPS=$((last + 200)) run "$T" "$PAD;$(QUIT41 $((last + 120)))" "$((last - 40))")
expect "grep -q '\[shelf\] tab Internal: 3 of 8 game(s) match the search \"MARIO\"' $T/root/logs/boot.log" "\"MARIO\": 3 of the 8 games (capitals or not)"
expect "grep -q 'loading .*Super Mario World (USA).sfc' $T/root/logs/boot.log" "R2 on the filtered shelf goes to its last game (Super Mario World), and Cross plays it"
expect "[ $rc = 0 ] && ! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "exit code 0, no sanitizer reports"
FILTERED=$T/dump/flip$(printf %05d $((last - 40))).ppm
# b. accents and file names: "pokemon" finds "Pokémon Gold (Hack)"; "(japan" only the file name of Mario Paint; the keyboard
#    says how many match while it is open (its screen dumped while "pokemon" is typed)
T=$(srch_root t42b)
PAD=$(srch_pad <<'STEPS'
frame 60
press CIRCLE
type pokemon
wait 12
press OPTIONS
wait 40
press CIRCLE
press SQUARE 7
type (japan
press OPTIONS
wait 40
press CROSS
STEPS
)
last=$(echo "$PAD" | sed 's/.*;\([0-9]*\):0$/\1/')
kb=$(srch_done "$PAD" 1)
rc=$(MAXFLIPS=$((last + 200)) run "$T" "$PAD;$(QUIT41 $((last + 120)))" "$((kb - 4))")
expect "grep -q 'match the search \"pokemon\"' $T/root/logs/boot.log && grep -q 'tab Internal: 1 of 8 game(s) match the search \"pokemon\"' $T/root/logs/boot.log" "\"pokemon\" finds \"Pokémon Gold (Hack)\" (accents folded)"
expect "grep -q 'tab Internal: 1 of 8 game(s) match the search \"(japan\"' $T/root/logs/boot.log && grep -q 'loading .*Mario Paint (Japan, USA).sfc' $T/root/logs/boot.log" "\"(japan\" is only in a file name: Mario Paint, which Cross plays"
KEYBOARD=$T/dump/flip$(printf %05d $((kb - 4))).ppm
expect "[ -f $KEYBOARD ]" "the keyboard's screen with \"pokemon\" typed was dumped"
# c. no match: the shelf says so and how to get back; Circle, the text deleted, Done: every game again. Cancel keeps a search.
T=$(srch_root t42c)
PAD=$(srch_pad <<'STEPS'
frame 60
press CIRCLE
type zzz
press OPTIONS
wait 40
press CIRCLE
type x
press CIRCLE
wait 30
press CIRCLE
press SQUARE 3
press OPTIONS
wait 30
STEPS
)
last=$(echo "$PAD" | sed 's/.*;\([0-9]*\):0$/\1/')
nomatch=$(srch_done "$PAD" 1)
rc=$(MAXFLIPS=$((last + 100)) run "$T" "$PAD;$((last + 10)):$OPTIONS;$((last + 12)):0;$((last + 20)):$CROSS;$((last + 22)):0" "$((nomatch + 30))")
log=$T/root/logs/boot.log
expect "grep -q 'tab Internal: 0 of 8 game(s) match the search \"zzz\"' $log" "\"zzz\": no game"
expect "[ \$(grep -c 'search \"zzz\"' $log) = 2 ] && ! grep -q 'search \"zzzx\"\|search \"x\"' $log" "Circle (Cancel) on the keyboard leaves the search as it was"
expect "grep -q '\[shelf\] search cleared: every game' $log && tail -n 20 $log | grep -q 'tab Internal: 8 game(s)'" "the text deleted and Done: the 8 games again"
expect "[ $rc = 0 ] && ! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "exit code 0, no sanitizer reports"
NOMATCH=$T/dump/flip$(printf %05d $((nomatch + 30))).ppm
expect "[ -f $NOMATCH ]" "the no-match screen was dumped"
# d. the search stays when the tab changes: R1 to the Network tab cuts it too
T=$(srch_root t42d)
mkdir -p "$T/share"
python3 tests/make_test_rom.py "$T/share/Super Mario All-Stars (USA).sfc" ntsc >/dev/null
python3 tests/make_test_rom.py "$T/share/Zelda (Hack).sfc" ntsc >/dev/null
echo "smb://10.0.0.5/games" >"$T/root/shares.txt"
PAD=$(srch_pad <<'STEPS'
frame 220
press CIRCLE
type mario
press OPTIONS
wait 30
press R1
wait 40
STEPS
)
last=$(echo "$PAD" | sed 's/.*;\([0-9]*\):0$/\1/')
rc=$(SNES9X_HOST_REALTIME=1 SNES9X_HOST_NETFS_DIR="$T/share" MAXFLIPS=$((last + 100)) run "$T" "$PAD;$((last + 10)):$OPTIONS;$((last + 12)):0;$((last + 20)):$CROSS;$((last + 22)):0" "")
expect "grep -q 'tab Network: 1 of 2 game(s) match the search \"mario\"' $T/root/logs/boot.log" "R1: the Network tab shows only its game that matches"
expect "[ $rc = 0 ] && ! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "exit code 0, no sanitizer reports"
# e. the new texts are translated (Spanish): nothing of the search is shown in English
T=$(srch_root t42e)
echo "language=1" >>"$T/root/snes9x-ps5.ini"
PAD=$(srch_pad <<'STEPS'
frame 60
press CIRCLE
type zzz
press OPTIONS
wait 30
press CIRCLE
press SQUARE 3
type mario
press OPTIONS
wait 30
STEPS
)
last=$(echo "$PAD" | sed 's/.*;\([0-9]*\):0$/\1/')
rc=$(SNES9X_HOST_I18N_MISSING=$T/missing.txt MAXFLIPS=$((last + 100)) run "$T" "$PAD;$((last + 10)):$OPTIONS;$((last + 12)):0;$((last + 20)):$CROSS;$((last + 22)):0" "")
expect "[ $rc = 0 ] && ! grep -qi 'search\|match\|typed' $T/missing.txt 2>/dev/null" "Spanish: every text of the search translated ($(head -c 120 $T/missing.txt 2>/dev/null | tr '\n' '|'))"
# the three screens for the report (SHOTS=<folder>)
if [ -n "${SHOTS:-}" ]; then
	mkdir -p "$SHOTS"
	python3 -c "
import sys
from PIL import Image
for src, dst in zip(sys.argv[1::2], sys.argv[2::2]):
    Image.open(src).save(dst)
" "$KEYBOARD" "$SHOTS/1-keyboard-open.png" "$FILTERED" "$SHOTS/2-filtered-shelf.png" "$NOMATCH" "$SHOTS/3-no-match.png" && echo "  (screens saved in $SHOTS)"
fi

echo "== 43. the shelf opens from the saved list (2.10): the list saved after a scan, a bad or old file ignored, a missing drive's games left out, the check in the background merged with the selection, tab and search kept, no scan after a game, a drive plugged in during a game, a game gone from the list, the check stopped at quit"
L1=400; R1=800; RIGHT=20
lib_root() { # dir -> a root with the eight games of group 42 (title cards, no downloads)
	local t
	t=$(newroot "$1")
	echo "covers_download=0" >>"$t/root/snes9x-ps5.ini"
	for n in "Super Mario World (USA)" "Super Mario Kart (USA)" "Super Metroid (USA)" "F-Zero (USA)" "Pokémon Gold (Hack)" \
		"Donkey Kong Country (USA)" "Mario Paint (Japan, USA)" "Yoshi's Island (USA)"; do
		python3 tests/make_test_rom.py "$t/root/roms/$n.sfc" ntsc >/dev/null
	done
	echo "$t"
}
QUITG43() { echo "$1:$L3R3;$(($1 + 5)):0;$(($1 + 20)):$UP;$(($1 + 21)):0;$(($1 + 30)):$CROSS;$(($1 + 31)):0"; } # quit from the game's menu
QUIT43() { echo "$1:$OPTIONS;$(($1 + 2)):0;$(($1 + 10)):$CROSS;$(($1 + 12)):0"; } # OPTIONS, Cross: quit from the shelf
scans43() { grep -c '\[games\] [0-9]* ROM(s)' "$1/root/logs/boot.log"; }
lib_pad() { python3 tests/osk_pad.py 2>/dev/null; }
# a. the first start scans (as before) and saves the list; the second opens from it and checks in the background
T=$(lib_root t43a)
rc1=$(run "$T" "0:0;$(QUIT43 40)" "")
expect "[ $rc1 = 0 ] && grep -q 'no saved game list' $T/root/logs/boot.log && grep -q 'first frame .* (8 game(s), from a scan)' $T/root/logs/boot.log && grep -q '\[library\] saved .*library.bin: 8 game(s)' $T/root/logs/boot.log" "first start: no saved list, the scan as before, the list saved (8 games)"
cp "$T/root/library.bin" "$T/lib1.bin"
rm -f "$T/root/logs/boot.log"
rc2=$(SNES9X_HOST_REALTIME=1 SNES9X_HOST_SCAN_SLOW_MS=200 run "$T" "0:0;$(QUIT43 400)" "60")
expect "[ $rc2 = 0 ] && grep -q 'saved game list: 8 game(s)' $T/root/logs/boot.log && grep -q 'first frame .* (8 game(s), from the saved list)' $T/root/logs/boot.log" "second start: the shelf opens from the saved list"
expect "grep -q 'checking the folders in the background (the app started from the saved list)' $T/root/logs/boot.log && grep -q 'check of the folders done in .*8 game(s), nothing changed' $T/root/logs/boot.log" "... and checks the folders in the background: nothing changed"
expect "awk '/first frame/{f=NR} /ROM\\(s\\)/{s=NR} END{exit !(f && s && f < s)}' $T/root/logs/boot.log" "the first frame came before the check's scan ended"
expect "cmp -s $T/lib1.bin $T/root/library.bin && [ ! -e $T/root/library.bin.part ]" "the list saved again is the same file; no temporary file left"
SAVED43=$T/dump/flip00060.ppm
expect "[ -f $SAVED43 ]" "the shelf from the saved list at flip 60 dumped (no sign of the check)"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"
# b. a damaged file, a foreign one and one of another format version are ignored: the scan as before, the file written anew
T=$(lib_root t43b)
run "$T" "0:0;$(QUIT43 40)" "" >/dev/null
GOOD43=$T/good.bin
cp "$T/root/library.bin" "$GOOD43"
python3 - "$T/root/library.bin" <<'PY'
import sys
d = bytearray(open(sys.argv[1], 'rb').read()); d[40] ^= 0x20; open(sys.argv[1], 'wb').write(d)
PY
rm -f "$T/root/logs/boot.log"
rc=$(run "$T" "0:0;$(QUIT43 40)" "")
expect "[ $rc = 0 ] && grep -q 'saved game list ignored (damaged (checksum)' $T/root/logs/boot.log && grep -q 'first frame .* (8 game(s), from a scan)' $T/root/logs/boot.log && cmp -s $GOOD43 $T/root/library.bin" "a damaged list: ignored, the scan as before, the list written anew"
python3 - "$T/root/library.bin" <<'PY'
import sys, zlib, struct
d = bytearray(open(sys.argv[1], 'rb').read())
d[8] = 0  # format version 0
d[-4:] = struct.pack('<I', zlib.crc32(bytes(d[:-4])) & 0xffffffff)
open(sys.argv[1], 'wb').write(d)
PY
rm -f "$T/root/logs/boot.log"
rc=$(run "$T" "0:0;$(QUIT43 40)" "")
expect "[ $rc = 0 ] && grep -q 'saved game list ignored (another format version' $T/root/logs/boot.log && grep -q 'first frame .* (8 game(s), from a scan)' $T/root/logs/boot.log" "a list of another format version: ignored, the scan as before"
printf 'hello, this is not a saved list of games' >"$T/root/library.bin"
rm -f "$T/root/logs/boot.log"
rc=$(run "$T" "0:0;$(QUIT43 40)" "")
expect "[ $rc = 0 ] && grep -q 'saved game list ignored (not a saved game list' $T/root/logs/boot.log && grep -q 'first frame .* (8 game(s), from a scan)' $T/root/logs/boot.log && ! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "a foreign file: ignored, the scan as before"
# c. a drive that isn't there now: its games are left out at once (one look at each ROM folder)
T=$(lib_root t43c)
U43=$T/usbroms
mkdir -p "$U43" && python3 tests/make_test_rom.py "$U43/Contra III (USA).sfc" ntsc >/dev/null
rc=$(SNES9X_HOST_USB_ROOT=$U43 run "$T" "0:0;$(QUIT43 40)" "")
expect "[ $rc = 0 ] && grep -q 'saved .*library.bin: 9 game(s)' $T/root/logs/boot.log" "with the drive: 9 games saved"
rm -rf "$U43" "$T/root/logs/boot.log"
rc=$(SNES9X_HOST_USB_ROOT=$U43 SNES9X_HOST_SCAN_SLOW_MS=200 run "$T" "0:0;$(QUIT43 200)" "")
expect "[ $rc = 0 ] && grep -q '8 game(s) from the saved list (1 left out: their folder isn.t there now)' $T/root/logs/boot.log && grep -q 'first frame .* (8 game(s), from the saved list)' $T/root/logs/boot.log" "the drive unplugged: its game left out before the first frame"
# d. the check finds a new game and a game gone: the shelf keeps the tab, the search and the selection (the gone game's
#    neighbour), applies the search again, and Cross plays the game kept
T=$(lib_root t43d)
run "$T" "0:0;$(QUIT43 40)" "" >/dev/null
python3 tests/make_test_rom.py "$T/root/roms/Super Castlevania IV (USA).sfc" ntsc >/dev/null
rm -f "$T/root/roms/Super Mario Kart (USA).sfc" "$T/root/logs/boot.log"
PAD=$(lib_pad <<'STEPS'
frame 40
press CIRCLE
type super ma
wait 10
press OPTIONS
wait 400
press CROSS
STEPS
)
last=$(echo "$PAD" | sed 's/.*;\([0-9]*\):0$/\1/')
rc=$(SNES9X_HOST_REALTIME=1 SNES9X_HOST_SCAN_SLOW_MS=600 MAXFLIPS=$((last + 300)) run "$T" "$PAD;$(QUITG43 $((last + 120)))" "")
expect "grep -q 'tab Internal: 2 of 8 game(s) match the search \"super ma\"' $T/root/logs/boot.log" "from the saved list, \"super ma\": Super Mario Kart (its file already deleted) and Super Mario World"
expect "awk '!m && /match the search \"super ma\"/{m=NR} /check of the folders done/{c=NR} END{exit !(m && c && m < c)}' $T/root/logs/boot.log" "the search was typed while the check ran"
expect "grep -q 'check: 1 new, 1 gone: shelf updated on .*Super Mario World (USA).sfc, tab Internal, search \"super ma\"' $T/root/logs/boot.log" "the check merged: 1 new, 1 gone; Super Mario Kart was selected and is gone: its neighbour Super Mario World is selected; tab and search kept"
expect "grep -q 'tab Internal: 1 of 8 game(s) match the search \"super ma\"' $T/root/logs/boot.log" "the search applied again to the new list (Super Castlevania IV doesn't match)"
expect "grep -q 'loading .*Super Mario World (USA).sfc' $T/root/logs/boot.log && [ $rc = 0 ] && ! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "Cross plays the game kept selected; exit code 0, no sanitizer reports"
# e. back from a game: no scan, no loading screen (the list stays in memory)
T=$(lib_root t43e)
run "$T" "0:0;$(QUIT43 40)" "" >/dev/null
rm -f "$T/root/logs/boot.log"
rc=$(run "$T" "0:0;60:$CROSS;62:0;150:$L3R3;152:0;160:$UP;162:0;164:$UP;166:0;170:$CROSS;172:0;$(QUIT43 230)" "")
expect "[ $rc = 0 ] && grep -q 'loading ' $T/root/logs/boot.log && grep -q 'first frame .* from the list in memory' $T/root/logs/boot.log" "back from the game: the shelf from the list in memory"
expect "[ \"\$(scans43 $T)\" = 1 ]" "one scan in all (the start's check), none on the way back ($(scans43 $T) found)"
# f. a drive plugged in during the game: the way back checks the folders and finds its game
T=$(lib_root t43f)
U43=$T/usbroms
run "$T" "0:0;$(QUIT43 40)" "" >/dev/null
rm -f "$T/root/logs/boot.log"
( for i in $(seq 600); do
	if grep -q 'loading ' "$T/root/logs/boot.log" 2>/dev/null; then
		mkdir -p "$U43.tmp" && python3 tests/make_test_rom.py "$U43.tmp/Contra III (USA).sfc" ntsc >/dev/null && mv "$U43.tmp" "$U43"
		break
	fi
	sleep 0.05
done ) &
rc=$(SNES9X_HOST_USB_ROOT=$U43 run "$T" "0:0;60:$CROSS;62:0;300:$L3R3;302:0;310:$UP;312:0;314:$UP;316:0;320:$CROSS;322:0;$(QUIT43 420)" "")
wait
expect "[ $rc = 0 ] && grep -q 'checking the folders in the background (the ROM folders changed during the game)' $T/root/logs/boot.log" "the ROM folders changed during the game: the way back checks them"
expect "grep -q 'check: 1 new, 0 gone' $T/root/logs/boot.log && grep -q 'saved .*library.bin: 9 game(s)' $T/root/logs/boot.log" "... finds the drive's game, and saves the list (9 games)"
# g. a game picked from the saved list whose file is gone: a clear message, back to the shelf, and the check drops it
T=$(lib_root t43g)
run "$T" "0:0;$(QUIT43 40)" "" >/dev/null
rm -f "$T/root/roms/F-Zero (USA).sfc" "$T/root/logs/boot.log"
rc=$(SNES9X_HOST_REALTIME=1 SNES9X_HOST_SCAN_SLOW_MS=400 run "$T" "0:0;30:$RIGHT;32:0;40:$CROSS;42:0;100:$CROSS;102:0;$(QUIT43 400)" "80")
expect "grep -q 'notify.*could not open .*F-Zero (USA).sfc - The file is no longer there' $T/root/logs/boot.log" "F-Zero picked from the saved list, its file gone: \"The file is no longer there.\""
expect "grep -q 'check stopped (a game starts)' $T/root/logs/boot.log && grep -q 'check: 0 new, 1 gone' $T/root/logs/boot.log" "back on the shelf, the check (stopped by the game) runs again and drops it"
expect "[ $rc = 0 ] && ! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "exit code 0, no crash, no sanitizer reports"
# h. quitting while the check runs: it stops between two files; the saved list stays whole, nothing half-written
T=$(lib_root t43h)
run "$T" "0:0;$(QUIT43 40)" "" >/dev/null
cp "$T/root/library.bin" "$T/lib1.bin"
python3 tests/make_test_rom.py "$T/root/roms/Contra III (USA).sfc" ntsc >/dev/null
rm -f "$T/root/logs/boot.log"
start=$(date +%s.%N)
rc=$(SNES9X_HOST_SCAN_SLOW_MS=2000 run "$T" "0:0;$(QUIT43 80)" "")
secs=$(python3 -c "print(round($(date +%s.%N) - $start, 1))")
expect "[ $rc = 0 ] && grep -q 'scan stopped before its end' $T/root/logs/boot.log && grep -q 'check stopped (the app quits)' $T/root/logs/boot.log" "quit while the check runs: it stops (exit code 0)"
expect "python3 -c 'import sys; sys.exit(0 if $secs < 15 else 1)'" "... at once: the app was gone in ${secs}s (the check alone would take 18 s)"
expect "cmp -s $T/lib1.bin $T/root/library.bin && [ ! -e $T/root/library.bin.part ] && ! grep -q 'check of the folders done' $T/root/logs/boot.log" "the saved list is the one before, whole; no temporary file"
# j. (review 3) a share that connects while the first start scans: the shelf scans again once it is up, its game is
#    shelved and saved (the shares were looked at before the scan, not after it)
T=$(lib_root t43j)
mkdir -p "$T/share" && python3 tests/make_test_rom.py "$T/share/Contra III (USA).sfc" ntsc >/dev/null
echo "smb://10.0.0.5/games" >"$T/root/shares.txt"
rc=$(SNES9X_HOST_NETFS_DIR="$T/share" SNES9X_HOST_NETFS_CONNECT_MS=1000 SNES9X_HOST_SCAN_SLOW_MS=400 SNES9X_HOST_REALTIME=1 MAXFLIPS=1200 run "$T" "0:0;$(QUIT43 900)" "")
expect "[ $rc = 0 ] && awk '/games\] 8 ROM\(s\)/{a=NR} /games\] 9 ROM\(s\)/{b=NR} END{exit !(a && b && a < b)}' $T/root/logs/boot.log" "the first scan found the 8 local games; the share that connected meanwhile was scanned after it (9)"
expect "grep -q 'saved .*library.bin: 9 game(s)' $T/root/logs/boot.log" "the saved list has the share's game"
# k. (review 3) from a saved list whose network game still says "CRC pending" while the CRC cache knows it: the naming
#    pass doesn't read it again, the shelf doesn't scan again for it, the check is not thrown away, and the CRC cache is
#    never written before it was read (no ".part" in the working folder)
T=$(newroot t43k)
echo "covers_download=0" >>"$T/root/snes9x-ps5.ini"
mkdir -p "$T/share" && python3 tests/make_test_rom.py "$T/root/roms/Super Metroid (USA).sfc" ntsc >/dev/null
python3 tests/make_test_rom.py "$T/share/dkc.sfc" ntsc >/dev/null
python3 tests/forge_crc.py "$T/share/dkc.sfc" $(grep -P "\tDonkey Kong Country \(USA\) \(Rev 2\)$" frontend/data/snes-nointro.tsv | cut -f1) >/dev/null
echo "smb://10.0.0.5/games" >"$T/root/shares.txt"
SNES9X_HOST_NETFS_DIR="$T/share" SNES9X_HOST_REALTIME=1 MAXFLIPS=600 run "$T" "0:0;$(QUIT43 400)" "" >/dev/null
expect "grep -q '/smb/10.0.0.5/games/dkc.sfc' $T/root/covers/crc-cache.txt && grep -q 'saved .*library.bin: 2 game(s)' $T/root/logs/boot.log" "first run: the share's ROM named by CRC, in the cache; the list saved"
n43k=$(python3 tests/library_flags.py "$T/root/library.bin" dkc.sfc 8)
rm -f "$T/root/logs/boot.log"
rc=$(cd "$T" && SNES9X_HOST_NETFS_DIR="$T/share" SNES9X_HOST_SCAN_SLOW_MS=300 SNES9X_HOST_REALTIME=1 MAXFLIPS=600 run "$T" "0:0;$(QUIT43 400)" "")
expect "[ $rc = 0 ] && [ \"$n43k\" = 1 ] && ! grep -q 'network CRC pass: [1-9][0-9]* ROM(s) read' $T/root/logs/boot.log" "an old \"CRC pending\" flag: the ROM is not read again"
expect "! grep -q 'check stopped (the shelf scans the folders itself)' $T/root/logs/boot.log && grep -q 'check of the folders done' $T/root/logs/boot.log" "no scan of the shelf's own for it: the check ran to its end"
expect "[ ! -e $T/.part ] && [ ! -e $T/root/.part ] && grep -q '/smb/10.0.0.5/games/dkc.sfc' $T/root/covers/crc-cache.txt" "the CRC cache kept its entry; no \".part\" written outside covers/"
# l. (review 3) a drive unplugged during a game: its games leave the shelf at once on the way back
T=$(lib_root t43l)
U43=$T/usbroms
mkdir -p "$U43" && python3 tests/make_test_rom.py "$U43/Contra III (USA).sfc" ntsc >/dev/null
SNES9X_HOST_USB_ROOT=$U43 run "$T" "0:0;$(QUIT43 40)" "" >/dev/null
rm -f "$T/root/logs/boot.log"
( for i in $(seq 600); do
	if grep -q 'loading ' "$T/root/logs/boot.log" 2>/dev/null; then rm -rf "$U43"; break; fi
	sleep 0.05
done ) &
rc=$(SNES9X_HOST_USB_ROOT=$U43 SNES9X_HOST_SCAN_SLOW_MS=400 run "$T" "0:0;60:$CROSS;62:0;300:$L3R3;302:0;310:$UP;312:0;314:$UP;316:0;320:$CROSS;322:0;$(QUIT43 420)" "")
wait
expect "[ $rc = 0 ] && grep -q '1 game(s) left out: their folder isn.t there any more' $T/root/logs/boot.log" "back from the game, the unplugged drive's game left out at once"
expect "awk '/left out: their folder isn.t there any more/{a=NR} /first frame .* from the list in memory/{b=NR} END{exit !(a && b && a < b)}' $T/root/logs/boot.log" "... before the shelf's first frame (8 games)"
# m. (review 3) no thread for the check: the scan runs before the shelf with the progress screen, not a frozen one
T=$(lib_root t43m)
run "$T" "0:0;$(QUIT43 40)" "" >/dev/null
rm -f "$T/root/logs/boot.log"
rc=$(SNES9X_HOST_NO_THREADS=1 run "$T" "0:0;$(QUIT43 60)" "0,1,2,3")
expect "[ $rc = 0 ] && grep -q 'no thread for the check: checking now' $T/root/logs/boot.log" "no thread: the check runs on the shelf's thread"
expect "$CHECK $T/dump/flip00001.ppm 40 1000 12 10 26 >/dev/null && ! $CHECK $T/dump/flip00003.ppm 40 1000 12 10 26 >/dev/null 2>&1" "and the screen says so (\"Looking for games...\", flip 1) before the shelf (flip 3)"
# n. (review 3) Fix Covers (R3) while the check runs: the check is stopped first, then runs again and is merged
T=$(lib_root t43n)
run "$T" "0:0;$(QUIT43 40)" "" >/dev/null
python3 tests/make_test_rom.py "$T/root/roms/Contra III (USA).sfc" ntsc >/dev/null
rm -f "$T/root/logs/boot.log"
rc=$(SNES9X_HOST_SCAN_SLOW_MS=300 SNES9X_HOST_REALTIME=1 MAXFLIPS=1200 run "$T" "0:0;40:$L3R3;42:0;$(QUIT43 700)" "")
expect "[ $rc = 0 ] && grep -q 'check stopped (Fix Covers)' $T/root/logs/boot.log && grep -q 'checking the folders in the background (after Fix Covers)' $T/root/logs/boot.log" "R3 while the check runs: stopped before the covers are listed, started again after"
expect "grep -q 'check: 1 new, 0 gone' $T/root/logs/boot.log" "... and its list merged (the new game)"
# i. the shelf's first frame with 5000 games: from the saved list, and from a scan (every start before 2.10)
T=$(newroot t43i)
python3 - "$T/root/roms" <<'PY'
import sys, os
words = ["Super", "Mega", "Dragon", "Quest", "Star", "Fighter", "Knight", "Racing", "Puzzle", "World", "Legend", "Battle"]
for i in range(5000):
    d = os.path.join(sys.argv[1], "set%02d" % (i % 50))
    os.makedirs(d, exist_ok=True)
    name = "%s %s %s %d (Hack).sfc" % (words[i % 12], words[(i // 12) % 12], words[(i // 144) % 12], i)
    open(os.path.join(d, name), "wb").write(bytes([i & 0xff, (i >> 8) & 0xff]) * 256)
PY
echo "covers_download=0" >>"$T/root/snes9x-ps5.ini"
run "$T" "0:0;$(QUIT43 20)" "" >/dev/null # the first start: every CRC read once (the CRC cache), as an old library has
rm -f "$T/root/library.bin" "$T/root/logs/boot.log"
run "$T" "0:0;$(QUIT43 20)" "" >/dev/null
scan_ms=$(sed -n 's/.*first frame \([0-9]*\) ms after the shelf opened (5000 game(s), from a scan).*/\1/p' $T/root/logs/boot.log)
rm -f "$T/root/logs/boot.log"
SNES9X_HOST_REALTIME=1 run "$T" "0:0;$(QUIT43 300)" "" >/dev/null
saved_ms=$(sed -n 's/.*first frame \([0-9]*\) ms after the shelf opened (5000 game(s), from the saved list).*/\1/p' $T/root/logs/boot.log)
check_ms=$(sed -n 's/.*check of the folders done in \([0-9]*\) ms: 5000 game(s).*/\1/p' $T/root/logs/boot.log)
echo "  (5000 games, ASan build: first frame ${scan_ms:-?} ms after a scan (before 2.10, every start), ${saved_ms:-?} ms from the saved list; the check behind it ${check_ms:-?} ms)"
expect "[ -n \"$scan_ms\" ] && [ -n \"$saved_ms\" ] && [ $saved_ms -lt $((scan_ms / 2)) ]" "5000 games: the first frame from the saved list (${saved_ms:-?} ms) at least twice as fast as after a scan (${scan_ms:-?} ms)"
if [ -n "${SHOTS:-}" ] && [ -f "$SAVED43" ]; then
	mkdir -p "$SHOTS" && python3 -c "import sys; from PIL import Image; Image.open(sys.argv[1]).save(sys.argv[2])" "$SAVED43" "$SHOTS/5-start-from-saved-list.png" && echo "  (screen saved: $SHOTS/5-start-from-saved-list.png)"
fi
rm -rf "$T/root/roms"

echo "== 44. RetroAchievements (2.11): nothing without an account; log in from Settings (password masked, sent once, never kept: only the token, owner-only); the token at the next start; the game by its hash; unlocks from the game's memory, leaderboard, list, mastery; hardcore: no state loaded, no cheats, Transparency kept, the reset when it is turned on; offline and an old helper; nothing secret in a log"
# A local stand-in for retroachievements.org (tests/fake_ra_server.py, the answers in rcheevos's recorded format) and the
# real helper in front of it: the app talks to the helper as on the console, the helper to the stand-in over plain HTTP
# (SNES9X_RA_TEST_HOST, host builds only). The test ROM (make_test_rom.py ra) counts frames in work RAM $11, copies the
# pad's high byte to $10 and writes $5A to its battery RAM's second byte: the set's achievements read those.
stop_helpers
RA_PORT=$((40000 + RANDOM % 5000))
RA_HOST="http://127.0.0.1:$RA_PORT"
RA_PASS='Pa$$w0rd!'
RA_PASS_FORM='Pa%24%24w0rd%21'
RA_TOKEN='tok-SECRET-0123456789'
RA_SRV=; RA_HLP=
L2R3=104; L2UP=110; L2DOWN=140; TRI=1000
ra_setup() { # name -> $T with the test ROM and the stand-in's config ($RA_UNLOCKED: ids the player already has, hardcore)
	T=$(newroot "$1")
	python3 tests/make_test_rom.py "$T/root/roms/RA Test.sfc" ra >/dev/null
	RA_HASH=$(python3 -c "import hashlib,sys; print(hashlib.md5(open(sys.argv[1],'rb').read()).hexdigest())" "$T/root/roms/RA Test.sfc")
	python3 - "$RA_HASH" "$T/ra.json" "$RA_PASS" "$RA_TOKEN" "${RA_UNLOCKED:-}" <<'PY'
import json, sys
h, out, password, token, unlocked = sys.argv[1:6]
ach = lambda i, t, d, p, m: {"ID": i, "Title": t, "Description": d, "Flags": 3, "Points": p, "MemAddr": m, "Author": "test",
                            "BadgeName": "%05d" % i, "Created": 1367266583, "Modified": 1376929305}
game = {"Success": True, "GameId": 4321, "Title": "Snes9x RA Test", "ConsoleId": 3, "ImageIconUrl": "http://127.0.0.1/Images/1.png",
        "RichPresenceGameId": 4321, "RichPresencePatch": "Format:Number\nFormatType=VALUE\n\nDisplay:\nFrame @Number(0xH0011)\n",
        "Sets": [{"AchievementSetId": 99, "GameId": 4321, "Title": None, "Type": "core", "ImageIconUrl": "http://127.0.0.1/Images/1.png",
                  "Achievements": [ach(101, "Press B", "Hold B on the first controller", 5, "0xH0010=128"),
                                   ach(102, "Battery check", "The game wrote its battery RAM; 200 frames went by", 10, "0xH020001=90_0xH0011=200"),
                                   ach(103, "Hold on", "Hold B for 100 frames", 25, "M:0xH0010=128.100."),
                                   ach(104, "Secret room", "Only a cheat gets here", 50, "0xH0012=66")],
                  "Leaderboards": [{"ID": 201, "Title": "Quick B", "Description": "The frame counter when B is let go",
                                    "Mem": "STA:0xH0010=128::CAN:0=1::SUB:0xH0010=0::VAL:0xH0011", "Format": "VALUE"}]}]}
json.dump({"user": "Tester", "password": password, "token": token, "expired_token": "tok-EXPIRED-000",
           "games": {h: game}, "unlocked_hardcore": [int(x) for x in unlocked.split()]}, open(out, "w"))
PY
}
ra_token() { mkdir -p "$T/root/retroachievements" && printf 'user=Tester\ntoken=%s\n' "${1:-$RA_TOKEN}" >"$T/root/retroachievements/login.txt"; }
ra_server() {
	python3 tests/fake_ra_server.py $RA_PORT "$T/ra.json" "$T/ra-requests.jsonl" >>"$T/ra-server.txt" 2>&1 &
	RA_SRV=$!
	for i in $(seq 1 40); do grep -q "fake RetroAchievements" "$T/ra-server.txt" 2>/dev/null && break; sleep 0.1; done
}
ra_helper() {
	SNES9X_HOST_LOG_SECRETS=${LOGSECRETS:-} SNES9X_RA_TEST_HOST=$RA_HOST SNES9X_PS5_ROOT=$T/root ASAN_OPTIONS=detect_leaks=0 timeout 150 "$HELPER" >"$T/helper.txt" 2>&1 &
	RA_HLP=$!
	waitfor "$T/root/logs/helper.log" "listening" || sleep 1
}
ra_stop() { [ -n "$RA_SRV" ] && kill $RA_SRV 2>/dev/null; [ -n "$RA_HLP" ] && kill $RA_HLP 2>/dev/null; wait $RA_SRV $RA_HLP 2>/dev/null; RA_SRV=; RA_HLP=; stop_helpers; }
rarun() { SNES9X_RA_HOST=$RA_HOST SNES9X_HOST_RA_CLOCK=${RA_CLOCK:-1} SNES9X_HOST_LOG_SECRETS=${LOGSECRETS:-} run "$@"; }
ra_req() { # key=value... -> how many requests the stand-in got with all of them
	python3 - "$T/ra-requests.jsonl" "$@" <<'PY'
import json, sys
want = [a.split("=", 1) for a in sys.argv[2:]]
n = 0
try:
    for line in open(sys.argv[1]):
        e = json.loads(line)
        n += all(str(e.get(k)).lower() == v.lower() for k, v in want)
except FileNotFoundError:
    pass
print(n)
PY
}
ra_note() { grep -c "\[ra\] notification: $1" "$T/root/logs/boot.log"; } # notifications whose text starts so
no_secret() { # files... -> none holds the password or the token, in any form
	! grep -q -F -e "$RA_PASS" -e "$RA_PASS_FORM" -e "$RA_TOKEN" "$@" 2>/dev/null
}
ra_shot() { [ -n "${SHOTS:-}" ] && [ -f "$1" ] && mkdir -p "$SHOTS" && python3 -c "import sys; from PIL import Image; Image.open(sys.argv[1]).save(sys.argv[2])" "$1" "$SHOTS/$2" && echo "  (screen saved: $SHOTS/$2)"; true; }
B_HOLD() { echo "$1:$CROSS;$2:0"; } # SNES B (Cross) held from flip $1 to $2
PAUSE_DOWN() { local f=$1 n=$2 out="$1:$L3R3;$(($1 + 2)):0"; f=$((f + 20)); for i in $(seq 1 $n); do out="$out;$f:$DOWN;$((f + 2)):0"; f=$((f + 4)); done; echo "$out"; }

# 44a: no account -> nothing happens: no request, no thread, the menus as in 2.10
ra_setup t44a
ra_server; ra_helper
rc=$(rarun "$T" "0:0;60:$L2UP;62:0;80:$L2DOWN;82:0;100:$L3R3;102:0;110:$UP;112:0;120:$CROSS;122:0" "105" "$T/root/roms/RA Test.sfc")
expect "[ $rc = 0 ]" "no account: exit code 0 (got $rc)"
expect "grep -q 'no RetroAchievements login: achievements off' $T/root/logs/boot.log" "no account: achievements off at start"
expect "[ \$(ra_req) = 0 ] && ! grep -q '\[ra\] RetroAchievements requests' $T/root/logs/helper.log && ! grep -q '\[ra\] r=' $T/root/logs/boot.log" "no account: no request made, the helper started no thread for them"
expect "[ ! -e $T/root/retroachievements/login.txt ] && grep -q 'load state 0 .*: ok' $T/root/logs/boot.log" "no account: a state loads as before (no hardcore without an account)"
expect "grep -q 'ra_hardcore=1' $T/root/snes9x-ps5.ini" "hardcore mode is on by default (as RetroAchievements asks)"
ra_stop

# 44b: log in from Settings with the on-screen keyboard; then the row says who
ra_setup t44b
ra_server; LOGSECRETS=1 ra_helper
PAD=$(printf 'frame 70\npress TRIANGLE\nframe 110\npress UP 2\nwait 30\npress CROSS\nframe 190\npress DOWN\npress CROSS\nframe 230\ntype Tester\npress OPTIONS\nframe 350\ntype %s\nframe 640\npress OPTIONS\nframe 760\npress CIRCLE\nframe 820\npress CIRCLE\nframe 860\npress OPTIONS\nframe 870\npress CROSS\n' "$RA_PASS" | python3 tests/osk_pad.py 2>/dev/null)
rc=$(LOGSECRETS=1 rarun "$T" "$PAD" "130,180,625,740,800")
expect "[ $rc = 0 ]" "login: exit code 0 (got $rc)"
expect "[ \$(ra_req r=login2 u=Tester password_ok=True) = 1 ]" "login: the password went to the server once, right, as login2"
expect "grep -q \"^token=$RA_TOKEN\$\" $T/root/retroachievements/login.txt && grep -q '^user=Tester$' $T/root/retroachievements/login.txt" "login: the server's token saved in retroachievements/login.txt"
expect "[ \$(stat -c %a $T/root/retroachievements/login.txt) = 600 ] && [ \$(stat -c %a $T/root/retroachievements) = 700 ]" "login: the file is the owner's only (600, folder 700)"
expect "! grep -r -q -F -e '$RA_PASS' -e '$RA_PASS_FORM' $T/root $T/out.txt $T/helper.txt" "login: the password is written nowhere (files, logs, output)"
expect "no_secret $T/root/logs/boot.log $T/root/logs/helper.log $T/out.txt $T/helper.txt" "login: the token is in no log"
expect "grep -q '(test) body: r=login2&u=Tester&p=\[redacted\]' $T/root/logs/boot.log && grep -q '(test) body of r=login2: r=login2&u=Tester&p=\[redacted\]' $T/root/logs/helper.log" "redaction: a body logged on purpose shows [redacted] in place of the password, in the app's log and the helper's"
expect "grep -q 'Settings, RetroAchievements: Not logged in' $T/root/logs/boot.log && grep -q 'Settings, RetroAchievements: Tester (1234 points)' $T/root/logs/boot.log" "login: the screen said Not logged in, then Tester (1234 points)"
expect "[ \$(ra_req 'ua=Snes9xPS5/$VER (PlayStation 5) Snes9x/1.63 rcheevos/12.5') -ge 1 ]" "the User-Agent: Snes9xPS5/$VER (PlayStation 5) Snes9x/1.63 rcheevos/12.5"
ra_shot "$T/dump/flip00130.ppm" ra-1-settings-logged-out.png
ra_shot "$T/dump/flip00180.ppm" ra-2-screen-logged-out.png
ra_shot "$T/dump/flip00625.ppm" ra-3-keyboard-password-masked.png
ra_shot "$T/dump/flip00740.ppm" ra-4-screen-logged-in.png
ra_shot "$T/dump/flip00800.ppm" ra-5-settings-logged-in.png
ra_stop

# 44c: a wrong password: said so, nothing saved
ra_setup t44c
ra_server; ra_helper
PAD=$(printf 'frame 70\npress TRIANGLE\nframe 110\npress UP 2\npress CROSS\nframe 190\npress DOWN\npress CROSS\nframe 230\ntype Tester\npress OPTIONS\nframe 350\ntype wrong\nframe 500\npress OPTIONS\nframe 600\npress CIRCLE\nframe 640\npress CIRCLE\nframe 680\npress OPTIONS\nframe 690\npress CROSS\n' | python3 tests/osk_pad.py 2>/dev/null)
rc=$(rarun "$T" "$PAD" "")
expect "[ $rc = 0 ] && [ \$(ra_req r=login2 password_ok=False) = 1 ]" "a wrong password: sent, refused by the server"
expect "grep -q 'Settings, RetroAchievements: Not logged in | Wrong user name or password.' $T/root/logs/boot.log && [ ! -e $T/root/retroachievements/login.txt ]" "a wrong password: the screen says so, nothing saved"
ra_stop

# 44d: the token at start; the game by its hash; unlocks from the game's memory, the leaderboard, rich presence, the badge
ra_setup t44d
ra_token
ra_server; ra_helper
rc=$(RA_CLOCK=60 rarun "$T" "0:0;$(B_HOLD 100 160);$(PAUSE_DOWN 330 7);380:$CROSS;382:0;440:$CIRCLE;442:0;470:$CIRCLE;472:0;520:$L3R3;522:0;530:$UP;532:0;540:$CROSS;542:0" "150,360,420" "$T/root/roms/RA Test.sfc")
expect "[ $rc = 0 ]" "a game: exit code 0 (got $rc)"
expect "[ \$(ra_req r=login2 token_ok=True) = 1 ] && grep -q 'logging in as Tester with the saved token' $T/root/logs/boot.log" "the saved token logs in at start, quietly"
expect "[ \$(ra_req r=achievementsets m=$RA_HASH) = 1 ] && [ \$(ra_req r=startsession g=4321 h=1) = 1 ]" "the game identified by its hash ($RA_HASH), its set loaded, a hardcore session started"
expect "[ \$(ra_note 'Snes9x RA Test | 0 of 4 achievements unlocked | Hardcore mode') = 1 ]" "at the start: one notification, 0 of 4 achievements unlocked, Hardcore mode"
expect "[ \$(ra_req r=awardachievement a=101 h=1) = 1 ] && [ \$(ra_note 'Press B | Hold B on the first controller | 5 points') = 1 ]" "B held -> work RAM \$10 = \$80 -> Press B unlocked (hardcore) and shown"
expect "[ \$(ra_req r=awardachievement a=102 h=1) = 1 ]" "200 frames + the battery RAM's \$5A (cartridge RAM, RA address \$020001) -> Battery check unlocked"
expect "[ \$(ra_req r=awardachievement a=104) = 0 ] && [ \$(ra_req r=awardachievement a=103) = 0 ]" "the others stay locked (no cheat; B not held 100 frames)"
expect "[ \$(ra_note 'Leaderboard attempt started | Quick B') = 1 ] && [ \$(ra_req r=submitlbentry i=201) = 1 ] && [ \$(ra_note 'Quick B | Your rank: 1 of 1') = 1 ]" "the leaderboard: started with B, submitted when B was let go, the rank shown"
expect "[ \$(ra_req r=ping g=4321) -ge 1 ] && python3 -c \"import json,sys; sys.exit(0 if any(json.loads(l).get('m','').startswith('Frame ') for l in open('$T/ra-requests.jsonl')) else 1)\"" "rich presence in the pings (Frame N, from work RAM \$11)"
expect "[ \$(ra_req get=/Badge/00101.png) = 1 ] && [ -s $T/root/retroachievements/badges/00101.png ]" "the badge fetched through the helper and kept (retroachievements/badges)"
expect "$CHECK $T/dump/flip00150.ppm 960 300 0 255 0 >/dev/null" "the game runs under the notifications (green while B is held)"
expect "! $CHECK $T/dump/flip00150.ppm 400 1000 0 255 0 >/dev/null 2>&1 && ! $CHECK $T/dump/flip00150.ppm 400 1000 255 0 0 >/dev/null 2>&1" "a notification box over the picture's bottom left"
expect "grep -q 'Unloading game 4321' $T/root/logs/boot.log" "the game unloaded from RetroAchievements when it closed"
expect "no_secret $T/root/logs/boot.log $T/root/logs/helper.log $T/out.txt $T/helper.txt" "the token is in no log"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt $T/helper.txt" "no sanitizer reports"
ra_shot "$T/dump/flip00150.ppm" ra-6-unlock-toast.png
ra_shot "$T/dump/flip00360.ppm" ra-7-pause-menu-hardcore.png
ra_shot "$T/dump/flip00420.ppm" ra-8-achievements-list.png
ra_stop

# 44e: mastery: the server says 3 of 4 are unlocked; B unlocks the last one
RA_UNLOCKED="102 103 104" ra_setup t44e
ra_token
ra_server; ra_helper
rc=$(rarun "$T" "0:0;$(B_HOLD 100 130);400:$L3R3;402:0;410:$UP;412:0;420:$CROSS;422:0" "" "$T/root/roms/RA Test.sfc")
expect "[ $rc = 0 ] && [ \$(ra_note 'Snes9x RA Test | 3 of 4 achievements unlocked') = 1 ]" "mastery: the start says 3 of 4"
expect "[ \$(ra_req r=awardachievement a=101 h=1) = 1 ] && [ \$(ra_note 'Game mastered! | Snes9x RA Test') = 1 ]" "mastery: the last one unlocked -> Game mastered!"
ra_stop

# 44f: hardcore: a cheat added while the game runs (the file written as an FTP upload, as in group 33) would unlock
# Secret room ($7E0012 = $42): it never reaches the game. No state loads; the cheat list stays shut.
waitlog() { for i in $(seq 1 300); do grep -q "$1" "$T/root/logs/boot.log" 2>/dev/null && return 0; sleep 0.1; done; return 1; }
secret_cheat() { mkdir -p "$T/root/cheats" && printf 'cheat\n  name: Secret\n  code: 7E0012=42\n  enable\n\n' >"$T/new.cht" && mv "$T/new.cht" "$T/root/cheats/RA Test.cht"; }
ra_setup t44f
ra_token
echo "transparency=0" >>"$T/root/snes9x-ps5.ini"
ra_server; ra_helper
( SNES9X_HOST_REALTIME=1 MAXFLIPS=2000 rarun "$T" "0:0;60:$L2UP;62:0;90:$L2DOWN;92:0;120:$L2R3;123:0;600:$L3R3;602:0;610:$DOWN;612:0;614:$DOWN;616:0;620:$CROSS;622:0;640:$UP;642:0;644:$UP;646:0;648:$UP;650:0;660:$CROSS;662:0" "" "$T/root/roms/RA Test.sfc" >"$T/rc.txt" ) &
GAME=$!
waitlog 'achievements loaded'
waitlog '\[emu\] frame 240'
secret_cheat
waitlog 'reloaded: 1 cheat groups'
wait $GAME
expect "[ \"\$(cat $T/rc.txt)\" = 0 ] && grep -q 'hardcore mode: cheats off' $T/root/logs/boot.log && grep -q 'reloaded: 1 cheat groups' $T/root/logs/boot.log" "hardcore: the cheats are off; a cheat added while the game runs is read (and kept in the list)"
expect "[ \$(ra_req r=awardachievement a=104) = 0 ]" "hardcore: that cheat (\$7E0012 = \$42) never reached the game: Secret room stays locked"
expect "grep -q 'save state 0 .*: ok' $T/root/logs/boot.log && grep -q 'load state 0: refused, hardcore mode' $T/root/logs/boot.log && grep -q '\[osd\] Hardcore mode: loading states is off' $T/root/logs/boot.log" "hardcore: saving a state works, L2 + Down loads nothing and says why"
expect "grep -q '\[osd\] Hardcore mode: cheats are off' $T/root/logs/boot.log" "hardcore: the cheat list's shortcut says cheats are off"
expect "! grep -q 'load state 0 <-' $T/root/logs/boot.log" "hardcore: the pause menu's Load state loaded nothing either"
expect "[ -s '$T/root/states/RA Test.000.ra' ]" "a state saved with RetroAchievements' progress beside it (.ra)"
expect "grep -q 'hardcore mode: Transparency stays on' $T/root/logs/boot.log" "hardcore: Transparency stays on though the settings file says off (RetroAchievements forbids it off)"
ra_stop
# the same in softcore: the cheat reaches the game (Secret room unlocked, as softcore), and states load
ra_setup t44f2
ra_token
echo "ra_hardcore=0" >>"$T/root/snes9x-ps5.ini"
ra_server; ra_helper
( SNES9X_HOST_REALTIME=1 MAXFLIPS=2000 rarun "$T" "0:0;60:$L2UP;62:0;90:$L2DOWN;92:0;600:$L3R3;602:0;610:$UP;612:0;620:$CROSS;622:0" "" "$T/root/roms/RA Test.sfc" >"$T/rc.txt" ) &
GAME=$!
waitlog 'achievements loaded'
waitlog '\[emu\] frame 240'
secret_cheat
waitlog 'reloaded: 1 cheat groups'
wait $GAME
expect "[ \"\$(cat $T/rc.txt)\" = 0 ] && [ \$(ra_req r=startsession h=0) = 1 ] && [ \$(ra_req r=awardachievement a=104 h=0) = 1 ]" "softcore: the same cheat reaches the game: Secret room unlocked as softcore"
expect "grep -q 'load state 0 <- .*: ok' $T/root/logs/boot.log && grep -q 'progress restored from the state' $T/root/logs/boot.log" "softcore: a state loads, with its RetroAchievements progress"
ra_stop
# hardcore turned on in a game: the game is reset; off again: no reset; states load again
ra_setup t44f3
ra_token
echo "ra_hardcore=0" >>"$T/root/snes9x-ps5.ini"
ra_server; ra_helper
# pause -> Hardcore mode (9th row) on; resume; L2+Down refused; pause -> off; L2+Down loads
HC="$(PAUSE_DOWN 200 8);260:$CROSS;262:0;280:$CIRCLE;282:0"
HC2="$(PAUSE_DOWN 400 8);460:$CROSS;462:0;480:$CIRCLE;482:0"
rc=$(rarun "$T" "0:0;60:$L2UP;62:0;$HC;300:$L2DOWN;302:0;$HC2;500:$L2DOWN;502:0;600:$L3R3;602:0;610:$UP;612:0;620:$CROSS;622:0" "250" "$T/root/roms/RA Test.sfc")
expect "[ $rc = 0 ] && grep -q 'hardcore on: the game is reset' $T/root/logs/boot.log" "hardcore turned on in a game: the game is reset (RetroAchievements' rule)"
expect "grep -q 'load state 0: refused, hardcore mode' $T/root/logs/boot.log" "then no state loads"
expect "grep -q '\[ra\] hardcore off' $T/root/logs/boot.log && [ \$(grep -c 'the game is reset' $T/root/logs/boot.log) = 1 ] && grep -q 'load state 0 <- .*: ok' $T/root/logs/boot.log" "turned off again: no reset, and a state loads"
expect "grep -q 'ra_hardcore=0' $T/root/snes9x-ps5.ini" "the setting kept"
ra_stop

# 44g: no server (no network): the game plays, one notification says achievements are unavailable
ra_setup t44g
ra_token
ra_helper
rc=$(rarun "$T" "0:0;$(B_HOLD 100 130);150:$L2UP;152:0;170:$L2DOWN;172:0;300:$L3R3;302:0;310:$UP;312:0;320:$CROSS;322:0" "200" "$T/root/roms/RA Test.sfc")
expect "[ $rc = 0 ] && $CHECK $T/dump/flip00200.ppm 960 540 255 0 0 >/dev/null" "offline: the game plays (exit 0, the picture at flip 200)"
expect "[ \$(ra_note 'Achievements unavailable | No connection to RetroAchievements') = 1 ] && [ \$(grep -c '\[ra\] notification' $T/root/logs/boot.log) = 1 ]" "offline: one notification, achievements unavailable (no connection)"
expect "grep -q 'load state 0 <- .*: ok' $T/root/logs/boot.log && [ -s $T/root/retroachievements/login.txt ]" "offline: no hardcore restriction without achievements; the token kept for later"
ra_stop
# the server goes away during the game: the unlock waits (rc_client retries) and goes through when it is back
ra_setup t44g2
ra_token
ra_server; ra_helper
( SNES9X_HOST_REALTIME=1 MAXFLIPS=3000 RA_CLOCK=8 rarun "$T" "0:0;$(B_HOLD 300 330);1500:$L3R3;1502:0;1510:$UP;1512:0;1520:$CROSS;1522:0" "" "$T/root/roms/RA Test.sfc" >"$T/rc.txt" ) &
GAME=$!
waitlog 'achievements loaded'
kill $RA_SRV 2>/dev/null; wait $RA_SRV 2>/dev/null; RA_SRV=
waitlog 'notification: RetroAchievements | Offline: unlocks will be sent'
expect "grep -q 'Offline: unlocks will be sent when the connection is back' $T/root/logs/boot.log" "the server gone: the unlock waits, and a notification says so"
ra_server
waitlog 'notification: RetroAchievements | Back online'
wait $GAME
expect "[ \"\$(cat $T/rc.txt)\" = 0 ] && [ \$(ra_req r=awardachievement a=101) = 1 ] && grep -q 'Back online: the unlocks were sent' $T/root/logs/boot.log" "the server back: the unlock sent once, and said so"
ra_stop

# 44h: an older helper (2.10's: it doesn't know the request): said plainly, the game plays
ra_setup t44h
ra_token
python3 - "$SNES9X_HELPER_PORT" <<'PY' &
import socket, struct, sys, time
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(('127.0.0.1', int(sys.argv[1]))); s.listen(4); s.settimeout(40)
end = time.time() + 40
while time.time() < end:
    try:
        c, _ = s.accept()
    except OSError:
        break
    req = b''
    while len(req) < 0xA10:
        d = c.recv(0xA10 - len(req))
        if not d: break
        req += d
    if len(req) == 0xA10:
        magic, cmd, pid, ret = struct.unpack_from('<IiiI', req, 0)
        if cmd == 5:  # the jailbreak: yes; anything else: closed without a word, as 2.10's helper does
            out = bytearray(req); struct.pack_into('<i', out, 12, 0); out[16:18] = b'ok'; c.sendall(bytes(out))
    c.close()
PY
OLDH=$!
sleep 0.5
rc=$(rarun "$T" "0:0;200:$L3R3;202:0;210:$UP;212:0;220:$CROSS;222:0" "150" "$T/root/roms/RA Test.sfc")
kill $OLDH 2>/dev/null; wait $OLDH 2>/dev/null
expect "[ $rc = 0 ] && $CHECK $T/dump/flip00150.ppm 960 540 255 0 0 >/dev/null" "an older helper: the game plays"
expect "grep -q 'r=login2: an older helper' $T/root/logs/boot.log && [ \$(ra_note \"Achievements unavailable | Update the helper: send the Snes9xPS5-v$VER.elf payload.\") = 1 ]" "an older helper: the notification says to send the $VER payload"
stop_helpers

# 44i: an expired token: forgotten, and Settings says to log in again (no dialog at start)
ra_setup t44i
ra_token tok-EXPIRED-000
ra_server; ra_helper
rc=$(rarun "$T" "0:0;100:$TRI;102:0;140:$UP;142:0;144:$UP;146:0;150:$CROSS;152:0;200:$CIRCLE;202:0;240:$CIRCLE;242:0;280:$OPTIONS;282:0;290:$CROSS;292:0" "")
expect "[ $rc = 0 ] && [ \$(ra_req r=login2 token_expired=True) = 1 ] && [ ! -e $T/root/retroachievements/login.txt ]" "an expired token: refused by the server, the saved login deleted"
expect "grep -q 'Settings, RetroAchievements: Not logged in | Your login has expired: log in again.' $T/root/logs/boot.log" "Settings, RetroAchievements says the login has expired"
ra_stop

# 44j: a zipped ROM is hashed by the ROM inside; the screens in Spanish are translated
ra_setup t44j
ra_token
python3 -c "import zipfile,sys; z=zipfile.ZipFile(sys.argv[1],'w',zipfile.ZIP_DEFLATED); z.write(sys.argv[2],'RA Test.sfc'); z.close()" "$T/root/roms/RA Test.zip" "$T/root/roms/RA Test.sfc"
rm -f "$T/root/roms/RA Test.sfc"
echo "language=1" >>"$T/root/snes9x-ps5.ini"
ra_server; ra_helper
rc=$(SNES9X_HOST_I18N_MISSING=$T/missing.txt rarun "$T" "0:0;$(B_HOLD 100 130);$(PAUSE_DOWN 290 7);340:$CROSS;342:0;380:$CIRCLE;382:0;400:$CIRCLE;402:0;420:$L3R3;422:0;430:$UP;432:0;440:$CROSS;442:0" "" "$T/root/roms/RA Test.zip")
expect "[ $rc = 0 ] && [ \$(ra_req r=achievementsets m=$RA_HASH) = 1 ] && [ \$(ra_req r=awardachievement a=101) = 1 ]" "a .zip: identified by the ROM inside (the same hash), and it unlocks"
expect "grep -q 'notification: Snes9x RA Test | 0 de 4 logros desbloqueados | Modo hardcore' $T/root/logs/boot.log" "Spanish: the start notification translated"
expect "[ ! -s $T/missing.txt ] || ! grep -q -i 'achiev\|hardcore\|login\|helper\|leaderboard\|RetroAchievements' $T/missing.txt" "Spanish: no RetroAchievements text shown untranslated"
ra_stop

# ---- 2.11 review fixes (each fails on the build before them; see the report's "Review fixes")
# 44k (H1): a soft patch (an .ips beside the ROM, applied by Snes9x at load) changes the game: it is hashed as patched, so
# a cheat patch can't earn unlocks under the original game's hash. The patch makes the NMI store the pad's high byte in
# $12 instead of $10: Square + Left ($42) then sets $12 = $42, Secret room's condition.
ra_setup t44k
ra_token
RA_PATCHED=$(python3 - "$T/root/roms/RA Test.sfc" "$T/root/roms/RA Test.ips" <<'PY'
import hashlib, sys
rom = bytearray(open(sys.argv[1], 'rb').read())
at = rom.index(b'\xAD\x19\x42\x85\x10') + 4  # LDA $4219; STA $10 -> STA $12
ips = b'PATCH' + at.to_bytes(3, 'big') + (1).to_bytes(2, 'big') + b'\x12' + b'EOF'
open(sys.argv[2], 'wb').write(ips)
rom[at] = 0x12
print(hashlib.md5(bytes(rom)).hexdigest())
PY
)
ra_server; ra_helper
rc=$(rarun "$T" "0:0;100:8080;160:0;300:$L3R3;302:0;310:$UP;312:0;320:$CROSS;322:0" "" "$T/root/roms/RA Test.sfc")
expect "[ $rc = 0 ] && grep -q 'IPS Patched\|IPS patched' $T/out.txt $T/root/logs/boot.log" "a soft patch: Snes9x applied the .ips beside the ROM"
expect "[ \$(ra_req r=achievementsets m=$RA_PATCHED) = 1 ] && [ \$(ra_req r=achievementsets m=$RA_HASH) = 0 ]" "a soft patch: the game is hashed as patched ($RA_PATCHED), not as the original"
expect "[ \$(ra_req r=awardachievement) = 0 ] && [ \$(ra_note 'RetroAchievements | Unknown game: no achievements') = 1 ]" "a soft patch: an unknown game, nothing unlocked (the patch's Secret room is not awarded under the original hash)"
ra_stop

# 44l (M2, L2): a slow server is not an old helper. The first login answer comes after the app's timeout (1 s here):
# the network is said to be down (not "update the helper"), the token is kept and tried again by itself, and once it is
# in, the game's set loads; the first unlock's answer is slow too, and the unlock still arrives.
ra_setup t44l
ra_token
python3 - "$T/ra.json" <<'PY'
import json, sys
c = json.load(open(sys.argv[1])); c["delay_first"] = {"login2": 3, "awardachievement": 3}; json.dump(c, open(sys.argv[1], "w"))
PY
ra_server; ra_helper
rc=$(SNES9X_HOST_RA_TIMEOUT=1 SNES9X_HOST_RA_RETRY_S=2 SNES9X_HOST_REALTIME=1 MAXFLIPS=2400 rarun "$T" "0:0;$(B_HOLD 700 760);1200:$L3R3;1202:0;1210:$UP;1212:0;1220:$CROSS;1222:0" "1207" "$T/root/roms/RA Test.sfc")
expect "[ $rc = 0 ] && ! grep -q 'an older helper\|Update the helper' $T/root/logs/boot.log" "a slow server: never taken for an older helper"
expect "[ \$(ra_req r=login2) -ge 2 ] && grep -q 'logged in as Tester' $T/root/logs/boot.log && [ -s $T/root/retroachievements/login.txt ]" "a slow server: the token login is tried again by itself and goes through"
expect "[ \$(ra_req r=achievementsets m=$RA_HASH) = 1 ] && [ \$(ra_note 'Snes9x RA Test | 0 of 4 achievements unlocked') = 1 ]" "then the game's set is loaded, in the game that was already running"
expect "[ \$(ra_req r=awardachievement a=101) -ge 1 ] && grep -q 'Achievement 101 awarded' $T/root/logs/boot.log" "a slow answer to the unlock: tried again, the unlock arrives"
expect "grep -q 'softcore for this game: it started without it' $T/root/logs/boot.log && [ \$(ra_req r=awardachievement a=101 h=1) = 0 ] && [ \$(ra_req r=awardachievement a=101 h=0) -ge 1 ]" "a set that came after the game started (states and cheats were allowed meanwhile): that game counts as softcore"
expect "grep -q 'pause menu (RetroAchievements rows: yes, hardcore: on (next game))' $T/root/logs/boot.log" "and the pause menu's Hardcore row says so: On (next game)"
ra_shot "$T/dump/flip01207.ppm" ra-10-pause-menu-next-game.png
rm -f "$T"/dump/*.ppm
ra_stop

# 44m (L1): a login the server refused is off for the session: no notification at a game's start, no Achievements or
# Hardcore rows in the pause menu (Settings still says why)
ra_setup t44m
ra_token tok-EXPIRED-000
ra_server; ra_helper
rc=$(rarun "$T" "0:0;200:$L3R3;202:0;210:$UP;212:0;220:$CROSS;222:0" "" "$T/root/roms/RA Test.sfc")
expect "[ $rc = 0 ] && [ \$(ra_req r=login2 token_expired=True) = 1 ] && ! grep -q '\[ra\] notification' $T/root/logs/boot.log" "a refused login: no notification at the game's start"
expect "grep -q 'pause menu (RetroAchievements rows: no)' $T/root/logs/boot.log" "a refused login: the pause menu is 2.10's (no Achievements, no Hardcore mode)"
ra_stop

# 44n (L3): a notification raised on the shelf is shown there: an unlock that waited for the server is sent while the
# player is back on the shelf, and "Back online" is drawn over it
ra_setup t44n
ra_token
ra_server; ra_helper
( SNES9X_HOST_REALTIME=1 MAXFLIPS=3000 RA_CLOCK=8 rarun "$T" "0:0;40:$CROSS;42:0;$(B_HOLD 300 330);500:$L3R3;502:0;510:$UP;512:0;516:$UP;518:0;524:$CROSS;526:0;1500:$OPTIONS;1502:0;1510:$CROSS;1512:0" "$(seq -s, 560 30 1490)" >"$T/rc.txt" ) &
GAME=$!
waitlog 'achievements loaded'
kill $RA_SRV 2>/dev/null; wait $RA_SRV 2>/dev/null; RA_SRV=
waitlog 'notification: RetroAchievements | Offline'
waitlog 'Unloading game 4321'
ra_server
waitlog 'shown: RetroAchievements | Back online'
wait $GAME
expect "[ \"\$(cat $T/rc.txt)\" = 0 ] && [ \$(ra_req r=awardachievement a=101) = 1 ]" "an unlock sent while the player is back on the shelf"
SHELF44=
for f in $(seq 560 30 1490); do
	d=$(printf '%s/dump/flip%05d.ppm' "$T" $f)
	[ -f "$d" ] && $CHECK "$d" 18 920 150 125 255 >/dev/null 2>&1 && ! $CHECK "$d" 960 300 0 255 0 >/dev/null 2>&1 && ! $CHECK "$d" 960 300 255 0 0 >/dev/null 2>&1 && { SHELF44=$d; break; }
done
expect "grep -q 'shown: RetroAchievements | Back online' $T/root/logs/boot.log && [ -n \"$SHELF44\" ]" "its \"Back online\" drawn on the shelf (a box at its bottom left, the game closed)"
ra_shot "$SHELF44" ra-9-shelf-notification.png
rm -f "$T"/dump/*.ppm
ra_stop

# 44o (L4): a picture's redirect to another host is not followed (the helper's allow-list holds for every hop)
ra_setup t44o
ra_token
OTHER_PORT=$((RA_PORT + 1))
mkdir -p "$T/other"
python3 -m http.server $OTHER_PORT --bind 127.0.0.1 --directory "$T/other" >"$T/other.txt" 2>&1 &
OTHER=$!
python3 - "$T/ra.json" "$OTHER_PORT" <<'PY'
import json, sys
c = json.load(open(sys.argv[1])); c["redirect_badges"] = "http://127.0.0.1:%s/elsewhere.png" % sys.argv[2]; json.dump(c, open(sys.argv[1], "w"))
PY
ra_server; ra_helper
rc=$(rarun "$T" "0:0;$(B_HOLD 100 130);300:$L3R3;302:0;310:$UP;312:0;320:$CROSS;322:0" "" "$T/root/roms/RA Test.sfc")
kill $OTHER 2>/dev/null; wait $OTHER 2>/dev/null; pkill -f "http.server $OTHER_PORT" 2>/dev/null
expect "[ $rc = 0 ] && [ \$(ra_req get=/Badge/00101.png) = 1 ] && ! grep -q 'elsewhere' $T/other.txt && [ ! -e $T/root/retroachievements/badges/00101.png ]" "a badge redirected to another host: not followed, nothing saved"
expect "[ \$(ra_req r=awardachievement a=101) = 1 ]" "the unlock itself is unaffected"
ra_stop

# 44p (M1, L5): settings RetroAchievements forbids follow hardcore when it is turned on in a game: snes9x.conf's graphic
# windows off and a Super FX clock under 100% are overridden at once; a game started with snes9x.conf forcing PAL can't
# switch to hardcore without a restart, and says so
ra_setup t44p
ra_token
printf 'ra_hardcore=0\nsuperfx_clock=50\n' >>"$T/root/snes9x-ps5.ini"
printf '[Display]\nGraphicWindows = false\n' >"$T/root/snes9x.conf"
ra_server; ra_helper
rc=$(rarun "$T" "0:0;$(PAUSE_DOWN 200 8);260:$CROSS;262:0;280:$CIRCLE;282:0;400:$L3R3;402:0;410:$UP;412:0;420:$CROSS;422:0" "" "$T/root/roms/RA Test.sfc")
expect "[ $rc = 0 ] && grep -q 'graphic windows off (snes9x.conf)' $T/root/logs/boot.log" "softcore: snes9x.conf's graphic windows off applies"
expect "grep -q 'hardcore on: the game is reset' $T/root/logs/boot.log && grep -q 'hardcore mode: graphic windows on' $T/root/logs/boot.log && grep -q 'hardcore mode: Super FX clock 100%' $T/root/logs/boot.log" "hardcore turned on: graphic windows back on and the Super FX clock at 100% at once"
ra_stop
ra_setup t44p2
ra_token
printf 'ra_hardcore=0\n' >>"$T/root/snes9x-ps5.ini"
printf '[ROM]\nPAL = true\n' >"$T/root/snes9x.conf"
ra_server; ra_helper
rc=$(rarun "$T" "0:0;$(PAUSE_DOWN 200 8);260:$CROSS;262:0;280:$CIRCLE;282:0;400:$L3R3;402:0;410:$UP;412:0;420:$CROSS;422:0" "" "$T/root/roms/RA Test.sfc")
expect "[ $rc = 0 ] && grep -q '50 fps, PAL' $T/root/logs/boot.log && grep -q 'hardcore not turned on: snes9x.conf forces PAL' $T/root/logs/boot.log && ! grep -q 'the game is reset' $T/root/logs/boot.log" "a game forced to PAL by snes9x.conf: hardcore can't be turned on mid-game (said so), the game isn't reset"
expect "grep -q 'ra_hardcore=0' $T/root/snes9x-ps5.ini" "and the setting stays off"
ra_stop

# --- 2.11 second review ---
waitcount() { for i in $(seq 1 300); do [ "$(grep -c "$1" "$T/root/logs/boot.log" 2>/dev/null)" -ge "$2" ] && return 0; sleep 0.1; done; return 1; }
OLD_HELPER_PY='
import socket, struct, sys, time
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(4); s.settimeout(40)
end = time.time() + 40
while time.time() < end:
    try:
        c, _ = s.accept()
    except OSError:
        break
    req = b""
    while len(req) < 0xA10:
        d = c.recv(0xA10 - len(req))
        if not d: break
        req += d
    if len(req) == 0xA10:
        magic, cmd, pid, ret = struct.unpack_from("<IiiI", req, 0)
        if cmd == 5:  # the jailbreak: yes; anything else: closed without a word, as 2.10 helper does
            out = bytearray(req); struct.pack_into("<i", out, 12, 0); out[16:18] = b"ok"; c.sendall(bytes(out))
    c.close()
'

# 44q (second review H1): an IPS without its "EOF" (Snes9x applies it, then calls it failed) is hashed as patched all the
# same; the same game loaded again in the same run once the patch is gone is hashed as the original (nothing left over)
ra_setup t44q
ra_token
RA_PATCHED=$(python3 - "$T/root/roms/RA Test.sfc" "$T/root/roms/RA Test.ips" <<'PY'
import hashlib, sys
rom = bytearray(open(sys.argv[1], 'rb').read())
at = rom.index(b'\xAD\x19\x42\x85\x10') + 4  # LDA $4219; STA $10 -> STA $12
open(sys.argv[2], 'wb').write(b'PATCH' + at.to_bytes(3, 'big') + (1).to_bytes(2, 'big') + b'\x12')  # no "EOF"
rom[at] = 0x12
print(hashlib.md5(bytes(rom)).hexdigest())
PY
)
ra_server; ra_helper
( SNES9X_HOST_REALTIME=1 MAXFLIPS=1700 rarun "$T" "0:0;40:$CROSS;42:0;300:$L3R3;302:0;310:$UP;312:0;316:$UP;318:0;324:$CROSS;326:0;800:$CROSS;802:0;1100:$L3R3;1102:0;1110:$UP;1112:0;1116:$UP;1118:0;1124:$CROSS;1126:0;1400:$OPTIONS;1402:0;1410:$CROSS;1412:0" "" >"$T/rc.txt" ) &
GAME=$!
waitlog '\[ra\] .*RA Test.sfc: hash'
waitcount 'first frame' 2
rm -f "$T/root/roms/RA Test.ips"
wait $GAME
expect "[ \"\$(cat $T/rc.txt)\" = 0 ] && grep -q 'a soft patch was read' $T/root/logs/boot.log && [ \$(ra_req r=achievementsets m=$RA_PATCHED) = 1 ]" "an IPS without its EOF: applied, and the game hashed as patched ($RA_PATCHED)"
expect "grep '\[ra\] .*RA Test.sfc: hash' $T/root/logs/boot.log | sed -n 2p | grep -q '$RA_HASH (' && [ \$(ra_req r=achievementsets m=$RA_HASH) = 1 ]" "the same game loaded again without the patch: hashed as the original (no patched bytes left over)"
ra_stop
# the patched bytes could not be copied (out of memory): the game is unknown, the file (not what runs) never hashed
ra_setup t44q2
ra_token
python3 - "$T/root/roms/RA Test.sfc" "$T/root/roms/RA Test.ips" <<'PY'
import sys
rom = open(sys.argv[1], 'rb').read(); at = rom.index(b'\xAD\x19\x42\x85\x10') + 4
open(sys.argv[2], 'wb').write(b'PATCH' + at.to_bytes(3, 'big') + (1).to_bytes(2, 'big') + b'\x12EOF')
PY
ra_server; ra_helper
rc=$(SNES9X_HOST_PATCH_COPY_FAILS=1 rarun "$T" "0:0;100:8080;160:0;300:$L3R3;302:0;310:$UP;312:0;320:$CROSS;322:0" "" "$T/root/roms/RA Test.sfc")
expect "[ $rc = 0 ] && [ \$(ra_req r=achievementsets) = 0 ] && [ \$(ra_note 'RetroAchievements | Unknown game: no achievements') = 1 ] && [ \$(ra_req r=awardachievement) = 0 ]" "a soft patch whose bytes could not be kept: an unknown game, the original file never hashed"
ra_stop

# 44r (second review M1a): the app started with a 2.10 helper; the player sends the 2.11 payload while it runs: the saved
# token is tried again by itself (on the shelf) and goes through
ra_setup t44r
ra_token
python3 -c "$OLD_HELPER_PY" "$SNES9X_HELPER_PORT" &
OLDH=$!
sleep 0.5
( SNES9X_HOST_RA_RETRY_S=2 SNES9X_HOST_REALTIME=1 MAXFLIPS=1500 rarun "$T" "0:0;1300:$OPTIONS;1302:0;1310:$CROSS;1312:0" "" >"$T/rc.txt" ) &
GAME=$!
waitlog 'r=login2: an older helper'
kill $OLDH 2>/dev/null; wait $OLDH 2>/dev/null
ra_server; ra_helper
waitlog 'logged in as Tester'
wait $GAME
expect "[ \"\$(cat $T/rc.txt)\" = 0 ] && grep -q 'r=login2: an older helper' $T/root/logs/boot.log && grep -q 'logged in as Tester' $T/root/logs/boot.log && [ \$(ra_req r=login2 token_ok=True) = 1 ]" "an older helper, then the 2.11 one: the saved token is tried again and goes through"
ra_stop

# 44s (second review M1b): booted with the server out of reach; it is back before the game starts: the game's start tries
# the saved token at once (no wait for the next retry), and the game is a hardcore session from its first frame
ra_setup t44s
ra_token
# (third review L3: the game-start login answers 3 s late; a state saved and loaded meanwhile: the load is refused)
python3 - "$T/ra.json" <<'PY'
import json, sys
c = json.load(open(sys.argv[1])); c["delay_first"] = {"login2": 3}; json.dump(c, open(sys.argv[1], "w"))
PY
ra_helper
( SNES9X_HOST_RA_RETRY_S=60 SNES9X_HOST_REALTIME=1 MAXFLIPS=1800 rarun "$T" "0:0;600:$CROSS;602:0;640:$L2UP;642:0;680:$L2DOWN;682:0;$(B_HOLD 900 960);1200:$L3R3;1202:0;1210:$UP;1212:0;1216:$UP;1218:0;1224:$CROSS;1226:0;1500:$OPTIONS;1502:0;1510:$CROSS;1512:0" "" >"$T/rc.txt" ) &
GAME=$!
waitlog 'login failed'
ra_server
wait $GAME
expect "[ \"\$(cat $T/rc.txt)\" = 0 ] && grep -q 'the saved login is tried again for this game' $T/root/logs/boot.log && grep -q 'logged in as Tester' $T/root/logs/boot.log" "booted offline, the server back: the game's start tries the saved token again at once"
expect "[ \$(ra_req r=achievementsets m=$RA_HASH) = 1 ] && [ \$(ra_req r=startsession g=4321 h=1) = 1 ] && [ \$(ra_req r=awardachievement a=101 h=1) = 1 ] && ! grep -q 'softcore for this game' $T/root/logs/boot.log" "the set loads behind the login: a hardcore session from the start, the unlock hardcore"
expect "grep -q 'pause menu (RetroAchievements rows: yes, hardcore: on)' $T/root/logs/boot.log" "the pause menu's Hardcore row says On"
expect "awk '/the saved login is tried again for this game/{p=1} /logged in as Tester/{p=0} p' $T/root/logs/boot.log | grep -q 'load state 0: refused, hardcore mode'" "while that login is still under way, the hardcore rules already hold: a state load is refused"
ra_stop

# 44t (second review L1): a 2.11 helper answers every RetroAchievements request, even one it refuses: an app it doesn't
# know is refused with a reason (not taken for an older helper), and a body cut short is answered as a network problem
ra_setup t44t
ra_token
ra_server
SNES9X_HOST_JB_TITLE=PPSA99203 SNES9X_RA_TEST_HOST=$RA_HOST SNES9X_PS5_ROOT=$T/root ASAN_OPTIONS=detect_leaks=0 timeout 150 "$HELPER" >"$T/helper.txt" 2>&1 &
RA_HLP=$!
waitfor "$T/root/logs/helper.log" "listening" || sleep 1
rc=$(rarun "$T" "0:0;200:$L3R3;202:0;210:$UP;212:0;220:$CROSS;222:0" "" "$T/root/roms/RA Test.sfc")
expect "[ $rc = 0 ] && grep -q 'RetroAchievements request refused: not our app' $T/root/logs/helper.log && grep -q 'r=login2: refused 0.*not Snes9x PS5' $T/root/logs/boot.log && ! grep -q 'an older helper\|Update the helper' $T/root/logs/boot.log" "a request from another app: answered \"refused\", not taken for an older helper"
ra_stop
ra_setup t44t2
ra_server; ra_helper
CUT=$(python3 - "$SNES9X_HELPER_PORT" "$RA_HOST/dorequest.php" <<'PY'
import os, socket, struct, sys
s = socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=20)
req = bytearray(0xA10)
struct.pack_into("<IiiI", req, 0, 0xDEADBEEF, 8, os.getpid(), 100)  # a body of 100 bytes announced
url = sys.argv[2].encode(); req[16:16 + len(url)] = url
ua = b"Snes9xPS5/test"; req[16 + 0x500:16 + 0x500 + len(ua)] = ua
s.sendall(bytes(req) + b"r=login2&u=")  # 11 of them, then the end
s.shutdown(socket.SHUT_WR)
a = b""
while len(a) < 0xA10:
    d = s.recv(0xA10 - len(a))
    if not d: break
    a += d
print(struct.unpack_from("<i", a, 12)[0] if len(a) == 0xA10 else "closed", a[16 + 0x500:].split(b"\0")[0].decode() if len(a) == 0xA10 else "")
PY
)
expect "[ \"$CUT\" = '-1 the request was cut short' ]" "a body cut short: answered (kRaNetwork, \"the request was cut short\"), not just closed (got: $CUT)"
ra_stop

# 44u (second review L2): a damaged badge in the cache is never there for good: a file that isn't a PNG (the signature cut
# short) is fetched again; one that looks like a PNG but doesn't decode is fetched again once the decoding fails
ra_setup t44u
ra_token
mkdir -p "$T/root/retroachievements/badges"
printf '\x89PNGjunk' >"$T/root/retroachievements/badges/00101.png"
python3 - "$T/root/retroachievements/badges/00102.png" <<'PY'
import struct, sys, zlib
ihdr = struct.pack(">IIBBBBB", 64, 64, 8, 6, 0, 0, 0)
chunk = struct.pack(">I", 13) + b"IHDR" + ihdr + struct.pack(">I", zlib.crc32(b"IHDR" + ihdr))
open(sys.argv[1], "wb").write(b"\x89PNG\r\n\x1a\n" + chunk + b"\0\0\0\x10IDATnot-a-deflate-stream" + b"\0" * 8)
PY
ra_server; ra_helper
rc=$(rarun "$T" "0:0;$(B_HOLD 100 130);700:$L3R3;702:0;710:$UP;712:0;720:$CROSS;722:0" "" "$T/root/roms/RA Test.sfc")
png_ok() { python3 -c "import sys; d=open(sys.argv[1],'rb').read(); sys.exit(0 if d[:8]==b'\x89PNG\r\n\x1a\n' and d[12:16]==b'IHDR' and b'IEND' in d else 1)" "$1"; }
expect "[ $rc = 0 ] && [ \$(ra_req get=/Badge/00101.png) = 1 ] && png_ok $T/root/retroachievements/badges/00101.png && grep -q 'the cached .*00101.png is not a picture: fetched again' $T/root/logs/boot.log && ! grep -q 'badge 00101: the cached picture doesn.t decode' $T/root/logs/boot.log" "a cached badge that isn't a PNG: not used (no decoding tried), fetched again and replaced"
expect "[ \$(ra_req r=awardachievement a=102) = 1 ] && grep -q 'badge 00102: the cached picture doesn.t decode: fetched again' $T/root/logs/boot.log && [ \$(ra_req get=/Badge/00102.png) = 1 ] && png_ok $T/root/retroachievements/badges/00102.png" "a cached badge that doesn't decode: fetched again and replaced"
ra_stop

# --- 2.11 third review ---
# 44v (M1): logged in at the start; the server lost before the game starts, so its set can't be had; the server back:
# the set is asked for again by itself, and that game counts as softcore (states and cheats were allowed meanwhile)
ra_setup t44v
ra_token
ra_server; ra_helper
( SNES9X_HOST_RA_RETRY_S=2 SNES9X_HOST_REALTIME=1 MAXFLIPS=1800 rarun "$T" "0:0;300:$CROSS;302:0;$(B_HOLD 1100 1160);1400:$L3R3;1402:0;1410:$UP;1412:0;1416:$UP;1418:0;1424:$CROSS;1426:0;1600:$OPTIONS;1602:0;1610:$CROSS;1612:0" "" >"$T/rc.txt" ) &
GAME=$!
waitlog 'logged in as Tester'
kill $RA_SRV 2>/dev/null; wait $RA_SRV 2>/dev/null; RA_SRV=
waitlog 'achievements could not be loaded'
waitcount 'set is asked for again in' 2 # (fourth review: the first retry fails too, so its failure isn't said again)
ra_server
wait $GAME
expect "[ \"\$(cat $T/rc.txt)\" = 0 ] && [ \$(grep -c 'the game.s set is asked for again in' $T/root/logs/boot.log) -ge 2 ] && grep -q 'its request had failed; softcore for this game' $T/root/logs/boot.log && [ \$(ra_req r=achievementsets m=$RA_HASH) = 1 ] && [ \$(ra_note 'Snes9x RA Test | 0 of 4 achievements unlocked') = 1 ]" "logged in, the game's set lost to the network: asked for again by itself once the server is back"
expect "[ \$(ra_req r=awardachievement a=101 h=0) -ge 1 ] && [ \$(ra_req r=awardachievement a=101 h=1) = 0 ] && [ \$(ra_note 'Achievements unavailable') = 1 ]" "that game counts as softcore; \"unavailable\" said once, not at each retry"
ra_stop

# 44w (M2): no saved-token retry starts while the player types a login: the saved login failed (no server), the server is
# back once Settings is open, the retry (8 s after the failure) falls due while the keyboard is open (about 3.5 s to 11.5 s
# after it); the password login then goes through, alone
ra_setup t44w
ra_token
ra_helper
PAD=$(printf 'frame 70\npress TRIANGLE\nframe 110\npress UP 2\nwait 30\npress CROSS\nframe 190\npress DOWN\npress CROSS\nframe 230\ntype Tester\npress OPTIONS\nframe 350\ntype %s\nframe 640\npress OPTIONS\nframe 760\npress CIRCLE\nframe 820\npress CIRCLE\nframe 860\npress OPTIONS\nframe 870\npress CROSS\n' "$RA_PASS" | python3 tests/osk_pad.py 2>/dev/null)
( SNES9X_HOST_RA_RETRY_S=8 SNES9X_HOST_REALTIME=1 MAXFLIPS=1200 rarun "$T" "$PAD" "" >"$T/rc.txt" ) &
GAME=$!
waitlog 'Settings, RetroAchievements:'
ra_server
wait $GAME
expect "[ \"\$(cat $T/rc.txt)\" = 0 ] && grep -q 'login keyboard open' $T/root/logs/boot.log && [ \$(awk '/login keyboard open/{p=1} /login keyboard closed/{p=0} p' $T/root/logs/boot.log | grep -c 'with the saved token') = 0 ]" "the login keyboard open: no saved-token login starts while the player types"
expect "grep -q 'logging in as Tester with a password' $T/root/logs/boot.log && [ \$(ra_req r=login2 u=Tester password_ok=True) = 1 ] && grep -q 'Settings, RetroAchievements: Tester (1234 points)' $T/root/logs/boot.log && ! grep -q 'password login refused' $T/root/logs/boot.log" "then the password login goes through, alone"
ra_stop

echo "== 45. netplay (2.12): two and three consoles through the menus (the host's address typed on the keyboard), each player's pad on every console, the multitap for a third player, a pause on one console stops all, a state the host loads reaches the others, frames run again (rollback) in the real core without a disagreement, MSU-1 audio included, a console that joined keeps its battery save and gets its game back, another game refused, the texts translated, this console's internet address on the Netplay screen (2.13)"
# A console: the app in the background with its own root, at the display's pace (as on a PS5); rc in $t/rc.txt.
npstart() { # dir pad dumps rom [VAR=value...]
	local t=$1 pad=$2 dumps=$3 rom=$4
	shift 4
	( env "$@" SNES9X_HOST_OFFLINE=1 SNES9X_HOST_REALTIME=1 SNES9X_PS5_ROOT=$t/root SNES9X_PS5_HOMEBREW=$t/homebrew \
		SNES9X_HOST_DUMP_DIR=$t/dump SNES9X_HOST_DUMP=$dumps SNES9X_HOST_MAX_FLIPS=3000 SNES9X_HOST_PAD="$pad" \
		ASAN_OPTIONS=detect_leaks=0 timeout 150 "$BIN" "$rom" >"$t/out.txt" 2>&1; echo $? >"$t/rc.txt" ) &
}
# the pause menu (L3 + R3 at flip $1), down to Netplay, then the steps after it (osk_pad.py's), then back to the game
npmenu() { # flip steps
	local f=$1 steps=$2
	printf '%s:%x;%s:0;%s' "$f" $((0x$L3R3)) $((f + 2)) "$(printf 'frame %d\npress DOWN 6\npress CROSS\nwait 10\n%s\nwait 20\npress CIRCLE\nwait 10\npress CIRCLE\n' $((f + 20)) "$steps" | python3 tests/osk_pad.py 2>/dev/null)"
}
# a hold of a button from flip $1 to $2, then the pause menu's Quit at $3
nphold() { printf ';%s:%s;%s:0' "$1" "$3" "$2"; }
npquit() { printf ';%s:%x;%s:0;%s:%s;%s:0;%s:%s;%s:0' "$1" $((0x$L3R3)) $(($1 + 2)) $(($1 + 20)) $UP $(($1 + 22)) $(($1 + 30)) $CROSS $(($1 + 32)); }
pix() { python3 -c "
import sys
d = open(sys.argv[1], 'rb').read()
p = d.split(b'\n', 3); w, h = map(int, p[1].split()); x, y = int(sys.argv[2]), int(sys.argv[3]); i = (y * w + x) * 3
print('%d,%d,%d' % tuple(p[3][i:i + 3]))" "$@" 2>/dev/null; }
# a console's session counts, from boot.log's closing line: rollbacks, then resyncs
nprb() { local n; n=$(sed -n 's/.*\[netplay\] the session: \([0-9]*\) rollback(s).*/\1/p' "$1" | tail -1); echo "${n:-0}"; }
nprs() { sed -n 's/.*\[netplay\] the session: .* \([0-9]*\) resync(s).*/\1/p' "$1" | tail -1; }
# a colour in one of a console's pictures (dir colour flip...): a console shows the other's pad at another flip than the
# other's own (it started later, and its menus flip slower), so a window of pictures is looked at
npcolour() { local d=$1 c=$2 f; shift 2; for f in "$@"; do [ "$(pix $d/dump/flip00$f.ppm 960 540)" = $c ] && return 0; done; return 1; }
# Each console goes by its own flips, and the host starts first (by 0.3 s, about 20 flips, and more under load): a check of
# the other console's pad on the host is placed well inside the hold. A console's menus flip slower than its game here
# (about 25 a second under the sanitizers), so the console in a menu falls further behind in flips.
NPORT=$((40000 + RANDOM % 9000))
H=$(newroot t45h); J=$(newroot t45j)
python3 tests/make_test_rom.py "$H/root/roms/np.sfc" netplay >/dev/null
cp "$H/root/roms/np.sfc" "$J/root/roms/np.sfc"
# 2.13: the host with a CPU overclock (+100%), which the other console takes for the session (its own is none)
printf 'netplay_port=%d\ncpu_overclock=100\n' $NPORT >>"$H/root/snes9x-ps5.ini"
printf 'netplay_port=%d\nlanguage=2\n' $NPORT >>"$J/root/snes9x-ps5.ini"
# the host: Netplay, Host a game; B (player 1) held 400-500, tapped at 540 and 580; quits at 1300. The other: types the
# host's address, Join a game; B (player 2) tapped at 520 and 560, held 600-700, tapped at 720 and 740; in its pause
# menu 760-860 (everyone waits, then goes on); quits after the host left. (The taps: pads that change, so the console a
# little ahead guesses wrong and runs frames again.)
HPAD="0:0;$(npmenu 60 'press DOWN 5
press CROSS')$(nphold 400 500 $CROSS)$(nphold 540 550 $CROSS)$(nphold 580 590 $CROSS)$(npquit 1300)"
JPAD="0:0;$(npmenu 60 'press DOWN 2
field 127.0.0.1
press DOWN 4
press CROSS')$(nphold 520 530 $CROSS)$(nphold 560 570 $CROSS)$(nphold 600 700 $CROSS)$(nphold 720 730 $CROSS)$(nphold 740 750 $CROSS);760:$L3R3;762:0;860:$CIRCLE;862:0$(npquit 1500)"
npstart "$H" "$HPAD" "410,430,450,470,490,620,640,660,680,700,720,740,760,780,800,820,840,860,900,940" "$H/root/roms/np.sfc"
sleep 0.3
npstart "$J" "$JPAD" "300,320,340,360,380,400,420,440,460,480,500,520,540,560,650" "$J/root/roms/np.sfc" SNES9X_HOST_I18N_MISSING="$J/missing.txt"
wait
expect "[ \"\$(cat $H/rc.txt)\" = 0 ] && [ \"\$(cat $J/rc.txt)\" = 0 ]" "two consoles: both exit 0"
expect "grep -q '\[netplay\] hosting on TCP $NPORT' $H/root/logs/boot.log && grep -q '\[netplay\] playing: player(s) 1 to 1 here' $H/root/logs/boot.log" "the host hosts from the pause menu's Netplay screen"
expect "grep -q 'netplay_address=127.0.0.1' $J/root/snes9x-ps5.ini && grep -q '\[netplay\] joining 127.0.0.1 on TCP $NPORT' $J/root/logs/boot.log && grep -q '\[netplay\] playing: player(s) 2 to 2 here' $J/root/logs/boot.log" "the other types the host's address on the keyboard and joins as player 2"
expect "grep -q 'epoch 1: the host.s state loaded' $J/root/logs/boot.log" "... and gets the host's game"
expect "npcolour $H 255,0,0 410 430 450 470 490 && npcolour $J 255,0,0 300 320 340 360 380 400 420 440 460 480 500 520 540 560" "player 1's B (the host's pad): red on both consoles"
expect "npcolour $H 0,255,0 620 640 660 680 700 720 740 760 780 800 820 840 && [ \"\$(pix $J/dump/flip00650.ppm 960 540)\" = 0,255,0 ]" "player 2's B (the other console's pad): green on both"
box=no
for f in 00860 00900 00940; do [ "$(pix $H/dump/flip$f.ppm 960 965)" = 26,24,48 ] && box=yes; done
paused_at=$(sed -n 's/.*\[netplay\] waiting at frame \([0-9]*\): Netplay: paused on another console.*/\1/p' $H/root/logs/boot.log | tail -1)
ended_at=$(sed -n 's/.*\[netplay\] disconnected (epoch [0-9]*, frame \([0-9]*\),.*/\1/p' $H/root/logs/boot.log | tail -1)
expect "[ $box = yes ] && [ -n \"$paused_at\" ]" "the other console in its pause menu: the host's game waits, and says why"
expect "[ -n \"$paused_at\" ] && [ -n \"$ended_at\" ] && [ ${ended_at:-0} -gt $(( ${paused_at:-0} + 60 )) ]" "... and when it is back in the game, both go on (the host waited at frame ${paused_at:-?}, left at ${ended_at:-?})"
rb=$(( $(nprb $H/root/logs/boot.log) + $(nprb $J/root/logs/boot.log) ))
expect "[ \"\$(nprs $H/root/logs/boot.log)\" = 0 ] && [ \"\$(nprs $J/root/logs/boot.log)\" = 0 ] && [ $rb -gt 0 ] && ! grep -q 'the game differs' $H/root/logs/boot.log" "frames were run again ($rb rollback(s) on the two) and the two never disagreed (the state checksums compared about once a second)"
expect "grep -q 'stopped: The host closed the session' $J/root/logs/boot.log && grep -q 'game is back as it was before the session' $J/root/logs/boot.log" "the host quits: the other console is told, and gets its own game back"
expect "grep -q '\[emu\] CPU overclock: 262 extra lines a frame' $J/root/logs/boot.log && grep -q '^cpu_overclock=0$' $J/root/snes9x-ps5.ini" "2.13: the other console runs the host's CPU overclock during the session (its own setting stays none)"
# (as group 27: only texts with words count; "4:3" and the like pass through)
grep -E '[A-Za-z]{2}' "$J/missing.txt" >"$J/untranslated.txt" 2>/dev/null
expect "grep -q 'O anfitrião encerrou a sessão.' $J/root/logs/boot.log && [ ! -s $J/untranslated.txt ]" "Portuguese: every text shown is translated, the netplay screen's and messages included ($(tr '\n' '|' <"$J/untranslated.txt" 2>/dev/null))"
expect "! grep -q 'runtime error\|AddressSanitizer' $H/out.txt $J/out.txt" "no sanitizer reports"

# three consoles' worth of players: the host brings two controllers (players 1 and 2), the other is player 3 on the
# multitap; the host loads a state during the session and the other gets it; the other's battery save stays its own
H=$(newroot t45h3); J=$(newroot t45j3); X=$(newroot t45x)
python3 tests/make_test_rom.py "$H/root/roms/np.sfc" netplay >/dev/null
cp "$H/root/roms/np.sfc" "$J/root/roms/np.sfc"
NPORT=$((NPORT + 1))
printf 'netplay_port=%d\nnetplay_players=2\n' $NPORT >>"$H/root/snes9x-ps5.ini"
printf 'netplay_port=%d\nnetplay_address=127.0.0.1\n' $NPORT >>"$J/root/snes9x-ps5.ini"
L2UP=$(printf %x $((0x$L2 | 0x$UP))); L2DOWN=$(printf %x $((0x$L2 | 0x$DOWN)))
HPAD="0:0;$(npmenu 60 'press DOWN 5
press CROSS');380:$L2UP;382:0$(nphold 400 480 $CROSS);700:$L2DOWN;702:0$(npquit 1100)"
JPAD="0:0;$(npmenu 120 'press DOWN 6
press CROSS')$(nphold 600 680 $CROSS);800:$L2DOWN;802:0$(npquit 1000)"
npstart "$H" "$HPAD" "540,600,620,640,660,680,700,720,740,760,780,800,820,840" "$H/root/roms/np.sfc" SNES9X_HOST_PADS=2 SNES9X_HOST_PAD2="0:0;500:4000;580:0"
sleep 0.3
npstart "$J" "$JPAD" "620,640,660,680" "$J/root/roms/np.sfc"
wait
expect "[ \"\$(cat $H/rc.txt)\" = 0 ] && [ \"\$(cat $J/rc.txt)\" = 0 ]" "two players on the host and one on the other: both exit 0"
expect "grep -q 'playing: player(s) 1 to 2 here, epoch 1, multitap on' $H/root/logs/boot.log && grep -q 'playing: player(s) 3 to 3 here, epoch 1, multitap on' $J/root/logs/boot.log && grep -q 'port 2: multitap' $J/root/logs/boot.log" "players 1-2 on the host, 3 on the other, the multitap plugged in on both"
expect "[ \"\$(pix $H/dump/flip00540.ppm 960 540)\" = 0,255,0 ]" "the host's second controller is player 2 (green)"
expect "npcolour $H 0,0,255 600 620 640 660 680 700 720 740 760 780 800 820 840 && npcolour $J 0,0,255 620 640 660 680" "the other console's controller is player 3, on the multitap (blue on both)"
expect "grep -q 'load state 0 .*: ok' $H/root/logs/boot.log && grep -q 'epoch 2 (the host.s game changed)' $H/root/logs/boot.log && grep -q 'epoch 2: the host.s state loaded' $J/root/logs/boot.log" "the host loads a state: every console gets it"
expect "grep -q 'load state 0: refused, netplay' $J/root/logs/boot.log && grep -q 'Netplay: only the host can load a state' $J/root/logs/boot.log" "the other console can't load one (and says so)"
expect "grep -q 'Player 3 left the game' $H/root/logs/boot.log && grep -q 'hosting: nobody else in (a console left)' $H/root/logs/boot.log" "it quits first: the host says player 3 left, and plays on alone"
expect "! grep -q 'the game differs' $H/root/logs/boot.log && ! grep -q 'runtime error\|AddressSanitizer' $H/out.txt $J/out.txt" "no disagreement, no sanitizer reports"

# MSU-1: the console that joined plays the host's MSU-1 track from its own files, and frames run again (both consoles'
# pads change) leave the two in agreement: the track's sample-rate remainder, outside Snes9x's snapshot, goes with each state
H=$(newroot t45hm); J=$(newroot t45jm)
for d in "$H" "$J"; do
	python3 tests/make_test_rom.py "$d/root/roms/Msu Test.sfc" msu >/dev/null
	: >"$d/root/roms/Msu Test.msu"
	python3 -c "
import struct,sys
pcm=b''.join(struct.pack('<hh',v,v) for v in (4000 if (i//50)%2 else -4000 for i in range(44100)))
open(sys.argv[1],'wb').write(b'MSU1'+struct.pack('<I',0)+pcm)" "$d/root/roms/Msu Test-1.pcm"
done
NPORT=$((NPORT + 1))
printf 'netplay_port=%d\n' $NPORT >>"$H/root/snes9x-ps5.ini"
printf 'netplay_port=%d\nnetplay_address=127.0.0.1\n' $NPORT >>"$J/root/snes9x-ps5.ini"
HPAD="0:0;$(npmenu 60 'press DOWN 5
press CROSS')$(nphold 300 320 $CROSS)$(nphold 400 420 $CROSS)$(nphold 500 520 $CROSS)$(nphold 600 620 $CROSS)$(npquit 900)"
JPAD="0:0;$(npmenu 120 'press DOWN 6
press CROSS')$(nphold 350 370 $CROSS)$(nphold 450 470 $CROSS)$(nphold 550 570 $CROSS)$(nphold 650 670 $CROSS)$(npquit 1100)"
npstart "$H" "$HPAD" "" "$H/root/roms/Msu Test.sfc"
sleep 0.3
npstart "$J" "$JPAD" "" "$J/root/roms/Msu Test.sfc" SNES9X_HOST_AUDIO_STATS=1
wait
# the joiner's audio during the session only: between the host's state loaded and its own game back (out.txt keeps the
# app's lines and the host's audio counts in order)
nz=$(awk '/epoch 1: the host.s state loaded/ { on = 1 } /game is back as it was before the session/ { on = 0 }
	on && /\[host\] audio/ { n = $0; sub(/.*played, /, "", n); sub(/ non-zero.*/, "", n); if (first == "") first = n; last = n }
	END { print (first == "" ? 0 : last - first) }' "$J/out.txt")
rb=$(( $(nprb $H/root/logs/boot.log) + $(nprb $J/root/logs/boot.log) ))
expect "[ \"\$(cat $H/rc.txt)\" = 0 ] && [ \"\$(cat $J/rc.txt)\" = 0 ] && grep -q 'epoch 1: the host.s state loaded' $J/root/logs/boot.log && grep -q 'game is back as it was before the session' $J/root/logs/boot.log" "MSU-1: the other console joins and gets its own game back after the host left"
expect "[ $nz -gt 100000 ]" "... the host's track plays on it during the session, from its own files ($nz non-zero samples counted in the session)"
expect "[ \"\$(nprs $H/root/logs/boot.log)\" = 0 ] && [ \"\$(nprs $J/root/logs/boot.log)\" = 0 ] && [ $rb -gt 0 ] && ! grep -q 'the game differs' $H/root/logs/boot.log" "... frames run again ($rb rollback(s) on the two) and the consoles never disagreed"
expect "! grep -q 'runtime error\|AddressSanitizer' $H/out.txt $J/out.txt" "no sanitizer reports"

# a battery save: the console that joined plays the host's save, and keeps its own (an "sram" ROM: 2 KiB of battery RAM)
H=$(newroot t45hs); J=$(newroot t45js)
python3 tests/make_test_rom.py "$H/root/roms/save.sfc" sram >/dev/null
cp "$H/root/roms/save.sfc" "$J/root/roms/save.sfc"
mkdir -p "$H/root/saves" "$J/root/saves"
python3 -c "import sys; b = bytearray(2048); b[1] = 0x11; open(sys.argv[1], 'wb').write(b)" "$H/root/saves/save.srm"
python3 -c "import sys; b = bytearray(2048); b[1] = 0x99; open(sys.argv[1], 'wb').write(b)" "$J/root/saves/save.srm"
NPORT=$((NPORT + 1))
printf 'netplay_port=%d\n' $NPORT >>"$H/root/snes9x-ps5.ini"
printf 'netplay_port=%d\nnetplay_address=127.0.0.1\n' $NPORT >>"$J/root/snes9x-ps5.ini"
npstart "$H" "0:0;$(npmenu 60 'press DOWN 5
press CROSS')$(npquit 700)" "" "$H/root/roms/save.sfc"
sleep 0.3
npstart "$J" "0:0;$(npmenu 120 'press DOWN 6
press CROSS')$(npquit 500)" "" "$J/root/roms/save.sfc"
wait
srm_byte() { python3 -c "import sys; print(open(sys.argv[1], 'rb').read()[1])" "$1" 2>/dev/null; }
expect "grep -q 'epoch 1: the host.s state loaded' $J/root/logs/boot.log && [ \"\$(srm_byte $J/root/saves/save.srm)\" = 153 ] && [ \"\$(srm_byte $H/root/saves/save.srm)\" = 17 ]" "the console that joined played the host's battery RAM, and its own save is as it was"
expect "grep -q 'game is back as it was before the session' $J/root/logs/boot.log" "... its game put back before the save was written"

# another game: refused, and the console that asked says why
H=$(newroot t45hr); J=$(newroot t45jr)
python3 tests/make_test_rom.py "$H/root/roms/np.sfc" netplay >/dev/null
python3 tests/make_test_rom.py "$J/root/roms/np.sfc" ntsc >/dev/null
NPORT=$((NPORT + 1))
printf 'netplay_port=%d\n' $NPORT >>"$H/root/snes9x-ps5.ini"
printf 'netplay_port=%d\nnetplay_address=127.0.0.1\n' $NPORT >>"$J/root/snes9x-ps5.ini"
npstart "$H" "0:0;$(npmenu 60 'press DOWN 5
press CROSS')$(npquit 500)" "" "$H/root/roms/np.sfc"
sleep 0.3
npstart "$J" "0:0;$(npmenu 120 'press DOWN 6
press CROSS
wait 60')$(npquit 400)" "" "$J/root/roms/np.sfc"
wait
expect "grep -q 'refused (1 rom)' $H/root/logs/boot.log && grep -q 'stopped: The host is playing another game, or another version of it.' $J/root/logs/boot.log" "another game: the host refuses it, the other is told why"
expect "grep -q '\[netplay\] hosting: nobody else in' $H/root/logs/boot.log && ! grep -q 'epoch 1' $H/root/logs/boot.log" "... and the host's game goes on alone"

# 2.13: the Netplay screen shows this console's internet address, asked of a public service (a local server here, that
# answers as api.ipify.org does); a service that answers something else than an address gives none
for v in ip bad; do
	T=$(newroot t45$v)
	python3 tests/make_test_rom.py "$T/root/roms/np.sfc" netplay >/dev/null
	mkdir -p "$T/srv" && printf '203.0.113.7\n' >"$T/srv/ip.txt" && printf '<html>busy</html>\n' >"$T/srv/bad.txt"
	PORT=18147
	(cd "$T/srv" && exec python3 -m http.server $PORT --bind 127.0.0.1 >/dev/null 2>&1) &
	SRVPID=$!
	sleep 1
	export SNES9X_PUBLIC_IP_URL="http://127.0.0.1:$PORT/$v.txt"
	rc=$(OFFLINE= SNES9X_HOST_REALTIME=1 run "$T" "0:0;$(npmenu 60 'wait 120')$(npquit 400)" "" "$T/root/roms/np.sfc")
	unset SNES9X_PUBLIC_IP_URL
	kill $SRVPID 2>/dev/null
done
T=$(dirname $T)
expect "grep -q 'internet address: http://127.0.0.1:18147/ip.txt answered' $T/t45ip/root/logs/boot.log && grep -q 'internet address (host build): 203.0.113.7' $T/t45ip/root/logs/boot.log" "the Netplay screen's internet address: the service's answer"
expect "grep -q 'internet address: http://127.0.0.1:18147/bad.txt answered something else' $T/t45bad/root/logs/boot.log && ! grep -q 'internet address (host build)' $T/t45bad/root/logs/boot.log" "... and none from an answer that isn't an address"

echo "== 46. run-ahead and 4:3 integer height (2.13): the frame shown is the one n frames ahead (a game that answers B two frames late answers at once with 2), the sound is the same sample for sample (MSU-1 included, from files or a .msu1 pack), the game's own frames and state are untouched; a state that doesn't come back or a game too slow turns it off; the setting's row; the 4:3 integer-height picture"
# the backdrop at the picture's centre: g when green, r when red (lag.sfc paints green from B two frames before)
lagcol() { python3 -c "
import sys
d = open(sys.argv[1], 'rb').read()
p = d.split(b'\n', 3); w, h = map(int, p[1].split()); i = (540 * w + 960) * 3
r, g = p[3][i], p[3][i + 1]
print('g' if g > 128 and r < 128 else 'r' if r > 128 and g < 128 else '?')" "$1" 2>/dev/null; }
# Snes9x's on-screen message (yellow letters) at the bottom of a flip: y when there is one, n when not
osdshown() { python3 -c "
import sys
d = open(sys.argv[1], 'rb').read(); p = d.split(b'\\n', 3); w, h = map(int, p[1].split()); px = p[3]
n = sum(1 for y in range(940, h, 2) for x in range(0, w, 2) if px[(y * w + x) * 3] > 200 and px[(y * w + x) * 3 + 1] > 200 and px[(y * w + x) * 3 + 2] < 100)
print('y' if n > 20 else 'n')" "$1" 2>/dev/null; }
# two flips show the same picture: rows 100 to 899 (the on-screen messages are drawn below them)
samepic() { python3 -c "
import sys
def rows(f):
    d = open(f, 'rb').read(); p = d.split(b'\\n', 3); w, h = map(int, p[1].split()); return p[3][100 * w * 3:900 * w * 3]
sys.exit(0 if rows(sys.argv[1]) == rows(sys.argv[2]) else 1)" "$1" "$2" 2>/dev/null; }
firstgreen() { local f; for f in $(seq ${2:-96} $((${2:-96} + 14))); do [ "$(lagcol "$1/dump/flip$(printf %05d $f).ppm")" = g ] && { echo $f; return; }; done; echo none; }
# a state file's game blocks, as fe_emu.cpp's StateHash takes them, without the ROM's file name (NAM: another folder here)
statesum() { python3 -c "
import sys, zlib
d = open(sys.argv[1], 'rb').read()
if d[:2] == b'\x1f\x8b':
    import gzip; d = gzip.decompress(d)
pos = d.index(b'\n') + 1; crc = zlib.crc32(d[:pos])
while pos + 11 <= len(d) and d[pos + 3:pos + 4] == b':' and d[pos + 10:pos + 11] == b':':
    b = d[pos:pos + 11]
    n = int.from_bytes(b[6:10], 'big') if b[4:6] == b'--' else int(b[4:10])
    if b[:3] not in (b'SHO', b'MID', b'NAM'):
        crc = zlib.crc32(d[pos:pos + 11 + n], crc)
    pos += 11 + n
print('%08x' % crc)" "$1" 2>/dev/null; }
# a. B held from flip 100 to 170; a quick save at 150 (L2 + Up, B still held)
T0=$(newroot t46a0); T2=$(newroot t46a2)
for t in "$T0" "$T2"; do python3 tests/make_test_rom.py "$t/root/roms/lag.sfc" lag >/dev/null; done
printf 'run_ahead=2\n' >>"$T2/root/snes9x-ps5.ini"
PADA="0:0;100:$CROSS;150:$(printf %x $((0x$CROSS | 0x$L2 | 0x$UP)));152:$CROSS;170:0;220:$L3R3;222:0;232:$UP;234:0;240:$CROSS;242:0"
DUMPS="60,62,$(seq -s, 96 110),120,122"
rc0=$(run "$T0" "$PADA" "$DUMPS" "$T0/root/roms/lag.sfc")
rc2=$(run "$T2" "$PADA" "$DUMPS" "$T2/root/roms/lag.sfc")
g0=$(firstgreen "$T0"); g2=$(firstgreen "$T2")
expect "[ $rc0 = 0 ] && [ $rc2 = 0 ]" "both runs exit 0 (got $rc0, $rc2)"
expect "grep -q 'run-ahead ready: state [0-9]* bytes' $T2/root/logs/boot.log && ! grep -q 'run-ahead' $T0/root/logs/boot.log" "run_ahead=2: run-ahead checks the game's state once; without it, nothing"
expect "[ \"$g0\" != none ] && [ \"$g2\" != none ] && [ \$(( $g0 - $g2 )) = 2 ]" "B answered two frames sooner with 2 frames of run-ahead (green from flip $g0 without, $g2 with)"
expect "samepic $T2/dump/flip00060.ppm $T0/dump/flip00062.ppm && samepic $T2/dump/flip00120.ppm $T0/dump/flip00122.ppm" "with 2, the picture at flips 60 and 120 is the one without at 62 and 122 (the frame counter in the blue)"
expect "! samepic $T0/dump/flip00060.ppm $T0/dump/flip00062.ppm" "... and the pictures do differ from frame to frame"
expect "[ -f $T0/root/states/lag.000 ] && [ \"\$(statesum $T0/root/states/lag.000)\" = \"\$(statesum $T2/root/states/lag.000)\" ]" "the state saved at flip 150 is the same game state with run-ahead as without (its picture aside)"
expect "[ \"\$(osdshown $T0/dump/flip00062.ppm)\" = y ] && [ \"\$(osdshown $T2/dump/flip00062.ppm)\" = y ]" "the game's opening message is still up at flip 62 with run-ahead, as without (the frames run ahead don't use up its time)"
expect "! grep -q 'runtime error\|AddressSanitizer' $T0/out.txt $T2/out.txt" "no sanitizer reports"
# b. the sound, sample for sample: an MSU-1 game (its track from files, then from a .msu1 pack), without run-ahead, with
#    2 and with 4 frames
for kind in files pack; do
	for n in 0 2 4; do
		T=$(newroot t46b$kind$n)
		mkdir -p "$T/root/roms/Sub"
		python3 tests/make_test_rom.py "$T/root/roms/Sub/Msu Test.sfc" lagmsu >/dev/null
		if [ $kind = files ]; then
			: >"$T/root/roms/Sub/Msu Test.msu"
			msu_pcm "$T/root/roms/Sub/Msu Test-1.pcm"
		else
			msu_pcm "$T/track.pcm"
			python3 -c "import zipfile,sys; z=zipfile.ZipFile(sys.argv[1],'w'); z.writestr('Msu Test.msu',b''); z.write(sys.argv[2],'Msu Test-1.pcm'); z.close()" "$T/root/roms/Sub/Msu Test.msu1" "$T/track.pcm"
		fi
		printf 'run_ahead=%d\n' $n >>"$T/root/snes9x-ps5.ini"
		SNES9X_HOST_MIX_DUMP=$T/mix.raw run "$T" "0:0;80:$CROSS;140:0;300:$L3R3;305:0;320:$UP;322:0;330:$CROSS;332:0" "" "$T/root/roms/Sub/Msu Test.sfc" >/dev/null
	done
	B0=$WORK/t46b${kind}0; B2=$WORK/t46b${kind}2; B4=$WORK/t46b${kind}4
	nz=$(python3 -c "import sys,array; a=array.array('h'); a.frombytes(open(sys.argv[1],'rb').read()); print(sum(1 for v in a if v))" "$B0/mix.raw" 2>/dev/null)
	if [ $kind = files ]; then
		expect "[ \"${nz:-0}\" -gt 100000 ] && grep -q 'run-ahead ready' $B2/root/logs/boot.log && grep -q 'run-ahead ready' $B4/root/logs/boot.log" "MSU-1 ($kind): the track is heard (${nz:-0} non-zero samples) and run-ahead is on with 2 and 4"
	else
		expect "[ \"${nz:-0}\" -gt 100000 ] && [ \$(grep -c 'run-ahead: off for this game (its MSU-1 files are in a .msu1 pack)' $B4/root/logs/boot.log) = 1 ]" "MSU-1 ($kind): the track is heard (${nz:-0} non-zero samples); run-ahead off for the game (a .msu1 pack), said once"
	fi
	expect "[ -s $B0/mix.raw ] && cmp -s $B0/mix.raw $B2/mix.raw && cmp -s $B0/mix.raw $B4/mix.raw" "MSU-1 ($kind): every sample mixed is the same with 2 and 4 frames of run-ahead as without ($(stat -c %s $B0/mix.raw 2>/dev/null) bytes)"
	expect "! grep -q 'runtime error\|AddressSanitizer' $B0/out.txt $B2/out.txt $B4/out.txt" "no sanitizer reports"
done
# b2. a battery save: written once with 2 frames of run-ahead, as without (not from the frames run ahead)
T=$(newroot t46s)
python3 tests/make_test_rom.py "$T/root/roms/save.sfc" sram >/dev/null
printf 'run_ahead=2\n' >>"$T/root/snes9x-ps5.ini"
rc=$(run "$T" "0:0;300:$L3R3;302:0;312:$UP;314:0;320:$CROSS;322:0" "" "$T/root/roms/save.sfc")
expect "[ $rc = 0 ] && [ \$(grep -c 'battery save -> .*(ok)' $T/root/logs/boot.log) -ge 1 ] && [ \$(grep -c 'battery save -> .*(ok)' $T/root/logs/boot.log) = \$(grep -c 'battery save -> ' $T/root/logs/boot.log) ] && [ \"\$(head -c1 $T/root/saves/save.srm 2>/dev/null | od -An -tx1 | tr -d ' ')\" = 42 ]" "a battery save with run-ahead: written from the frame the game is on (\$(grep -c 'battery save -> ' $T/root/logs/boot.log) write(s)), \$42 in it"
# b3. an MSU-1 game from a .msu1 pack: run-ahead off for it at once, said once (going back in a zip reads it from its start)
T=$WORK/t46bpack2
expect "grep -q 'run-ahead: off for this game (its MSU-1 files are in a .msu1 pack)' $T/root/logs/boot.log && ! grep -q 'run-ahead ready' $T/root/logs/boot.log" "MSU-1 from a .msu1 pack: run-ahead off for the game"
# c. a game too slow for it (the host's budget set to nothing): off after 120 frames, said once; the game goes on (B
#    held from flip 200 is answered as without run-ahead: as the run without it answered B held from 100, 100 flips later)
T=$(newroot t46c)
python3 tests/make_test_rom.py "$T/root/roms/lag.sfc" lag >/dev/null
printf 'run_ahead=1\n' >>"$T/root/snes9x-ps5.ini"
rc=$(SNES9X_HOST_AHEAD_BUDGET_MS=0 run "$T" "0:0;200:$CROSS;230:0;260:$L3R3;262:0;272:$UP;274:0;280:$CROSS;282:0" "$(seq -s, 196 210)" "$T/root/roms/lag.sfc")
gc=$(firstgreen "$T" 196)
expect "[ $rc = 0 ] && [ \$(grep -c 'run-ahead: off for this game (too slow: ' $T/root/logs/boot.log) = 1 ]" "too slow: run-ahead off for the game, logged once with the time a frame took"
expect "[ \"$gc\" != none ] && [ \$(( $gc - 100 )) = \"$g0\" ]" "... and from then on B is answered as without run-ahead (green from flip $gc)"
# d. a state that doesn't come back exactly: off at once, the game as without run-ahead; the message in Portuguese,
#    shown in plain letters (Snes9x's on-screen font has no accents)
T=$(newroot t46d)
python3 tests/make_test_rom.py "$T/root/roms/lag.sfc" lag >/dev/null
printf 'run_ahead=3\nlanguage=2\n' >>"$T/root/snes9x-ps5.ini"
rc=$(SNES9X_HOST_AHEAD_INEXACT=1 run "$T" "$PADA" "$DUMPS" "$T/root/roms/lag.sfc")
expect "[ $rc = 0 ] && grep -q 'run-ahead: off for this game (its state does not come back exactly)' $T/root/logs/boot.log && ! grep -q 'run-ahead ready' $T/root/logs/boot.log" "a state that doesn't come back exactly: run-ahead off for the game"
expect "[ \"\$(firstgreen $T)\" = \"$g0\" ] && samepic $T/dump/flip00062.ppm $T0/dump/flip00062.ppm && samepic $T/dump/flip00122.ppm $T0/dump/flip00122.ppm" "... the game runs as without it (the same pictures)"
expect "grep -q '\[osd\] Run-ahead: desligado neste jogo (o estado dele não volta exatamente) (shown as: Run-ahead: desligado neste jogo (o estado dele nao volta exatamente))' $T/root/logs/boot.log" "... the message in Portuguese, its accents shown as plain letters on the picture"
# e. the setting's row: Settings (Triangle), Down to Run-ahead (after Super FX clock), Right twice: 2 frames, saved;
#    then Left three times: round to 4
T=$(newroot t46e)
python3 tests/make_test_rom.py "$T/root/roms/lag.sfc" lag >/dev/null
PAD=$(net_pad <<STEPS
frame 40
press TRIANGLE
press DOWN 9
press RIGHT 2
press CIRCLE
wait 8
press OPTIONS
wait 8
press CROSS
STEPS
)
rc=$(run "$T" "$PAD" "")
expect "[ $rc = 0 ] && grep -q '^run_ahead=2$' $T/root/snes9x-ps5.ini" "Settings, Run-ahead, Right twice: run_ahead=2 saved"
PAD=$(net_pad <<STEPS
frame 40
press TRIANGLE
press DOWN 9
press LEFT 3
press CIRCLE
wait 8
press OPTIONS
wait 8
press CROSS
STEPS
)
rc=$(run "$T" "$PAD" "")
expect "[ $rc = 0 ] && grep -q '^run_ahead=4$' $T/root/snes9x-ps5.ini" "... Left three times from 2: round to 4 frames"
# g. rewind (rewind=1): L2 + Triangle held from flip 121 to 150 goes back a frame per flip (the picture at 150 is the one
#    at 90); let go, the game goes on from there (160 is 100's); not heard while going back
T=$(newroot t46g)
python3 tests/make_test_rom.py "$T/root/roms/lag.sfc" lag >/dev/null
printf 'rewind=1\n' >>"$T/root/snes9x-ps5.ini"
TRI=1000
rc=$(SNES9X_HOST_MIX_DUMP=$T/mix.raw run "$T" "0:0;121:$(printf %x $((0x$L2 | 0x$TRI)));151:0;220:$L3R3;222:0;232:$UP;234:0;240:$CROSS;242:0" "$(seq -s, 80 100),120,150,160" "$T/root/roms/lag.sfc")
back=none
for f in $(seq 80 100); do samepic "$T/dump/flip00150.ppm" "$T/dump/flip$(printf %05d $f).ppm" && back=$f; done
fwd=none
for f in $(seq 80 100); do samepic "$T/dump/flip00160.ppm" "$T/dump/flip$(printf %05d $f).ppm" && fwd=$f; done
expect "[ $rc = 0 ] && grep -q 'rewind on: state [0-9]* bytes' $T/root/logs/boot.log" "rewind=1: the game's state kept from the first frame"
expect "[ \"$back\" != none ] && [ \$(( 120 - $back )) -ge 28 ] && [ \$(( 120 - $back )) -le 31 ]" "30 flips with Rewind held went back 30 frames (the picture at 150 is the one at $back)"
expect "[ \"$fwd\" != none ] && [ \$(( $fwd - $back )) = 10 ]" "... let go, the game goes on from there (the picture at 160 is the one at $fwd)"
expect "! samepic $T/dump/flip00150.ppm $T/dump/flip00120.ppm" "... and the picture did change"
expect "! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "no sanitizer reports"
# f. 4:3 integer height (aspect=4): 4x the lines (896), 4:3 of them wide (1194 at x 363)
T=$(newroot t46f)
python3 tests/make_test_rom.py "$T/root/roms/test.sfc" ntsc >/dev/null
printf 'aspect=4\n' >>"$T/root/snes9x-ps5.ini"
rc=$(run "$T" "0:0;60:$L3R3;62:0;72:$UP;74:0;80:$CROSS;82:0" "50" "$T/root/roms/test.sfc")
expect "[ $rc = 0 ] && grep -q '\[video\] picture 256x224, 4:3 integer height[^>]*-> 363,92 1194x896' $T/root/logs/boot.log" "4:3 integer height: the picture at 363,92, 1194x896"
expect "$CHECK $T/dump/flip00050.ppm 361 540 0 0 0 >/dev/null && $CHECK $T/dump/flip00050.ppm 365 540 255 0 0 >/dev/null && $CHECK $T/dump/flip00050.ppm 1554 540 255 0 0 >/dev/null && $CHECK $T/dump/flip00050.ppm 1558 540 0 0 0 >/dev/null" "... black left of x 363 and from x 1557, the picture between"
expect "$CHECK $T/dump/flip00050.ppm 960 90 0 0 0 >/dev/null && $CHECK $T/dump/flip00050.ppm 960 94 255 0 0 >/dev/null && $CHECK $T/dump/flip00050.ppm 960 986 255 0 0 >/dev/null && $CHECK $T/dump/flip00050.ppm 960 989 0 0 0 >/dev/null" "... black above y 92 and from y 988, the picture between"

echo "== 47. the rest of 2.13: HD Mode 7 (each Mode 7 pixel 2 x 2 points of the plane; the 1x picture is every other point; the other layers and games as they were), CPU overclock (extra lines for the CPU only: its time per frame, the sound the same; the host's during netplay: group 45), Fast forward off by default (snes9xPS5#5: Hold R2 or Toggle R2 in Settings), upstream's bps checks and two more, a header's bogus battery RAM size, the rows"
# pictures as Snes9x drew them (SNES9X_HOST_SNES_DUMP), point by point: the HD picture's point (2x, 2y) against the 1x
# picture's pixel (x, y); "detail": the other three points of a pixel not all the same as the first
hdcmp() { python3 - "$@" <<'PY'
import sys
def load(p):
    d = open(p, 'rb').read(); parts = d.split(b'\n', 3); w, h = map(int, parts[1].split()); return w, h, parts[3]
w1, h1, a = load(sys.argv[1]); w2, h2, b = load(sys.argv[2])
if (w2, h2) != (2 * w1, 2 * h1):
    print('size %dx%d %dx%d' % (w1, h1, w2, h2)); sys.exit(0)
bad = 0; detail = {}
for y in range(h1):
    for x in range(w1):
        p = a[(y * w1 + x) * 3:(y * w1 + x) * 3 + 3]
        q = [b[((2 * y + j) * w2 + 2 * x + i) * 3:((2 * y + j) * w2 + 2 * x + i) * 3 + 3] for j in (0, 1) for i in (0, 1)]
        bad += q[0] != p
        if any(k != q[0] for k in q[1:]):
            detail[y] = detail.get(y, 0) + 1
ys = sorted(detail)
print('ok %d %d %s %s %d' % (bad, sum(detail.values()), ys[0] if ys else -1, ys[-1] if ys else -1, len(ys)))
PY
}
# a. a game all in Mode 7 (turned and seen smaller: neighbouring pixels skip texels), HD Mode 7 off and on
for hd in 0 1; do
	T=$(newroot t47a$hd)
	python3 tests/make_test_rom.py "$T/root/roms/m7.sfc" mode7 >/dev/null
	printf 'hd_mode7=%d\n' $hd >>"$T/root/snes9x-ps5.ini"
	mkdir -p "$T/snes"
	rc=$(SNES9X_HOST_SNES_DUMP=$T/snes,300,2 run "$T" "0:0;$(QUITAT 330)" "310" "$T/root/roms/m7.sfc")
	expect "[ $rc = 0 ] && [ -f $T/snes/snes00300.ppm ] && ! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "Mode 7, hd_mode7=$hd: runs, no sanitizer reports"
done
A0=$WORK/t47a0; A1=$WORK/t47a1
r=$(hdcmp $A0/snes/snes00300.ppm $A1/snes/snes00300.ppm)
expect "[ \"\$(head -c 15 $A0/snes/snes00300.ppm | sed -n 2p)\" = '256 224' ] && [ \"\$(head -c 15 $A1/snes/snes00300.ppm | sed -n 2p)\" = '512 448' ]" "HD Mode 7: the picture is 512 x 448 (256 x 224 without)"
expect "[ \"\$(echo $r | cut -d' ' -f1,2)\" = 'ok 0' ] && [ \$(echo $r | cut -d' ' -f3) -gt 20000 ] && [ \"\$(echo $r | cut -d' ' -f4,5,6)\" = '0 223 224' ]" "... every 1x pixel is its first point, and the other points show more of the plane ($r)"
# the picture's left and right edges on the screen's middle row
pic_edges() { python3 -c "
import sys
d = open(sys.argv[1], 'rb').read().split(b'\n', 3); w = int(d[1].split()[0]); p = d[3]
xs = [x for x in range(w) if p[(540 * w + x) * 3:(540 * w + x) * 3 + 3] != b'\0\0\0']
print(xs[0], xs[-1])" "$1" 2>/dev/null; }
expect "[ -n \"\$(pic_edges $A0/dump/flip00310.ppm)\" ] && [ \"\$(pic_edges $A0/dump/flip00310.ppm)\" = \"\$(pic_edges $A1/dump/flip00310.ppm)\" ]" "... on the screen where the 1x picture is ($(pic_edges $A1/dump/flip00310.ppm))"
# b. Mode 7 from line 40 to 139 only (HDMA): the frame starts in Mode 1, goes HD at line 40 (the lines above made 2 x 2)
for hd in 0 1; do
	T=$(newroot t47b$hd)
	python3 tests/make_test_rom.py "$T/root/roms/m7.sfc" mode7split >/dev/null
	printf 'hd_mode7=%d\n' $hd >>"$T/root/snes9x-ps5.ini"
	mkdir -p "$T/snes"
	rc=$(SNES9X_HOST_SNES_DUMP=$T/snes,300,1 run "$T" "0:0;$(QUITAT 330)" "" "$T/root/roms/m7.sfc")
	expect "[ $rc = 0 ] && ! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "Mode 7 for lines 40-139, hd_mode7=$hd: runs, no sanitizer reports"
done
r=$(hdcmp $WORK/t47b0/snes/snes00300.ppm $WORK/t47b1/snes/snes00300.ppm)
expect "[ \"\$(echo $r | cut -d' ' -f1,2)\" = 'ok 0' ] && [ \"\$(echo $r | cut -d' ' -f4,5,6)\" = '40 139 100' ]" "HD Mode 7 from the first Mode 7 line: the 1x picture's pixels everywhere, more of the plane on lines 40-139 only ($r)"
# c. a game without Mode 7: the same picture, the same size, with HD Mode 7 on
for hd in 0 1; do
	T=$(newroot t47c$hd)
	python3 tests/make_test_rom.py "$T/root/roms/lag.sfc" lag >/dev/null
	printf 'hd_mode7=%d\n' $hd >>"$T/root/snes9x-ps5.ini"
	mkdir -p "$T/snes"
	rc=$(SNES9X_HOST_SNES_DUMP=$T/snes,150,1 run "$T" "0:0;100:$CROSS;140:0;$(QUITAT 200)" "150" "$T/root/roms/lag.sfc")
done
expect "cmp -s $WORK/t47c0/snes/snes00150.ppm $WORK/t47c1/snes/snes00150.ppm && samepic $WORK/t47c0/dump/flip00150.ppm $WORK/t47c1/dump/flip00150.ppm" "HD Mode 7 on, a game without Mode 7: the same 256 x 224 picture"
# c2. HD Mode 7 while the frame changes under it (pseudo-hires, interlace, mosaic, Mode 5 interlaced, back to Mode 7),
#     with run-ahead (a state loaded every frame) and a quick save and load: no sanitizer reports either way
for hd in 0 1; do
	T=$(newroot t47m$hd)
	python3 tests/make_test_rom.py "$T/root/roms/m7.sfc" mode7mixed >/dev/null
	printf 'hd_mode7=%d\nrun_ahead=1\n' $hd >>"$T/root/snes9x-ps5.ini"
	mkdir -p "$T/snes"
	rc=$(SNES9X_HOST_SNES_DUMP=$T/snes,300,1 run "$T" "0:0;150:$(printf %x $((0x$L2 | 0x$UP)));152:0;170:$(printf %x $((0x$L2 | 0x$DOWN)));172:0;$(QUITAT 330)" "" "$T/root/roms/m7.sfc")
	expect "[ $rc = 0 ] && [ -f $T/root/states/m7.000 ] && grep -q '\[osd\] State loaded from slot 0' $T/root/logs/boot.log && [ -f $T/snes/snes00300.ppm ] && ! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "Mode 7 with pseudo-hires, interlace, mosaic and Mode 5 under it, hd_mode7=$hd, run-ahead, a quick save and load: no sanitizer reports"
done
expect "[ \"\$(head -c 15 $WORK/t47m1/snes/snes00300.ppm | sed -n 2p)\" = '512 448' ]" "... a 512 x 448 picture with HD Mode 7"
# d. CPU overclock: the counting ROM's loop count per frame (kept in its battery RAM) with +25%, +100% and +200% of the
#    frame's 262 lines added, against none
ocount() { python3 -c "import sys; d=open(sys.argv[1],'rb').read(); print(int.from_bytes(d[:2],'little'))" "$1" 2>/dev/null; }
for oc in 0 25 100 200; do
	T=$(newroot t47d$oc)
	python3 tests/make_test_rom.py "$T/root/roms/count.sfc" count >/dev/null
	printf 'cpu_overclock=%d\n' $oc >>"$T/root/snes9x-ps5.ini"
	rc=$(run "$T" "0:0;$(QUITAT 200)" "" "$T/root/roms/count.sfc")
	expect "[ $rc = 0 ] && [ -s $T/root/saves/count.srm ] && ! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "cpu_overclock=$oc: runs, its count in the battery save"
done
c0=$(ocount $WORK/t47d0/root/saves/count.srm); c25=$(ocount $WORK/t47d25/root/saves/count.srm)
c100=$(ocount $WORK/t47d100/root/saves/count.srm); c200=$(ocount $WORK/t47d200/root/saves/count.srm)
ratio() { python3 -c "import sys; r=int(sys.argv[2])/max(1,int(sys.argv[1])); sys.exit(0 if abs(r-float(sys.argv[3]))<0.02*float(sys.argv[3]) else 1)" "$@"; }
expect "ratio ${c0:-0} ${c25:-0} 1.248 && ratio ${c0:-0} ${c100:-0} 2 && ratio ${c0:-0} ${c200:-0} 3" "the CPU's time per frame: x1.25 with +25%, x2 with +100%, x3 with +200% (counts $c0, $c25, $c100, $c200)"
expect "grep -q '\[emu\] CPU overclock: 262 extra lines a frame' $WORK/t47d100/root/logs/boot.log && ! grep -q 'CPU overclock' $WORK/t47d0/root/logs/boot.log" "... logged when it applies (+100%: 262 lines); nothing without it"
# e. the sound: an MSU-1 game mixes the same samples with +100% as without (no sound in the extra lines)
for oc in 0 100; do
	T=$(newroot t47e$oc)
	mkdir -p "$T/root/roms/Sub"
	python3 tests/make_test_rom.py "$T/root/roms/Sub/Msu Test.sfc" msu >/dev/null
	: >"$T/root/roms/Sub/Msu Test.msu"
	msu_pcm "$T/root/roms/Sub/Msu Test-1.pcm"
	printf 'cpu_overclock=%d\n' $oc >>"$T/root/snes9x-ps5.ini"
	SNES9X_HOST_MIX_DUMP=$T/mix.raw run "$T" "0:0;$(QUITAT 300)" "" "$T/root/roms/Sub/Msu Test.sfc" >/dev/null
done
expect "[ -s $WORK/t47e0/mix.raw ] && cmp -s $WORK/t47e0/mix.raw $WORK/t47e100/mix.raw" "CPU overclock: an MSU-1 game's sound is the same sample for sample with +100% ($(stat -c %s $WORK/t47e0/mix.raw 2>/dev/null) bytes)"
# f. Fast forward (snes9xPS5#5): off by default: R2 held from flip 100 to 140 changes nothing (the lag ROM counts its
#    frames in the picture); Hold R2: the game runs ahead while it is held; Toggle R2: a tap turns it on, another off
R2=200; TRI=1000
FFPAD="0:0;100:$R2;140:0;$(QUITAT 200)"
for ff in base 0 1; do
	T=$(newroot t47f$ff)
	python3 tests/make_test_rom.py "$T/root/roms/lag.sfc" lag >/dev/null
	[ $ff != base ] && printf 'fast_forward=%d\n' $ff >>"$T/root/snes9x-ps5.ini"
	rc=$(run "$T" "$([ $ff = base ] && echo "0:0;$(QUITAT 200)" || echo "$FFPAD")" "150" "$T/root/roms/lag.sfc")
done
expect "samepic $WORK/t47fbase/dump/flip00150.ppm $WORK/t47f0/dump/flip00150.ppm && grep -q '^fast_forward=0$' $WORK/t47f0/root/snes9x-ps5.ini" "Fast forward off: R2 held doesn't speed the game up (the picture at flip 150 is the one without R2)"
expect "! samepic $WORK/t47fbase/dump/flip00150.ppm $WORK/t47f1/dump/flip00150.ppm" "Hold R2: R2 held does (the picture at 150 is a later frame)"
T=$(newroot t47nodefault)
python3 tests/make_test_rom.py "$T/root/roms/lag.sfc" lag >/dev/null
rc=$(run "$T" "$FFPAD" "150" "$T/root/roms/lag.sfc")
expect "[ $rc = 0 ] && samepic $WORK/t47fbase/dump/flip00150.ppm $T/dump/flip00150.ppm && grep -q '^fast_forward=0$' $T/root/snes9x-ps5.ini" "no fast_forward line in the settings (an update from 2.12): off"
T=$(newroot t47t)
python3 tests/make_test_rom.py "$T/root/roms/lag.sfc" lag >/dev/null
printf 'fast_forward=2\n' >>"$T/root/snes9x-ps5.ini"
rc=$(run "$T" "0:0;100:$R2;103:0;130:$R2;133:0;$(QUITAT 200)" "150" "$T/root/roms/lag.sfc")
expect "[ $rc = 0 ] && grep -q '\[osd\] Fast forward: on' $T/root/logs/boot.log && grep -q '\[osd\] Fast forward: off' $T/root/logs/boot.log && ! samepic $WORK/t47fbase/dump/flip00150.ppm $T/dump/flip00150.ppm" "Toggle R2: a tap turns it on (the game runs ahead), another off; both said on the screen"
# ... R2 in a shortcut's chord doesn't: Rewind set to R2 + Triangle (shortcut_rewind=6), held from 100 to 110
T=$(newroot t47tc)
python3 tests/make_test_rom.py "$T/root/roms/lag.sfc" lag >/dev/null
printf 'fast_forward=2\nrewind=1\nshortcut_rewind=6\n' >>"$T/root/snes9x-ps5.ini"
rc=$(run "$T" "0:0;100:$(printf %x $((0x$R2 | 0x$TRI)));110:0;$(QUITAT 200)" "" "$T/root/roms/lag.sfc")
expect "[ $rc = 0 ] && ! grep -q 'Fast forward: on' $T/root/logs/boot.log" "Toggle R2: R2 + Triangle held as the Rewind shortcut doesn't turn it on"
# g. the rows: Settings (Triangle), Down 11 to Fast forward (after Rewind), Right twice: Toggle R2; Down, Right: HD Mode 7
#    on; Down, Left: CPU overclock from Off round to +200%; all saved
T=$(newroot t47g)
python3 tests/make_test_rom.py "$T/root/roms/lag.sfc" lag >/dev/null
PAD=$(net_pad <<STEPS
frame 40
press TRIANGLE
press DOWN 11
press RIGHT 2
press DOWN
press RIGHT
press DOWN
press LEFT
press CIRCLE
wait 8
press OPTIONS
wait 8
press CROSS
STEPS
)
rc=$(run "$T" "$PAD" "")
expect "[ $rc = 0 ] && grep -q '^fast_forward=2$' $T/root/snes9x-ps5.ini && grep -q '^hd_mode7=1$' $T/root/snes9x-ps5.ini && grep -q '^cpu_overclock=200$' $T/root/snes9x-ps5.ini" "Settings: Fast forward Toggle R2, HD Mode 7 on, CPU overclock +200% (Left from Off), saved"
# h. upstream's bps checks (e466fef5) and the two holes left in them: a patch whose last length runs on into its CRCs
#    (a TargetRead that would read past the patch) and one whose SourceCopy offset goes below 0 (4 GB past the ROM) are
#    refused, the game runs unpatched; a good patch still applies
for k in good targetread sourcecopy; do
	T=$(newroot t47h$k)
	python3 tests/make_test_rom.py "$T/root/roms/p.sfc" ntsc >/dev/null
	python3 tests/make_bad_bps.py "$T/root/roms/p.sfc" "$T/root/roms/p.bps" $k >/dev/null
	rc=$(run "$T" "0:0;$(QUITAT 100)" "90" "$T/root/roms/p.sfc")
	if [ $k = good ]; then
		expect "[ $rc = 0 ] && grep -q 'Using BPS patch .*p.bps!' $T/out.txt" "a good .bps: applied"
	else
		expect "[ $rc = 0 ] && grep -q 'Using BPS patch .*p.bps failed!' $T/out.txt && $CHECK $T/dump/flip00090.ppm 960 540 255 0 0 >/dev/null && ! grep -q 'runtime error\|AddressSanitizer' $T/out.txt" "a .bps with a bad $k: refused, the game runs, no sanitizer reports"
	fi
done
# i. a header saying 2^15 KiB of battery RAM (byte \$0F): kept to the 512 KiB buffer (the mask), the write to \$77:7FFF lands
#    in it; the save is the LoROM range's 448 KiB
T=$(newroot t47i)
python3 tests/make_test_rom.py "$T/root/roms/big.sfc" bigsram >/dev/null
rc=$(run "$T" "0:0;$(QUITAT 100)" "" "$T/root/roms/big.sfc")
expect "[ $rc = 0 ] && ! grep -q 'runtime error\|AddressSanitizer' $T/out.txt && [ \"\$(stat -c %s $T/root/saves/big.srm)\" = 458752 ] && [ \"\$(python3 -c \"print(open('$T/root/saves/big.srm','rb').read()[0x3FFFF])\")\" = 66 ]" "a bogus battery RAM size in the header: no write past the buffer, the byte where the mask puts it, a 448 KiB save"

echo
echo "passed $PASS, failed $FAIL  (work dir $WORK)"
[ $FAIL = 0 ]
