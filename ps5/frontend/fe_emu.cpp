// Snes9x PS5 frontend: the Snes9x core and its port callbacks.
//
// Frame pacing:
//   - 60 Hz (NTSC) games: Present waits for the flip, so the console's vsync paces the emulation, and
//     Snes9x's dynamic rate control stretches the sound by up to 0.5% to keep the audio ring half full
//     (the SNES runs at 60.10 Hz, the TV at 60.00 Hz).
//   - 50 Hz (PAL) games: the audio clock paces instead (wait while the ring is more than half full), and
//     the flips don't wait (each frame still waits, before writing, for the buffer it last flipped).
//   - In any case, if the ring gets 3/4 full (vsync not blocking for some reason), wait on audio.
//   - Fast forward (2.13: R2 held or R2 as a toggle, when Settings, Fast forward says so; off by default):
//     no waiting, sound off, 1 frame in 4 drawn.
//
// SPDX-License-Identifier: MIT

#include "fe_emu.h"

#include "fe_7z.h"
#include "fe_border.h"
#include "fe_games.h"
#include "fe_i18n.h"
#include "fe_netplay.h"
#include "fe_ra.h"
#include "fe_cheatlookup.h"
#include "fe_settings.h"
#include "fe_shortcuts.h"
#include "fe_text.h"

#include "OrbisPaths.h"
#include "ProsperoAudio.h"
#include "ProsperoCrash.h"
#include "ProsperoInput.h"
#include "ProsperoSce.h"
#include "ProsperoVideo.h"

#include "netfs.h"
#include "snes9x.h"
#include "apu/apu.h"
#include "cheats.h"
#include "conffile.h"
#include "controls.h"
#include "display.h"
#include "fscompat.h"
#include "gfx.h"
#include "memmap.h"
#include "msu1.h"
#include "ppu.h"
#include "snapshot.h"

#include <arpa/inet.h>
#include <dirent.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <algorithm>
#include <fcntl.h>
#include <sys/stat.h>
#include <zlib.h>

#include <cstdarg>
#include <deque>
#include <cstdlib>
#include <fstream>
#include <map>
#include <new>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <unistd.h>
#include <vector>

extern size_t partial_frames; // msu1.cpp: the MSU-1 audio's sample-rate remainder (not in Snes9x's snapshot)

namespace
{
// SNES button ids for S9xMapButton/S9xReportButton: (player << 4) | button
enum SnesBtn
{
	B_A,
	B_B,
	B_X,
	B_Y,
	B_L,
	B_R,
	B_START,
	B_SELECT,
	B_UP,
	B_DOWN,
	B_LEFT,
	B_RIGHT,
	B_COUNT
};
const char* const kBtnNames[B_COUNT] = {"A", "B", "X", "Y", "L", "R", "Start", "Select", "Up", "Down", "Left", "Right"};

// PS5 -> SNES, by position: Cross (bottom) = B, Circle (right) = A, Square (left) = Y, Triangle (top) = X.
const uint32_t kPadFor[B_COUNT] = {
	SCE_PAD_BUTTON_CIRCLE, SCE_PAD_BUTTON_CROSS, SCE_PAD_BUTTON_TRIANGLE, SCE_PAD_BUTTON_SQUARE,
	SCE_PAD_BUTTON_L1, SCE_PAD_BUTTON_R1, SCE_PAD_BUTTON_OPTIONS, SCE_PAD_BUTTON_TOUCH_PAD,
	SCE_PAD_BUTTON_UP, SCE_PAD_BUTTON_DOWN, SCE_PAD_BUTTON_LEFT, SCE_PAD_BUTTON_RIGHT};

uint32_t MakeId(int player, int btn)
{
	return uint32_t(((player + 1) << 4) | btn);
}

// A file as it was when looked at: path, size and time, to tell whether someone has changed it since. size -1: not there.
struct FileStamp
{
	std::string path;
	long long size = -1;
	long long mtime = 0;
	bool operator==(const FileStamp& o) const { return path == o.path && size == o.size && mtime == o.mtime; }
	bool operator!=(const FileStamp& o) const { return !(*this == o); }
};

FileStamp StampOf(const std::string& path)
{
	FileStamp s;
	s.path = path;
	struct stat st = {};
	if (stat(path.c_str(), &st) == 0 && S_ISREG(st.st_mode))
	{
		s.size = st.st_size;
		s.mtime = st.st_mtime;
	}
	return s;
}

struct State
{
	bool core_ok = false;
	bool loaded = false;
	std::string rom_path;
	bool multitap = false;
	bool fast_forward = false;
	bool ff_on = false;    // 2.13 (snes9xPS5#5): Fast forward "Toggle R2": turned on by R2
	bool r2_alone = false; // ... R2 is down and no other button has been pressed with it (a chord with R2 doesn't toggle)
	int conf_overclock = 0; // 2.13: snes9x.conf's Hack::OverclockMode as read (it changes nothing here: modes 1-3 are cycle
	                        // settings only Snes9x's Windows port applies, 4 adds no lines without a count): kept, and
	                        // in the netplay identity, while Settings, CPU overclock is Off
	bool quit = false;
	uint32_t frame = 0;
	uint32_t prev_p1 = 0;
	// After the game starts or the pause menu closes, player 1's pad reaches the game only once the buttons that
	// did it (Cross, Circle, L3 + R3) are let go: Resume with Cross must not press B in the game.
	bool wait_release = true;
	std::string cheat_status = "No cheat file checked"; // in English (the log); the cheat menu shows it translated
	const char* cheat_status_fmt = "No cheat file checked"; // ...from this English format,
	std::string cheat_status_file; // its file (%s)
	int cheat_status_count = 0;    // and its count (%d)
	// The file the cheats in the game came from (or were last saved to) as it was then, and a different state of it
	// seen once: reloaded when the next look finds it unchanged, so a file that is still being copied is left alone.
	FileStamp cheat_file, cheat_seen;
	std::vector<int16_t> mix;
	// last frame, for the pause menu
	std::vector<uint16_t> last;
	int last_w = 0, last_h = 0;
	// 2.11: what snes9x.conf asked for the two settings RetroAchievements forbids changing in hardcore (rc_libretro.c's
	// list for Snes9x: the region forced to PAL, the graphic windows off): ignored while hardcore applies
	bool conf_force_pal = false, conf_no_windows = false;
	bool pal_forced = false; // snes9x.conf's PAL was applied to the game running (it can't become a hardcore session)
	// 2.11 review: the ROM's bytes after a soft patch (S9xRomPatched), hashed for RetroAchievements; empty: no patch
	std::vector<uint8_t> patched;
};
State g;

// ---- 2.12: netplay (fe_netplay.h) ----------------------------------------------------------------------------
struct NetState
{
	bool armed = false;  // a session: hosting or joined
	bool host = false;
	bool replay = false; // a frame being run again: no picture, no sound
	int local = 1;       // this console's players
	uint32 state_size = 0;
	std::vector<uint8_t> offline; // a console that joined: its game as it was before the session, put back after
	bool restore_failed = false;  // ... and that failed: no battery save is written until the game is opened again
	bool screenshots = true;      // Settings.SnapshotScreenshots before the session (a state's picture isn't the game)
	bool cheats = false;          // Cheat.enabled before (the cheats are off during a session)
	uint32 superfx = 100;         // Settings.SuperFXClockMultiplier before (the host's applies during a session)
	int overclock = 0, overclock_lines = 0; // 2.13: Settings.OverclockMode and OverclockExtraScanlines before (the host's too)
	std::string error, error_arg; // why the last session stopped or couldn't start (English, as fe_netplay.h says)
	uint32_t event = 0;           // the session's last event shown
	netplay::Phase phase = netplay::Phase::Off;
	double wait_since = 0;        // nothing has run since (the last picture is shown again)
	bool wait_logged = false;     // this wait's reason is in boot.log (once per wait, when its box goes up)
	uint64_t waits = 0;           // frames shown again (a pad late, someone paused, the state on its way)
};
NetState g_net;

// ---- 2.13: run-ahead (RunAhead) ---------------------------------------------------------------------------------
struct Ahead
{
	bool hide = false;    // the frame running isn't shown (S9xDeinitUpdate)
	bool mute = false;    // ... nor heard: its samples are taken out of the buffers after it (S9xSyncSpeed, S9xSetSamplesEnd)
	uint32 size = 0;      // this game's state size, once its state was found to come back exactly (0: not checked yet)
	bool off = false;     // off for this game: its state doesn't come back exactly, or the frames take too long
	netplay::State state; // kept from frame to frame: no allocation per frame
	double cost = 0;      // the time the frames of the window took with run-ahead (seconds), added up
	double presenting = 0; // time spent drawing and showing frames (S9xDeinitUpdate: the shader, the wait for the screen)
	int over = 0;          // frames in a row far over the budget (a game made very slow: off at once)
	uint32_t slow_frames = 0; // of the last kAheadWindow frames, those over the budget
	uint32_t window = 0;      // frames in the window so far
	int frames = 0;       // the setting those frames ran with
};
Ahead g_ahead;

// ---- 2.13: rewind (RewindPush, RewindStep) ------------------------------------------------------------------------
struct Rewind
{
	netplay::State cur;                    // the game's state before the last frame that ran, whole
	std::deque<std::vector<uint8_t>> back; // each: the state before the one after it, as the bytes that differ (packed)
	size_t bytes = 0;                      // back's total
	uint32 size = 0;                       // this game's state size (0: not set up yet)
	bool active = false;                   // this frame goes back: not heard (S9xSyncSpeed)
	bool was_rewinding = false;            // the frame before went back (RetroAchievements starts over when it ends)
	bool told = false;                     // the chord pressed on a game rewind is off for: said once
	bool failed = false;                   // the state couldn't be kept (out of memory...): off for this game
	const char* failed_why = nullptr;      // ... and the message that says why (shown again with the chord)
	netplay::State next;                   // the state being kept, and the packing's room (no allocation per frame)
	std::vector<uint8_t> packed;
};
Rewind g_rewind;

// A checksum of a Snes9x state's game bytes: the snapshot's "#!s9xsnp:NNNN" line, then its blocks ("XXX:nnnnnn:" and
// the data; a size over 999999 is packed into the digits' bytes: snapshot.cpp, FreezeBlock), without the screenshot
// and a movie's data, which aren't the game.
uint32_t StateHash(const netplay::State& s)
{
	uLong crc = crc32(0L, Z_NULL, 0);
	size_t pos = 0;
	while (pos < s.size() && pos < 32 && s[pos] != '\n')
		pos++;
	pos = std::min(s.size(), pos + 1);
	crc = crc32(crc, s.data(), uInt(pos));
	while (pos + 11 <= s.size())
	{
		const uint8_t* b = s.data() + pos;
		if (b[3] != ':' || b[10] != ':')
			break;
		size_t size = 0;
		if (b[4] == '-' && b[5] == '-')
			size = size_t(b[6]) << 24 | size_t(b[7]) << 16 | size_t(b[8]) << 8 | b[9];
		else
		{
			bool digits = true;
			for (int i = 4; i < 10; i++)
			{
				digits = digits && b[i] >= '0' && b[i] <= '9';
				size = size * 10 + size_t(b[i] - '0');
			}
			if (!digits)
				break;
		}
		if (pos + 11 + size > s.size())
			break;
		if (memcmp(b, "SHO", 3) != 0 && memcmp(b, "MID", 3) != 0)
			crc = crc32(crc, b, uInt(11 + size));
		pos += 11 + size;
	}
	if (pos < s.size())
		crc = crc32(crc, s.data() + pos, uInt(s.size() - pos));
	return uint32_t(crc);
}

bool IsPal()
{
	return Memory.ROMFramesPerSecond == 50;
}

void SetControllers(bool multitap)
{
	S9xSetController(0, CTL_JOYPAD, 0, 0, 0, 0);
	if (multitap)
		S9xSetController(1, CTL_MP5, 1, 2, 3, -1);
	else
		S9xSetController(1, CTL_JOYPAD, 1, 0, 0, 0);
	S9xVerifyControllers();
	g.multitap = multitap;
	OrbisLog("[emu] port 2: %s", multitap ? "multitap (3-4 players)" : "joypad");
}

void MapButtons()
{
	S9xUnmapAllControls();
	char cmd[64];
	for (int p = 0; p < ps5input::kMaxPads; p++)
		for (int b = 0; b < B_COUNT; b++)
		{
			snprintf(cmd, sizeof(cmd), "Joypad%d %s", p + 1, kBtnNames[b]);
			S9xMapButton(MakeId(p, b), S9xGetCommandT(cmd), false);
		}
}

double Now()
{
	timespec ts = {};
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return ts.tv_sec + ts.tv_nsec / 1e9;
}

void WaitAudioBelow(int frames)
{
	// at most ~100 ms, so a stalled audio thread can't freeze the game
	for (int i = 0; i < 100 && ps5audio::Queued() > frames; i++)
		usleep(1000);
}

// part (written by the caller) holds the whole new file: check its size, flush it to the disk, then rename it over
// path. On any failure part is removed and path keeps its old content. expect: the exact size, or 0 for "not empty".
bool CommitPart(const std::string& part, const std::string& path, size_t expect)
{
	const int fd = open(part.c_str(), O_RDONLY);
	if (fd < 0)
		return false;
	struct stat st = {};
	bool ok = fstat(fd, &st) == 0 && (expect ? size_t(st.st_size) == expect : st.st_size > 0);
	ok = fsync(fd) == 0 && ok;
	ok = close(fd) == 0 && ok;
	if (!ok || rename(part.c_str(), path.c_str()) != 0)
	{
		unlink(part.c_str());
		return false;
	}
	return true;
}

// The size Memory.SaveSRAM writes for the cartridge's battery RAM (memmap.cpp's own formula); 0 when none.
size_t SramFileSize()
{
	if ((Settings.SuperFX && Memory.ROMType < 0x15) || (Settings.SA1 && Memory.ROMType == 0x34))
		return 0;
	size_t size = Memory.SRAMSize ? size_t(1 << (Memory.SRAMSize + 3)) * 128 : 0;
	if (Memory.LoROM)
		size = size < 0x70000 ? size : 0x70000;
	else if (Memory.HiROM)
		size = size < 0x40000 ? size : 0x40000;
	return size;
}


struct RetroCheat
{
	std::string name, code;
	bool enabled = false;
};

std::string TrimField(std::string s)
{
	const size_t first = s.find_first_not_of(" \t\r\n");
	if (first == std::string::npos) return "";
	const size_t last = s.find_last_not_of(" \t\r\n");
	s = s.substr(first, last - first + 1);
	if (s.size() >= 2 && s.front() == '"' && s.back() == '"')
		s = s.substr(1, s.size() - 2);
	return s;
}

// RetroArch .cht and Snes9x .cht have the same extension, not the same syntax.
// Detect RetroArch assignments before the native Snes9x parser, without network dependencies.
bool LoadRetroArchCheats(const std::string& file)
{
	std::ifstream in(file);
	if (!in) return false;
	std::map<int, RetroCheat> cheats;
	std::string line;
	bool recognized = false;
	while (std::getline(in, line))
	{
		if (line.size() > 32768) continue;
		const size_t eq = line.find('=');
		if (eq == std::string::npos) continue;
		const std::string key = TrimField(line.substr(0, eq));
		const std::string val = TrimField(line.substr(eq + 1));
		if (key.size() < 8 || key.compare(0, 5, "cheat") != 0) continue;
		char* end = nullptr;
		const long idx = strtol(key.c_str() + 5, &end, 10);
		if (end == key.c_str() + 5 || idx < 0 || idx >= 4096 || !end || *end != '_')
			continue;
		const std::string field = end + 1;
		RetroCheat& c = cheats[int(idx)];
		if (field == "code") { c.code = val; recognized = true; }
		else if (field == "desc") c.name = val;
		else if (field == "enable") c.enabled = (val == "true" || val == "1");
	}
	if (!recognized) return false;
	int added = 0;
	for (const auto& item : cheats)
	{
		if (item.second.code.empty() || added >= 1024) continue;
		const std::string& code = item.second.code;
		std::string name = item.second.name.empty() ? ("Cheat " + std::to_string(item.first + 1)) : item.second.name;
		// Snes9x stores names on a single BML line.
		for (char& ch : name) if (ch == '\r' || ch == '\n') ch = ' ';
		const int group = S9xAddCheatGroup(name, code);
		if (group < 0) continue; // unsupported/invalid codes are not selectable
		if (item.second.enabled) S9xEnableCheatGroup(uint32(group));
		++added;
	}
	OrbisLog("[cheats] imported %d RetroArch cheat groups from %s", added, file.c_str());
	return added > 0;
}

// Use the ROM *file* name, not the internal name exposed by a zipped ROM.
// S9xGetFilename derives its name from Memory.ROMFilename which can differ.
std::string CheatPathForRom()
{
    return OrbisDir("cheats") + "/" + S9xBasenameNoExt(g.rom_path) + ".cht";
}
std::string OfficialCheatTitle()
{
    if (g.rom_path.empty()) return "";
    std::string official = fe::gamedb::ByCrc(Memory.ROMCRC32);
    const std::string base = S9xBasenameNoExt(g.rom_path);
    if (official.empty()) official = fe::gamedb::Exact(base);
    if (official.empty()) official = fe::gamedb::Loose(base);
    if (official.empty()) official = fe::gamedb::Fuzzy(base);
    return official;
}
// Users often copy EarthBound (USA).cht with EarthBound.sfc, or copy
// the unpacked RetroArch library with filenames nested one level below.
// Only match .cht files with the same ROM title; don't load other games.
std::string FindManualCheatFile()
{
    if (g.rom_path.empty()) return "";
    const std::string direct = CheatPathForRom();
    if (OrbisIsFile(direct)) return direct;
    std::vector<std::string> choices;
    const std::string root = OrbisDir("cheats");
    const char* const subdirs[] = {"", "database", "Nintendo - Super Nintendo Entertainment System"};
    std::vector<std::string> dirs;
    for (const char* sub : subdirs)
        dirs.push_back(*sub ? root + "/" + sub : root);
    const size_t slash = g.rom_path.find_last_of("/");
    if (slash!=std::string::npos) dirs.push_back(g.rom_path.substr(0,slash));
    for (const std::string& dir : dirs)
    {
        DIR* d = opendir(dir.c_str());
        if (!d) continue;
        while (dirent* e = readdir(d))
        {
            const std::string filename=e->d_name;
            if (!fe::cheatlookup::EndsWithCht(filename)) continue;
            const std::string full = dir + "/" + filename;
            struct stat st = {};
            if (lstat(full.c_str(), &st)==0 && S_ISREG(st.st_mode) && st.st_size>0)
                choices.push_back(full);
        }
        closedir(d);
    }
    return fe::cheatlookup::Best(choices, S9xBasenameNoExt(g.rom_path), OfficialCheatTitle());
}
bool ImportCheatsFromFile(const std::string& path)
{
    g.cheat_file = StampOf(path); // before the read: a change made while it runs is seen by the next look
    g.cheat_seen = FileStamp();
    std::ifstream in(path, std::ios::binary);
    if (!in)
    {
        g.cheat_status = g.cheat_status_fmt = "Unable to open cheat file";
        return false;
    }
    std::string head(4096, '\0');
    in.read(&head[0], head.size());
    head.resize(size_t(in.gcount()));
    // A RetroArch file can have codes anywhere in its first 4KB.
    // Never feed that file to the Snes9x *binary* fallback parser: it
    // previously said success for invalid text while importing zero codes.
    const bool retro = head.find("cheats =")!=std::string::npos ||
                       head.find("cheat0_")!=std::string::npos ||
                       head.find("cheat1_")!=std::string::npos;
    const bool native = head.find("cheat\n")!=std::string::npos ||
                        head.rfind("cheat\r\n",0)==0;
    bool binary = false;
    if (!retro && !native && head.size()>=28)
    {
        binary = head.find('\0')!=std::string::npos;
        if (binary)
        {
            struct stat st = {};
            binary = stat(path.c_str(),&st)==0 && st.st_size%28==0;
        }
    }
    const int before=int(Cheat.group.size());
    bool parsed = false;
    if (retro) parsed = LoadRetroArchCheats(path);
    else if (native || binary) parsed = S9xLoadCheatFile(path);
    const int added=int(Cheat.group.size())-before;
    if (!parsed || added<=0)
    {
        g.cheat_status="Found " + S9xBasename(path) + " but no supported codes";
        g.cheat_status_fmt = "Found %s but no supported codes";
        g.cheat_status_file = S9xBasename(path);
        OrbisLog("[cheats] %s", g.cheat_status.c_str());
        return false;
    }
    g.cheat_status = "Loaded " + std::to_string(added) + " cheats from " + S9xBasename(path);
    g.cheat_status_fmt = "Loaded %d cheats from %s";
    g.cheat_status_file = S9xBasename(path);
    g.cheat_status_count = added;
    OrbisLog("[cheats] %s", g.cheat_status.c_str());
    return true;
}
bool LoadManualCheatsForRom()
{
    const std::string file = FindManualCheatFile();
    if (file.empty())
    {
        g.cheat_status = g.cheat_status_fmt = "No matching .cht file in /data/snes9x/cheats";
        return false;
    }
    return ImportCheatsFromFile(file);
}

// Puts the cheats of src in the game in place of the ones it runs. A file with no cheat Snes9x can use (half a copy, a
// file that was emptied) changes nothing: the cheats that run stay.
bool ReplaceCheatsFromFile(const std::string& src)
{
    struct Kept
    {
        std::string name, code;
        bool enabled;
    };
    std::vector<Kept> kept;
    for (const SCheatGroup& group : Cheat.group)
        kept.push_back({group.name, S9xCheatGroupToText(group), group.enabled != 0});
    S9xDeleteCheats(); // gives the game back the bytes the cheats had changed
    if (ImportCheatsFromFile(src))
        return true;
    for (const Kept& k : kept)
    {
        const int group = S9xAddCheatGroup(k.name, k.code);
        if (group >= 0 && k.enabled) S9xEnableCheatGroup(uint32(group));
    }
    return false;
}

// A cheat file changed on disk (a code added over FTP) replaces the cheats in the game, no restart needed. The disk is
// the truth: every toggle is saved at once, so only a toggle that could not be written is lost. True: the cheats
// were replaced. immediate: reload at the first look that sees a change (the cheat menu was just opened, a toggle is
// about to be saved); otherwise the file must look the same on two looks. search: look through the cheats folder for
// a file when <rom>.cht does not exist (a directory scan, for the menu only).
bool SyncCheatsFromFile(bool immediate, bool search = false)
{
    if (!g.loaded) return false;
    std::string src = CheatPathForRom(); // what a toggle writes, so it wins once it exists
    if (!OrbisIsFile(src)) src = search ? FindManualCheatFile() : g.cheat_file.path;
    const FileStamp now = StampOf(src);
    if (now == g.cheat_file)
    {
        g.cheat_seen = FileStamp();
        return false;
    }
    if (now.size <= 0) return false; // gone or empty: the cheats that run stay
    if (!immediate && now != g.cheat_seen)
    {
        g.cheat_seen = now;
        return false;
    }
    g.cheat_seen = FileStamp();
    const bool ok = ReplaceCheatsFromFile(src);
    if (ok)
        OrbisLog("[cheats] reloaded: %zu cheat groups from %s", Cheat.group.size(), S9xBasename(src).c_str());
    else
        OrbisLog("[cheats] %s has no usable cheat: the %zu that run stay", S9xBasename(src).c_str(), Cheat.group.size());
    return ok;
}

// 2.10: each step of a game's start, logged and put on the disk before it runs (with the debug logs on), and its stage
// marked for the crash report: a game that takes the app down while it starts says at which step.
void StartStep(const char* what)
{
	S9X_STAGE(Emu, what);
	if (OrbisLogEnabled())
	{
		OrbisLog("[emu] start: %s", what);
		OrbisLogSync();
	}
}

// 2.11: RetroAchievements' progress (hit counts...) with a save state, in <state>.ra beside it, as RetroAchievements
// recommends: a state loaded (outside hardcore) brings back the progress it was saved with, or starts it over.
void SaveRaProgress(const std::string& state)
{
	std::vector<uint8_t> data;
	const std::string file = state + ".ra";
	if (!ra::SaveProgress(&data))
	{
		unlink(file.c_str()); // an older one would be wrong for this state
		return;
	}
	const std::string part = file + ".part";
	FILE* f = fopen(part.c_str(), "wb");
	bool ok = f && fwrite(data.data(), 1, data.size(), f) == data.size();
	ok = f && fclose(f) == 0 && ok;
	if (!ok || rename(part.c_str(), file.c_str()) != 0)
		unlink(part.c_str());
}

void LoadRaProgress(const std::string& state)
{
	std::vector<uint8_t> data;
	if (FILE* f = fopen((state + ".ra").c_str(), "rb"))
	{
		uint8_t buf[65536];
		size_t n;
		while ((n = fread(buf, 1, sizeof(buf), f)) > 0 && data.size() < (16u << 20))
			data.insert(data.end(), buf, buf + n);
		fclose(f);
	}
	ra::LoadProgress(data.empty() ? nullptr : &data);
}

std::string StatePath(int slot)
{
	char ext[8];
	snprintf(ext, sizeof(ext), ".%03d", slot);
	return S9xGetFilename(ext, SNAPSHOT_DIR);
}

// ---- 2.12: netplay's hooks into Snes9x -----------------------------------------------------------------------
// A state for netplay: Snes9x's snapshot, then what the game's run depends on that the snapshot leaves out -- the
// MSU-1 audio's sample-rate remainder (msu1.cpp's partial_frames: without it a console that ran frames again would play
// the track a few bytes apart from the others).
constexpr size_t kNetTail = 8;

// 2.13: also run-ahead's, with its own size (a vector of the same size isn't allocated again)
bool QuickSave(netplay::State& out, uint32 size)
{
	if (!size)
		return false;
	out.resize(size_t(size) + kNetTail);
	if (!S9xFreezeGameMem(out.data(), size))
		return false;
	const uint64_t pf = uint64_t(partial_frames);
	for (size_t i = 0; i < kNetTail; i++)
		out[size + i] = uint8_t(pf >> (8 * i));
	return true;
}

bool NetSave(netplay::State& out)
{
	return QuickSave(out, g_net.state_size);
}

// rollback: a frame run again, loaded the quick way (no whole reset first, as RetroArch's Snes9x does for netplay and
// run-ahead). Otherwise (a new epoch, which the host loads too; the joiner's own game back; the check before a session)
// the full way: Snes9x's reset first, so every console starts from the same values for what the snapshot leaves out.
bool NetLoad(const netplay::State& in, bool rollback = false)
{
	if (in.size() <= kNetTail || in.size() > netplay::kMaxState)
		return false;
	struct Fast
	{
		bool8 was;
		explicit Fast(bool on) : was(Settings.FastSavestates) { Settings.FastSavestates = on; }
		~Fast() { Settings.FastSavestates = was; } // a state loaded from a file (the host's) keeps its copy-first load
	} fast(rollback);
	// a battery save waiting to be written stays waiting (loading a state clears the core's flag)
	const bool8 sram_modified = CPU.SRAMModified;
	const uint32 sram_timer = CPU.AutoSaveTimer;
	const size_t snapshot = in.size() - kNetTail;
	if (S9xUnfreezeGameMem(in.data(), uint32(snapshot)) != SUCCESS)
		return false;
	uint64_t pf = 0;
	for (size_t i = 0; i < kNetTail; i++)
		pf |= uint64_t(in[snapshot + i]) << (8 * i);
	partial_frames = size_t(pf);
	if (sram_modified)
	{
		CPU.SRAMModified = TRUE;
		CPU.AutoSaveTimer = sram_timer;
	}
	return true;
}

void NetRun(const netplay::Pads& pads, bool visible)
{
	for (int p = 0; p < netplay::kMaxPlayers; p++)
		for (int i = 0; i < B_COUNT; i++)
			S9xReportButton(MakeId(p, i), ((pads[size_t(p)] >> i) & 1) != 0);
	struct Replay
	{
		explicit Replay(bool on) { g_net.replay = on; }
		~Replay() { g_net.replay = false; } // a throw from the core doesn't leave the picture and sound off
	} replay(!visible);
	IPPU.RenderThisFrame = TRUE; // every frame drawn into Snes9x's buffer, the frames run again too: the same frames
	S9xMainLoop();
}

// 2.13: Settings, CPU overclock: pct % of the frame's lines (262, PAL 312) added to every frame for the CPU only (Snes9x's
// OverclockMode 4: no sound, Super FX or SA-1 in them, no H-IRQ); 0 puts snes9x.conf's Hack::OverclockMode value back
void SetOverclock(int pct)
{
	const int lines = std::max(0, std::min(200, pct)) * (Settings.PAL ? 312 : 262) / 100;
	if (lines != Settings.OverclockExtraScanlines)
		OrbisLog("[emu] CPU overclock: %d extra lines a frame", lines);
	Settings.OverclockMode = lines > 0 ? 4 : g.conf_overclock;
	Settings.OverclockExtraScanlines = lines;
}

// The host's settings that change how the game runs and that a player changes in the menus: "fx=<Super FX clock %>",
// 2.13: " oc=<CPU overclock %>".
std::string NetSettings()
{
	return "fx=" + std::to_string(fe::Config().superfx_clock) + " oc=" + std::to_string(fe::Config().cpu_overclock);
}

bool NetSetup(const netplay::Setup& setup)
{
	if (setup.multitap != g.multitap)
		SetControllers(setup.multitap);
	int fx = int(g_net.superfx);
	const size_t at = setup.settings.find("fx=");
	if (at != std::string::npos)
		fx = atoi(setup.settings.c_str() + at + 3);
	Settings.SuperFXClockMultiplier = uint32(std::max(50, std::min(400, fx)));
	// 2.13: the host's CPU overclock (none from a host before 2.13: it couldn't run one in the menus)
	const size_t oc_at = setup.settings.find("oc=");
	SetOverclock(oc_at == std::string::npos ? 0 : atoi(setup.settings.c_str() + oc_at + 3));
	return true;
}

netplay::Session& Net()
{
	static netplay::Session session([] {
		netplay::Hooks h;
		h.save = NetSave;
		h.load = NetLoad;
		h.run = NetRun;
		h.setup = NetSetup;
		h.hash = StateHash;
		h.log = [](const char* line) { OrbisLog("%s", line); };
		return h;
	}());
	return session;
}

// What every console in a session must share (fe_netplay.h): the build, the game's bytes (a patch included), and the
// settings that change how the game runs which a player can only set in snes9x.conf (the menus' Super FX clock is the
// host's for everyone: NetSettings).
std::string NetIdentity()
{
	std::string id;
	auto add = [&](const char* key, const std::string& value) {
		id += key;
		id += '=';
		id += value;
		id += '\n';
	};
	char text[64];
	add("app", SNES9X_PS5_VERSION);
	add("build", std::string(VERSION) + " / " + __VERSION__);
	snprintf(text, sizeof(text), "%08lx:%u", (unsigned long)crc32(crc32(0L, Z_NULL, 0), Memory.ROM, Memory.CalculatedSize),
		unsigned(Memory.CalculatedSize));
	add("rom", text);
	add("sram", std::to_string(int(Memory.SRAMSize)));
	add("region", Settings.PAL ? "PAL" : "NTSC");
	add("interpolation", std::to_string(Settings.InterpolationMethod));
	add("vram_access", std::to_string(int(Settings.BlockInvalidVRAMAccess)));
	add("echo_buffer", std::to_string(int(Settings.SeparateEchoBuffer)));
	add("hdma_timing", std::to_string(Settings.HDMATimingHack));
	add("game_hacks", std::to_string(int(!Settings.DisableGameSpecificHacks)));
	// 2.13: snes9x.conf's overclock (the menus' is the host's for everyone: NetSettings)
	snprintf(text, sizeof(text), "%d/%d/%d/%d", Settings.OneClockCycle, Settings.OneSlowClockCycle,
		Settings.TwoClockCycles, g.conf_overclock);
	add("cpu_timing", text);
	add("gsu_cycles", std::to_string(int(Settings.DisableGSUCycleMode)));
	add("up_and_down", std::to_string(int(Settings.UpAndDown)));
	add("sprites_per_line", std::to_string(Settings.MaxSpriteTilesPerLine)); // the sprite time-over flag a game reads
	snprintf(text, sizeof(text), "%d/%d/%d/%d/%d", int(Memory.HiROM), int(Memory.LoROM), int(Memory.ExtendedFormat),
		int(Memory.ROMType), int(Memory.ROMSpeed));
	add("memory_map", text); // snes9x.conf's ROM::LoROM, HiROM, Interleaved, Header...
	add("msu1", std::to_string(int(Settings.MSU1)));
	return id;
}
} // namespace

// =========================================================================================================
// Port callbacks the Snes9x core calls
// =========================================================================================================

bool8 S9xInitUpdate()
{
	return TRUE;
}

bool8 S9xDeinitUpdate(int width, int height)
{
	if (g_net.replay || g_ahead.hide)
		return TRUE; // 2.12: a frame run again (netplay's rollback): not shown; 2.13: nor one run-ahead keeps out of sight
	const double drawing = Now(); // 2.13: run-ahead's timing leaves the drawing (the shader) and the wait for the screen out
	const fe::Settings& cfg = fe::Config();
	const ps5video::Rect r = ps5video::DrawSnes(GFX.Screen, GFX.Pitch, width, height,
		ps5video::Aspect(cfg.aspect), cfg.scanlines, cfg.shader, cfg.smooth);
	// 2.11: the RetroAchievements notifications over the picture (only inside it: the next frame draws over them)
	ra::DrawOverlay(r);
	// the host tests (2.13, HD Mode 7): SNES9X_HOST_SNES_DUMP="dir,first,count" saves the pictures shown first to
	// first + count - 1 (counted from 0) as Snes9x drew them, RGB565 widened bit for bit, dir/snes<n>.ppm
	static const char* snes_dump = getenv("SNES9X_HOST_SNES_DUMP");
	static unsigned shown = 0;
	if (snes_dump)
	{
		char dir[512] = "";
		unsigned first = 0, count = 0;
		if (sscanf(snes_dump, "%511[^,],%u,%u", dir, &first, &count) == 3 && shown >= first && shown - first < count)
		{
			char path[600];
			snprintf(path, sizeof(path), "%s/snes%05u.ppm", dir, shown);
			if (FILE* f = fopen(path, "wb"))
			{
				fprintf(f, "P6\n%d %d\n255\n", width, height);
				for (int y = 0; y < height; y++)
					for (int x = 0; x < width; x++)
					{
						const uint16 c = GFX.Screen[size_t(y) * GFX.RealPPL + x];
						const uint8_t rgb[3] = {uint8_t((c >> 11) << 3), uint8_t(((c >> 5) & 63) << 2), uint8_t((c & 31) << 3)};
						fwrite(rgb, 1, 3, f);
					}
				fclose(f);
			}
		}
	}
	shown++;
	// keep a copy for the pause menu
	g.last_w = width;
	g.last_h = height;
	g.last.resize(size_t(width) * height);
	for (int y = 0; y < height; y++)
		memcpy(&g.last[size_t(y) * width], reinterpret_cast<const uint8_t*>(GFX.Screen) + size_t(y) * GFX.Pitch,
			size_t(width) * 2);

	const bool wait_vsync = !g.fast_forward && !IsPal();
	ps5video::Present(r.x, r.y, r.w, r.h, wait_vsync);
	g_ahead.presenting += Now() - drawing;
	return TRUE;
}

bool8 S9xContinueUpdate(int width, int height)
{
	return S9xDeinitUpdate(width, height);
}

void S9xSyncSpeed()
{
	if (g_rewind.active)
	{
		S9xClearSamples(); // 2.13: a frame shown going back isn't heard
		return;
	}
	if (g_ahead.mute)
		return; // 2.13: a frame run ahead: its samples stay in the buffers until RunAhead takes them out (no clear: the
				// frame before's are there too)
	if (Settings.Mute || g.fast_forward || g_net.replay) // 2.12: a frame run again isn't heard either
	{
		S9xClearSamples();
		return;
	}
	const int samples = S9xGetSampleCount(); // int16 values, stereo
	if (samples <= 0)
		return;
	if (int(g.mix.size()) < samples)
		g.mix.resize(samples);
	S9xMixSamples(reinterpret_cast<uint8*>(g.mix.data()), samples);
#ifndef __PROSPERO__
	// the host tests (2.13): every sample mixed, in order, to a file, at a fixed rate (the rate control follows the output's
	// timing, which isn't the same from run to run): two runs of the same game give the same file
	static FILE* mix_dump = getenv("SNES9X_HOST_MIX_DUMP") ? fopen(getenv("SNES9X_HOST_MIX_DUMP"), "wb") : nullptr;
	if (mix_dump)
	{
		fwrite(g.mix.data(), sizeof(int16_t), size_t(samples), mix_dump);
		fflush(mix_dump);
		ps5audio::Push(g.mix.data(), samples / 2);
		return;
	}
#endif
	ps5audio::Push(g.mix.data(), samples / 2);
	S9xUpdateDynamicRate(ps5audio::Free(), ps5audio::kCapacity);
}

void S9xInitInputDevices()
{
}

bool8 S9xOpenSoundDevice()
{
	return TRUE;
}

void S9xToggleSoundChannel(int)
{
}

void S9xMessage(int type, int number, const char* message)
{
	(void)number;
	if (!message || !*message)
		return;
	OrbisLog("[s9x%s] %s", type == S9X_ERROR ? " error" : (type == S9X_WARNING ? " warning" : ""), message);
}

// 2.11 review: the core applied a soft patch (IPS/UPS/BPS) to the ROM it loads: its bytes, header left out, before
// anything else changes them (memmap.cpp, LoadROM). RetroAchievements hashes the patched game, as RetroArch does.
void S9xRomPatched(const uint8* rom, int32 size)
{
	try
	{
#ifndef __PROSPERO__
		if (getenv("SNES9X_HOST_PATCH_COPY_FAILS")) // the host tests: the copy fails as it would out of memory
			throw std::bad_alloc();
#endif
		g.patched.assign(rom, rom + (size > 0 ? size : 0));
	}
	catch (const std::bad_alloc&)
	{
		g.patched.clear();
	}
	OrbisLog("[emu] a soft patch was read (%d bytes, %s, the copy %s)", int(size), Settings.IsPatched ? "applied" : "it failed",
		g.patched.empty() ? "failed" : "kept");
}

// The core's loader for a .7z (memmap.cpp, FileLoader): the archive's ROM (fe_7z.h: the biggest file that fits) unpacked
// into the ROM buffer, its copier header dropped, as LoadZip does for a .zip. Why it failed is kept for the message.
bool8 Load7z(const char* path, uint32* total, uint8* buffer, uint32 buffer_size)
{
	*total = 0;
	std::vector<uint8_t> rom;
	std::string name;
	fe::sevenzip::Error err = fe::sevenzip::Error::None;
	const bool ok = fe::sevenzip::ExtractRom(path, buffer_size, &rom, &err, &name) && !rom.empty() && rom.size() <= buffer_size;
	fe::sevenzip::SetLastLoadError(ok ? fe::sevenzip::Error::None : err == fe::sevenzip::Error::None ? fe::sevenzip::Error::NoRom : err);
	if (!ok)
	{
		OrbisLog("[emu] 7z %s: %s", path, fe::sevenzip::Message(fe::sevenzip::LastLoadError()));
		return FALSE;
	}
	OrbisLog("[emu] 7z %s: %s, %zu bytes", path, name.c_str(), rom.size());
	memcpy(buffer, rom.data(), rom.size());
	*total = Memory.HeaderRemove(uint32(rom.size()), buffer);
	return TRUE;
}

const char* S9xStringInput(const char*)
{
	return nullptr;
}

std::string S9xGetDirectory(enum s9x_getdirtype dirtype)
{
	switch (dirtype)
	{
		case ROMFILENAME_DIR:
		case ROM_DIR:
		{
			const size_t slash = g.rom_path.find_last_of('/');
			if (slash != std::string::npos)
				return g.rom_path.substr(0, slash);
			return OrbisDir("roms");
		}
		case SRAM_DIR:
		case SAT_DIR: return OrbisDir("saves");
		case SNAPSHOT_DIR: return OrbisDir("states");
		case SCREENSHOT_DIR:
		case SPC_DIR: return OrbisDir("screenshots");
		case CHEAT_DIR: return OrbisDir("cheats");
		case PATCH_DIR: return OrbisDir("patches");
		case BIOS_DIR: return OrbisDir("bios");
		case LOG_DIR: return OrbisDir("logs");
		default: return OrbisRoot();
	}
}

std::string S9xGetFilenameInc(std::string ext, enum s9x_getdirtype dirtype)
{
	const std::string dir = S9xGetDirectory(dirtype);
	const std::string base = S9xBasenameNoExt(Memory.ROMFilename);
	char name[64];
	for (int i = 0; i < 1000; i++)
	{
		snprintf(name, sizeof(name), ".%03d", i);
		const std::string path = dir + "/" + base + name + ext;
		if (!OrbisIsFile(path))
			return path;
	}
	return dir + "/" + base + ".999" + ext;
}

namespace
{
// 2.10 review: the state file the core is reading (S9xUnfreezeGame opens it through S9xOpenSnapshotFile and closes it
// through S9xCloseSnapshotFile). A std::bad_alloc thrown between the two skips the close; emu::LoadState closes it then.
STREAM g_reading_state = nullptr;

// The host tests (SNES9X_HOST_STATE_THROW): 1 throws std::bad_alloc while the state file is open, as an allocation that
// fails in the core would; 2 the same, and LoadState leaves the file open as up to the review (a variant that shows the
// leak). Never on the console.
int HostStateThrow()
{
#ifdef __PROSPERO__
	return 0;
#else
	const char* v = getenv("SNES9X_HOST_STATE_THROW");
	return v ? atoi(v) : 0;
#endif
}
} // namespace

bool8 S9xOpenSnapshotFile(const char* filepath, bool8 read_only, STREAM* file)
{
	*file = OPEN_STREAM(filepath, read_only ? "rb" : "wb");
	if (*file && read_only)
	{
		g_reading_state = *file;
		if (HostStateThrow())
			throw std::bad_alloc();
	}
	return *file != nullptr;
}

void S9xCloseSnapshotFile(STREAM file)
{
	if (file == g_reading_state)
		g_reading_state = nullptr;
	CLOSE_STREAM(file);
}

void S9xAutoSaveSRAM()
{
	// 2.13: not from a frame run ahead (thrown away: the frame the game is on writes it, the flag and timer put back)
	if (g_ahead.mute)
		return;
	// 2.12: a console that joined a netplay session plays the host's game: its own battery save is left alone (and
	// after a session whose end couldn't put its game back, until the game is opened again)
	if ((g_net.armed && !g_net.host) || g_net.restore_failed)
	{
		OrbisLog("[emu] battery save: not written (%s)", g_net.restore_failed ? "the game wasn't put back after netplay" : "the host's game, netplay");
		return;
	}
	// Snes9x writes the file in place: through path.part, checked and renamed, so a power cut or a full disk while
	// it is written leaves the save as it was
	const std::string path = S9xGetFilename(".srm", SRAM_DIR);
	const size_t size = SramFileSize();
	if (size == 0)
		return;
	const std::string part = path + ".part";
	const bool ok = Memory.SaveSRAM(part.c_str()) && CommitPart(part, path, size);
	if (!ok)
		unlink(part.c_str());
	OrbisLog("[emu] battery save -> %s (%s)", path.c_str(), ok ? "ok" : "failed, the save on disk is unchanged");
}

void S9xExit()
{
	g.quit = true;
}

void S9xParsePortConfig(ConfigFile&, int)
{
}

void S9xExtraUsage()
{
}

void S9xParseArg(char**, int&, int)
{
}

void S9xHandlePortCommand(s9xcommand_t, int16, int16)
{
}

bool S9xPollButton(uint32, bool*)
{
	return false;
}

bool S9xPollAxis(uint32, int16*)
{
	return false;
}

bool S9xPollPointer(uint32, int16*, int16*)
{
	return false;
}

// =========================================================================================================
// emu::
// =========================================================================================================
namespace emu
{
bool InitCore(int argc, char** argv)
{
	memset(&Settings, 0, sizeof(Settings));
	// Defaults, then /data/snes9x/snes9x.conf if the user wrote one (Snes9x's own format and keys).
	S9xLoadConfigFiles(argv, argc);
	g.conf_overclock = Settings.OverclockMode; // 2.13: Settings, CPU overclock replaces it while on

	// What the port needs whatever the config file says.
	Settings.SoundPlaybackRate = ps5audio::kRate;
	Settings.SoundInputRate = 32040;
	Settings.SixteenBitSound = TRUE;
	Settings.Stereo = TRUE;
	Settings.DynamicRateControl = TRUE;
	if (Settings.DynamicRateLimit <= 0)
		Settings.DynamicRateLimit = 5;
	Settings.SoundSync = FALSE;
	Settings.FrameTimeNTSC = 16639;
	Settings.FrameTimePAL = 20000;
	Settings.OneClockCycle = 6;
	Settings.OneSlowClockCycle = 8;
	Settings.TwoClockCycles = 12;
	Settings.AutoDisplayMessages = TRUE;
	if (Settings.InitialInfoStringTimeout == 0)
		Settings.InitialInfoStringTimeout = 120;
	Settings.AutoSaveDelay = 3; // seconds after the game writes its battery RAM
	Settings.DontSaveOopsSnapshot = TRUE;
	Settings.StopEmulation = TRUE;
	CPU.Flags = 0;
	g.conf_force_pal = Settings.ForcePAL;
	g.conf_no_windows = Settings.DisableGraphicWindows;

	if (!Memory.Init() || !S9xInitAPU())
	{
		OrbisLog("[emu] Memory.Init / S9xInitAPU failed");
		Memory.Deinit();
		S9xDeinitAPU();
		return false;
	}
	S9xInitSound(32);
	S9xSetSoundMute(FALSE);
	S9xSetSamplesAvailableCallback(nullptr, nullptr);
	S9xGraphicsInit();
	S9xInitInputDevices();
	MapButtons();
	SetControllers(false);
	ApplySettings();
	g.core_ok = true;
	OrbisLog("[emu] core ready (Snes9x %s)", VERSION);
	return true;
}

void DeinitCore()
{
	if (!g.core_ok)
		return;
	CloseGame();
	S9xGraphicsDeinit();
	S9xDeinitAPU();
	Memory.Deinit();
	g.core_ok = false;
}

bool LoadGame(const std::string& path)
{
	if (!g.core_ok)
		return false;
	CloseGame();
	g.rom_path = path;
	OrbisLog("[emu] loading %s", path.c_str());
	StartStep("share files");
	netfs_prepare_game(path); // a ROM on a share: its MSU-1 files first (nothing for any other path)
	fe::sevenzip::SetLastLoadError(fe::sevenzip::Error::None);
	StartStep("load ROM");
	// 2.11: with a RetroAchievements account and hardcore on, snes9x.conf can't force the PAL region (RetroAchievements
	// forbids it for Snes9x in hardcore). The region is fixed once the ROM is loaded, so this is decided here, before
	// the server has said whether the game has a set; the graphic windows follow hardcore as it applies (HardcoreChanged).
	const bool ra_strict = fe::Config().ra_hardcore && ra::AccountActive();
	Settings.ForcePAL = g.conf_force_pal && !ra_strict;
	g.pal_forced = Settings.ForcePAL;
	Settings.DisableGraphicWindows = g.conf_no_windows;
	g.patched.clear();
	bool loaded = false;
	try
	{
		S9xMSU1ForgetPack(); // 2.13: another game: no .msu1 pack used yet
		loaded = Memory.LoadROM(path.c_str());
	}
	catch (const std::bad_alloc&)
	{
		OrbisLog("[emu] LoadROM: out of memory");
	}
	if (!loaded)
	{
		g.patched.clear();
		g.patched.shrink_to_fit();
		OrbisLog("[emu] LoadROM failed");
		netfs_end_game();
		g.rom_path.clear();
		return false;
	}
	StartStep("save RAM file");
	const std::string srm = S9xGetFilename(".srm", SRAM_DIR);
	Memory.LoadSRAM(srm.c_str());

	StartStep("cheats");
	S9xDeleteCheats();
	S9xCheatsEnable();
	g.cheat_file = g.cheat_seen = FileStamp();
	// Manual .cht files are matched by ROM and official titles. No downloads.
	LoadManualCheatsForRom();

	g.loaded = true;
	g_net.restore_failed = false; // 2.12: a game opened again: its battery save is its own
	g_ahead = Ahead(); // 2.13: run-ahead checks the new game's state at its first frame
	g_rewind = Rewind(); // ... and rewind starts with nothing kept
	g.frame = 0;
	g.fast_forward = false;
	g.ff_on = g.r2_alone = false; // 2.13: a game starts at its own pace
	g.quit = false;
	g.prev_p1 = 0;
	g.wait_release = true;
	ps5video::InvalidateSnes();
	ApplySettings();
	OrbisLog("[emu] \"%s\" %s, %d fps, %s", Memory.ROMName, Memory.ROMFilename.c_str(), Memory.ROMFramesPerSecond,
		Settings.PAL ? "PAL" : "NTSC");
	StartStep("frame art");
	fe::border::Select(path, Memory.ROMCRC32); // reads /data (and maybe the ROM's header on a share): before realtime starts
	// 2.11: RetroAchievements: the ROM's hash (it reads the file again, so before realtime too), then its set is asked for
	// in the background; with hardcore the cheats are turned off from the first frame
	StartStep("achievements");
	// 2.11 second review: whenever a patch reader ran (S9xSoftPatchTried), whatever it returned -- an IPS without its EOF
	// is applied yet "fails" -- the game is the bytes it left; with no copy of them (out of memory) it is unknown
	ra::GameStarted(path, S9xSoftPatchTried, S9xSoftPatchTried && !g.patched.empty() ? &g.patched : nullptr);
	g.patched.clear();
	g.patched.shrink_to_fit();
	HardcoreChanged();
	netfs_set_realtime(true); // from here nothing on this thread waits for a share
	StartStep("first frame");
	return true;
}

void CloseGame()
{
	if (!g.loaded)
		return;
	NetplayStop(); // 2.12: a console that joined gets its own game back before its battery save is written
	ra::GameClosed();
	if (Memory.SRAMSize > 0)
		S9xAutoSaveSRAM();
	if (!Cheat.group.empty())
		SaveCheats();
	g.loaded = false;
	g.rom_path.clear();
	g_ahead = Ahead(); // 2.13: the state kept for run-ahead freed
	g_rewind = Rewind(); // ... and rewind's
	fe::border::Release();
	netfs_set_realtime(false);
	netfs_end_game();
}

bool GameLoaded()
{
	return g.loaded;
}

int CheatCount()
{
	return g.loaded ? int(Cheat.group.size()) : 0;
}

std::string RomBase()
{
	return g.loaded ? S9xBasenameNoExt(g.rom_path) : "";
}
std::string RomNoIntro()
{
	return g.loaded ? OfficialCheatTitle() : "";
}
std::string CheatStatus()
{
	// the same text as g.cheat_status, in the interface's language
	char buf[512];
	const char* fmt = fe::T(g.cheat_status_fmt);
	if (strcmp(g.cheat_status_fmt, "Loaded %d cheats from %s") == 0)
		snprintf(buf, sizeof(buf), fmt, g.cheat_status_count, g.cheat_status_file.c_str());
	else if (strcmp(g.cheat_status_fmt, "Found %s but no supported codes") == 0)
		snprintf(buf, sizeof(buf), fmt, g.cheat_status_file.c_str());
	else
		return fmt;
	return buf;
}
bool RefreshCheats(bool now)
{
	// The cheat menu is redrawn at 60 Hz; looking at the files once a second is enough (searching a 2,773-file
	// library every frame would stall input and waste CPU). The first look comes the moment the menu opens.
	static double next_look = 0;
	const double t = Now();
	if (!g.loaded || (!now && t < next_look)) return false;
	next_look = t + 1.0;
	// Without cheats the folder is searched too: a file named after the game's official title may have been added.
	return SyncCheatsFromFile(now, Cheat.group.empty());
}

std::string CheatName(int index)
{
	if (!g.loaded || index < 0 || index >= CheatCount()) return "";
	return Cheat.group[size_t(index)].name;
}

bool CheatEnabled(int index)
{
	return g.loaded && index >= 0 && index < CheatCount() && Cheat.group[size_t(index)].enabled;
}

bool SaveCheats()
{
	if (!g.loaded) return false;
	if (Cheat.group.empty()) return true;
	// A file changed since it was read is newer than these cheats: it is read instead of overwritten.
	if (SyncCheatsFromFile(true)) return true;
	const std::string path = CheatPathForRom();
	const std::string tmp = path + ".part";
	if (!S9xSaveCheatFile(tmp) || !CommitPart(tmp, path, 0))
	{
		unlink(tmp.c_str());
		OrbisLog("[cheats] save failed: %s", path.c_str());
		return false;
	}
	g.cheat_file = StampOf(path); // our own write is not a change
	g.cheat_seen = FileStamp();
	OrbisLog("[cheats] saved %zu groups to %s", Cheat.group.size(), path.c_str());
	return true;
}

bool ToggleCheat(int index)
{
	if (SyncCheatsFromFile(true)) return true; // the file was changed: the list is new, so nothing is toggled
	if (!g.loaded || index < 0 || index >= CheatCount()) return false;
	if (Cheat.group[size_t(index)].enabled)
		S9xDisableCheatGroup(uint32(index));
	else
		S9xEnableCheatGroup(uint32(index));
	return SaveCheats();
}

void SetAllCheats(bool enabled)
{
	if (!g.loaded) return;
	SyncCheatsFromFile(true); // all of the file's cheats, not of the ones it replaced
	for (int i = 0; i < CheatCount(); ++i)
	{
		if (enabled && !Cheat.group[size_t(i)].enabled) S9xEnableCheatGroup(uint32(i));
		else if (!enabled && Cheat.group[size_t(i)].enabled) S9xDisableCheatGroup(uint32(i));
	}
	SaveCheats();
}

std::string GameName()
{
	// the official title, as on the shelf: by the ROM's CRC (Snes9x computes it on load), else by file name
	const std::string base = S9xBasenameNoExt(g.rom_path);
	std::string name = g.loaded ? fe::gamedb::ByCrc(Memory.ROMCRC32) : std::string();
	if (name.empty())
		name = fe::gamedb::Exact(base);
	if (name.empty())
		name = fe::gamedb::Loose(base);
	return name.empty() ? base : fe::gamedb::Title(name);
}

void ApplySettings()
{
	const fe::Settings& cfg = fe::Config();
	// 2.11: RetroAchievements forbids turning Snes9x's transparency off in hardcore (rc_libretro.c)
	Settings.Transparency = cfg.transparency || ra::HardcoreActive();
	Settings.DisplayFrameRate = cfg.show_fps;
	// 2.11 review: no Super FX underclock (a slow motion) while hardcore applies; 2.12: during netplay the host's applies
	if (!g_net.armed)
		Settings.SuperFXClockMultiplier = ra::HardcoreActive() && cfg.superfx_clock < 100 ? 100 : cfg.superfx_clock;
	if (!g_net.armed)
		SetOverclock(cfg.cpu_overclock); // 2.13 (the host's during netplay: NetSetup)
	Settings.HDMode7 = cfg.hd_mode7; // 2.13: only the picture (gfx.cpp): each console its own during netplay
	Settings.Mute = !cfg.audio;
	S9xSetSoundMute(Settings.Mute);
	ps5video::InvalidateSnes();
	fe::border::Reselect();
}

namespace
{
// 2.13: Snes9x's on-screen font has ASCII only (its upper half is katakana): a translated message's accented letters as
// their plain ones ("não" as "nao", "Größe" as "Groesse"), typographic quotes and dashes as ASCII, anything else as '?'.
void FoldForOsd(const char* in, char* out, size_t size)
{
	static const struct
	{
		uint32_t cp;
		const char* ascii;
	} kFold[] = {
		{0xC0, "A"}, {0xC1, "A"}, {0xC2, "A"}, {0xC3, "A"}, {0xC4, "Ae"}, {0xC5, "A"}, {0xC6, "AE"}, {0xC7, "C"},
		{0xC8, "E"}, {0xC9, "E"}, {0xCA, "E"}, {0xCB, "E"}, {0xCC, "I"}, {0xCD, "I"}, {0xCE, "I"}, {0xCF, "I"},
		{0xD1, "N"}, {0xD2, "O"}, {0xD3, "O"}, {0xD4, "O"}, {0xD5, "O"}, {0xD6, "Oe"}, {0xD9, "U"}, {0xDA, "U"},
		{0xDB, "U"}, {0xDC, "Ue"}, {0xDD, "Y"}, {0xDF, "ss"}, {0xE0, "a"}, {0xE1, "a"}, {0xE2, "a"}, {0xE3, "a"},
		{0xE4, "ae"}, {0xE5, "a"}, {0xE6, "ae"}, {0xE7, "c"}, {0xE8, "e"}, {0xE9, "e"}, {0xEA, "e"}, {0xEB, "e"},
		{0xEC, "i"}, {0xED, "i"}, {0xEE, "i"}, {0xEF, "i"}, {0xF1, "n"}, {0xF2, "o"}, {0xF3, "o"}, {0xF4, "o"},
		{0xF5, "o"}, {0xF6, "oe"}, {0xF9, "u"}, {0xFA, "u"}, {0xFB, "u"}, {0xFC, "ue"}, {0xFD, "y"}, {0xFF, "y"},
		{0x152, "OE"}, {0x153, "oe"}, {0xAB, "\""}, {0xBB, "\""}, {0xA0, " "}, {0x2018, "'"}, {0x2019, "'"},
		{0x201C, "\""}, {0x201D, "\""}, {0x2013, "-"}, {0x2014, "-"}, {0x2026, "..."}, {0xA1, "!"}, {0xBF, "?"},
	};
	size_t o = 0;
	const unsigned char* p = reinterpret_cast<const unsigned char*>(in);
	auto put = [&](const char* t) {
		for (; *t && o + 1 < size; t++)
			out[o++] = *t;
	};
	while (*p && o + 1 < size)
	{
		uint32_t cp = *p;
		int extra = cp < 0x80 ? 0 : (cp & 0xE0) == 0xC0 ? 1 : (cp & 0xF0) == 0xE0 ? 2 : (cp & 0xF8) == 0xF0 ? 3 : -1;
		if (extra < 0)
		{
			put("?");
			p++;
			continue;
		}
		cp = extra ? cp & (0x3F >> extra) : cp;
		int k = 1;
		for (; k <= extra && (p[k] & 0xC0) == 0x80; k++)
			cp = (cp << 6) | (p[k] & 0x3F);
		if (k <= extra) // cut short: one '?' for the lead byte, the rest read again
		{
			put("?");
			p++;
			continue;
		}
		p += 1 + extra;
		if (cp < 0x80)
		{
			const char c[2] = {char(cp), 0};
			put(c);
			continue;
		}
		const char* t = "?";
		for (const auto& f : kFold)
			if (f.cp == cp)
				t = f.ascii;
		put(t);
	}
	out[o] = 0;
}
} // namespace

void Osd(const char* fmt, ...)
{
	char text[256];
	char shown[256]; // (S9xSetInfoString copies it)
	va_list ap;
	va_start(ap, fmt);
	vsnprintf(text, sizeof(text), fmt, ap);
	va_end(ap);
	FoldForOsd(text, shown, sizeof(shown));
	S9xSetInfoString(shown);
	if (strcmp(text, shown) != 0)
		OrbisLog("[osd] %s (shown as: %s)", text, shown);
	else
		OrbisLog("[osd] %s", text);
}

bool SaveState(int slot)
{
	if (!g.loaded)
		return false;
	// the state in memory, then written as S9xFreezeGame writes it (gzip) to path.part, checked and renamed: a full
	// disk or a power cut leaves the slot's old state as it was (S9xFreezeGame overwrites in place and can't tell)
	const std::string path = StatePath(slot), part = path + ".part";
	const uint32 size = S9xFreezeSize();
	std::vector<uint8> buf;
	bool ok = false;
	try
	{
		buf.resize(size);
		ok = size > 0 && S9xFreezeGameMem(buf.data(), size);
	}
	catch (const std::bad_alloc&)
	{
		OrbisLog("[emu] save state %d: out of memory", slot);
	}
	if (ok)
	{
		gzFile gz = gzopen(part.c_str(), "wb");
		ok = gz != nullptr && gzwrite(gz, buf.data(), unsigned(size)) == int(size);
		ok = gz != nullptr && gzclose(gz) == Z_OK && ok;
		ok = ok && CommitPart(part, path, 0);
		if (!ok)
			unlink(part.c_str());
	}
	if (ok)
		S9xResetSaveTimer(TRUE);
	OrbisLog("[emu] save state %d -> %s: %s", slot, path.c_str(), ok ? "ok" : "failed, the slot is unchanged");
	if (ok)
		SaveRaProgress(path);
	return ok;
}

bool LoadState(int slot)
{
	if (!g.loaded)
		return false;
	// 2.11: RetroAchievements' hardcore mode: no state is loaded (the menus say so before it gets here)
	if (ra::HardcoreActive())
	{
		OrbisLog("[emu] load state %d: refused, hardcore mode", slot);
		return false;
	}
	// 2.12: during netplay only the host loads a state (and every console gets it)
	if (g_net.armed && !g_net.host)
	{
		OrbisLog("[emu] load state %d: refused, netplay (only the host loads states)", slot);
		return false;
	}
	const std::string path = StatePath(slot);
	if (!OrbisIsFile(path))
		return false;
	// 2.10: an allocation that fails while the core reads a state (std::bad_alloc) is the load failing, not the app
	// ending. The blocks are read into copies before any is applied, so the game goes on as it was. (The block a damaged
	// state could make huge is skipped without an allocation since the review: snapshot.cpp, UnfreezeBlock.) The state
	// file is closed here when the throw skipped the core's close; the copies already read (fixed sizes, at most a few
	// hundred KiB) are not freed: only a real shortage of memory gets here.
	bool ok = false;
	try
	{
		ok = S9xUnfreezeGame(path.c_str());
	}
	catch (const std::bad_alloc&)
	{
		OrbisLog("[emu] load state %d: out of memory reading %s", slot, path.c_str());
		if (g_reading_state && HostStateThrow() != 2)
		{
			CLOSE_STREAM(g_reading_state);
			OrbisLog("[emu] load state %d: the state file closed", slot);
		}
		g_reading_state = nullptr;
	}
	OrbisLog("[emu] load state %d <- %s: %s", slot, path.c_str(), ok ? "ok" : "failed");
	if (ok && g_net.armed)
	{
		// the state's own picture setting and controllers aside, the session goes on from it on every console
		Settings.SnapshotScreenshots = FALSE;
		Net().Resync();
	}
	else if (ok)
		LoadRaProgress(path);
	return ok;
}

bool StateExists(int slot)
{
	return g.loaded && OrbisIsFile(StatePath(slot));
}

void Reset()
{
	if (!g.loaded)
		return;
	// 2.12: during netplay only the host resets the game (and every console gets it)
	if (g_net.armed && !g_net.host)
	{
		Osd("%s", fe::T("Netplay: only the host can reset the game"));
		return;
	}
	S9xSoftReset();
	if (g_net.armed)
		Net().Resync();
	else
		ra::OnReset(); // the achievements start over with the game (rc_client_reset)
}

bool LoadStateRefused()
{
	return g.loaded && (ra::HardcoreActive() || (g_net.armed && !g_net.host));
}

void HardcoreChanged()
{
	if (!g.loaded)
		return;
	// the cheats stay in the list (and in their file) but nothing of them reaches the game while hardcore applies
	const bool hardcore = ra::HardcoreActive();
	if (hardcore && Cheat.enabled)
	{
		S9xCheatsDisable();
		OrbisLog("[emu] hardcore mode: cheats off");
	}
	else if (!hardcore && !Cheat.enabled && !g_net.armed) // 2.12: and they stay off during netplay
	{
		S9xCheatsEnable();
		OrbisLog("[emu] cheats on again (hardcore mode not in force)");
	}
	Settings.Transparency = fe::Config().transparency || hardcore;
	if (hardcore && !fe::Config().transparency)
		OrbisLog("[emu] hardcore mode: Transparency stays on");
	// 2.11 review: snes9x.conf's graphic windows off and a Super FX clock under 100%, which RetroAchievements forbids in
	// hardcore, follow it as it starts or stops applying (the PAL region can't: HardcoreRefusal)
	const bool no_windows = g.conf_no_windows && !hardcore;
	if (no_windows != bool(Settings.DisableGraphicWindows) || (g.conf_no_windows && g.frame == 0))
		OrbisLog("[emu] %s", no_windows ? "graphic windows off (snes9x.conf)" : "hardcore mode: graphic windows on");
	Settings.DisableGraphicWindows = no_windows;
	const int fx = fe::Config().superfx_clock;
	const int fx_now = hardcore && fx < 100 ? 100 : fx;
	if (g_net.armed)
		return; // 2.12: the host's Super FX clock applies during netplay
	if (fx_now != int(Settings.SuperFXClockMultiplier) && fx < 100)
		OrbisLog("[emu] %s", hardcore ? "hardcore mode: Super FX clock 100%" : "Super FX clock back to the setting");
	Settings.SuperFXClockMultiplier = fx_now;
}

std::string HardcoreRefusal()
{
	if (g.loaded && g.pal_forced)
		return "snes9x.conf forces PAL in this game: start it again to play it in hardcore mode";
	return "";
}

void AfterMenu()
{
	g.wait_release = true;
	g_ahead.over = 0; // 2.13: a menu breaks a run of slow frames
	if (g_net.armed)
		Net().Pause(false); // 2.12: this console's pause is over (the game waits until nobody is paused)
}

void RedrawLastFrame()
{
	if (g.last.empty())
		return;
	const fe::Settings& cfg = fe::Config();
	ps5video::InvalidateSnes();
	ps5video::DrawSnes(g.last.data(), g.last_w * 2, g.last_w, g.last_h, ps5video::Aspect(cfg.aspect), cfg.scanlines,
		cfg.shader, cfg.smooth);
}

// 2.12: the session's failure or last event, said once (after Advance, and from the menus)
static void NetCheck()
{
	if (!g_net.armed)
		return;
	const netplay::Status& st = Net().GetStatus();
	if (st.phase != g_net.phase)
	{
		g_net.phase = st.phase;
		if (st.phase == netplay::Phase::Playing)
			OrbisLog("[netplay] playing: player(s) %d to %d here, epoch %u, multitap %s", st.first_local + 1,
				st.first_local + st.local_count, unsigned(st.epoch), st.multitap ? "on" : "off");
	}
	if (st.event != g_net.event)
	{
		g_net.event = st.event;
		Osd(fe::T(st.notice.c_str()), st.notice_arg);
	}
	if (st.phase == netplay::Phase::Failed)
	{
		g_net.error = st.error;
		g_net.error_arg = st.error_arg;
		NetplayStop();
		Osd("%s", NetplayError().c_str());
	}
}

// 2.12: one frame of a netplay session: run (or, when a pad is late or someone paused, show the last picture again)
static FrameResult NetFrame(const netplay::Pad* local)
{
	const netplay::Result r = Net().Advance(local);
	NetCheck();
	if (r == netplay::Result::Ran)
	{
		g_net.wait_since = 0;
		g_net.wait_logged = false;
		g.frame++;
		if (g.frame == 1)
			StartStep("running");
		if (g.frame == 60 || g.frame == 240 || g.frame % 3600 == 0)
		{
			const netplay::Status& st = Net().GetStatus();
			int ping = st.ping_ms;
			for (const netplay::Player& pl : st.players)
				ping = std::max(ping, pl.ping_ms);
			OrbisLog("[emu] frame %u: audio queued %d, underruns %llu, shader %.1f ms; netplay: frame %u, %llu rollback(s), "
					 "%llu replayed, %llu resync(s), %llu wait(s), ping %d ms",
				g.frame, ps5audio::Queued(), (unsigned long long)ps5audio::Underruns(), ps5video::TakeShaderMs(),
				unsigned(st.frame), (unsigned long long)st.rollbacks, (unsigned long long)st.replayed,
				(unsigned long long)st.resyncs, (unsigned long long)g_net.waits, ping);
		}
		if (!Settings.Mute && ps5audio::Available())
		{
			if (IsPal())
				WaitAudioBelow(ps5audio::kCapacity / 2);
			else if (ps5audio::Queued() > ps5audio::kCapacity * 3 / 4)
				WaitAudioBelow(ps5audio::kCapacity / 2);
		}
		else if (IsPal())
		{
			// a muted PAL game, or no sound output: paced on the clock, as offline (the flips don't wait for PAL)
			static double next = 0;
			const double now = Now();
			if (next < now - 0.1)
				next = now;
			next += 0.02;
			if (next > now)
				usleep(useconds_t((next - now) * 1e6));
		}
		return g.quit ? FrameResult::Quit : FrameResult::Continue;
	}
	// nothing ran: the last picture again at the display's pace, and after a moment what is being waited for
	g_net.waits++;
	const double now = Now();
	if (!g_net.wait_since)
		g_net.wait_since = now;
	RedrawLastFrame();
	if (g_net.armed && now - g_net.wait_since > 0.5)
	{
		const netplay::Status& st = Net().GetStatus();
		const char* why = st.paused_any ? "Netplay: paused on another console" :
			st.phase == netplay::Phase::Synchronizing ? "Netplay: sending the game to every console..." :
			st.phase == netplay::Phase::Connecting || st.phase == netplay::Phase::Handshake ? "Netplay: connecting..." :
			"Netplay: waiting for the other consoles...";
		if (!g_net.wait_logged)
		{
			g_net.wait_logged = true;
			OrbisLog("[netplay] waiting at frame %u: %s", unsigned(st.frame), why);
		}
		const std::string text = fe::T(why);
		const int w = fe::TextWidth(text.c_str(), 3);
		ps5video::FillRect((ps5video::kWidth - w) / 2 - 30, ps5video::kHeight - 120, w + 60, 70, ps5video::Rgb(26, 24, 48));
		fe::DrawText((ps5video::kWidth - w) / 2, ps5video::kHeight - 100, text.c_str(), 3, ps5video::Rgb(235, 235, 245));
	}
	ps5video::Present(0, 0, 0, 0, true);
	ra::Pump();
	return g.quit ? FrameResult::Quit : FrameResult::Continue;
}

// ---- 2.13: run-ahead ----------------------------------------------------------------------------------------------
// RetroArch's Run-Ahead, its single-instance way: the frame the game is on runs heard and not shown, its state is kept,
// the next n frames run with the same buttons, not heard, the last one shown, and the state comes back. A game that
// answers a button a frame or two late shows the answer at once. The frame the game is on stays the game's own: its state
// comes back exactly (checked once per game: a game whose state doesn't goes without run-ahead), RetroAchievements looks
// at it alone (RunFrame, after this), its battery-save flag is the one it set, and the samples of the frames run ahead are
// taken out of the buffers (the MSU-1 track isn't read in them at all: msu1.cpp, S9xMSU1AheadFrames).
namespace
{
struct ScopedFlag // on for a scope: a throw from the core doesn't leave a frame unseen or unheard
{
	bool& flag;
	bool was;
	ScopedFlag(bool& f, bool on) : flag(f), was(f) { flag = on; }
	~ScopedFlag() { flag = was; }
};

struct ScreenshotsOff // a state's picture isn't the game, and copying it every frame would cost for nothing
{
	bool8 was = Settings.SnapshotScreenshots;
	ScreenshotsOff() { Settings.SnapshotScreenshots = FALSE; }
	~ScreenshotsOff() { Settings.SnapshotScreenshots = was; }
};

struct MsuAhead
{
	MsuAhead() { S9xMSU1AheadFrames = TRUE; }
	~MsuAhead() { S9xMSU1AheadFrames = FALSE; }
};

void AheadOff(const char* english, const char* log_detail)
{
	g_ahead.off = true;
	netplay::State().swap(g_ahead.state);
	OrbisLog("[emu] run-ahead: off for this game (%s)", log_detail);
	Osd("%s", fe::T(english));
}

// The state checked once per game, as netplay's check before a session: saved, loaded the quick way, saved again, the same.
bool AheadReady()
{
	if (g_ahead.off)
		return false;
	if (g_ahead.size)
		return true;
	ScreenshotsOff shots;
	uint32 size = 0;
	bool same = false;
	try
	{
		size = S9xFreezeSize();
		netplay::State again;
		same = size && size + kNetTail <= netplay::kMaxState && QuickSave(g_ahead.state, size) &&
			NetLoad(g_ahead.state, true) && QuickSave(again, size) && StateHash(again) == StateHash(g_ahead.state);
	}
	catch (const std::bad_alloc&)
	{
		same = false;
	}
#ifndef __PROSPERO__
	if (getenv("SNES9X_HOST_AHEAD_INEXACT")) // the host tests: a game whose state doesn't come back exactly
		same = false;
#endif
	if (!same)
	{
		AheadOff("Run-ahead: off for this game (its state does not come back exactly)", "its state does not come back exactly");
		return false;
	}
	g_ahead.size = size;
	OrbisLog("[emu] run-ahead ready: state %u bytes", unsigned(size));
	return true;
}

// The longest a frame may take with run-ahead before it is turned off for the game: 3/4 of a frame, the rest for showing
// it, RetroAchievements and the sound.
double AheadBudget()
{
#ifndef __PROSPERO__
	if (const char* ms = getenv("SNES9X_HOST_AHEAD_BUDGET_MS")) // the host tests: a game too slow for it
		return atof(ms) / 1000.0;
#endif
	return (IsPal() ? 1.0 / 50 : 1.0 / 60) * 0.75;
}

// What the frames run ahead change outside the state that the player sees: the on-screen message and its time left, and
// the counters Show FPS reads (Snes9x counts them for every frame it emulates).
struct AheadExtras
{
	std::string info;
	int32 info_timeout;
	uint32 frames, rendered, displayed, total;
	void Take()
	{
		info = GFX.InfoString;
		info_timeout = GFX.InfoStringTimeout;
		TakeCounters();
	}
	void TakeCounters()
	{
		frames = IPPU.FrameCount;
		rendered = IPPU.RenderedFramesCount;
		displayed = IPPU.DisplayedRenderedFrameCount;
		total = IPPU.TotalEmulatedFrames;
	}
	void Put() const
	{
		GFX.InfoString = info;
		GFX.InfoStringTimeout = info_timeout;
		PutCounters();
	}
	void PutCounters() const
	{
		IPPU.FrameCount = frames;
		IPPU.RenderedFramesCount = rendered;
		IPPU.DisplayedRenderedFrameCount = displayed;
		IPPU.TotalEmulatedFrames = total;
	}
};

// The game too slow for run-ahead: of kAheadWindow frames in a row, kAheadSlow over the budget; or kAheadStuck frames in
// a row over kAheadStuckFrames frames' time each (a game the frames run ahead make very slow: off at once).
constexpr uint32_t kAheadWindow = 120, kAheadSlow = 90;
constexpr int kAheadStuck = 5, kAheadStuckFrames = 6;

// False when run-ahead is off for this game (nothing ran: RunFrame runs the frame as usual).
bool RunAhead(int n)
{
	if (!g_ahead.off && Settings.MSU1 && S9xMSU1PackUsed())
		AheadOff("Run-ahead: off for this game (its MSU-1 files are in a .msu1 pack)", "its MSU-1 files are in a .msu1 pack");
	if (!g_ahead.off && Settings.BS)
		AheadOff("Run-ahead: off for this game (Satellaview broadcasts are not part of its state)",
			"Satellaview broadcasts are not part of its state");
	if (!AheadReady())
		return false;
	if (g_ahead.frames != n)
	{
		g_ahead.frames = n;
		g_ahead.window = g_ahead.slow_frames = 0;
		g_ahead.over = 0;
		g_ahead.cost = 0;
	}
	const double start = Now();
	g_ahead.presenting = 0;
	AheadExtras before; // the counters before the frame the game is on (for the frame shown: see below)
	before.TakeCounters();
	{
		ScopedFlag hide(g_ahead.hide, true);
		S9xMainLoop(); // the frame the game is on: heard, not shown
	}
	const bool8 sram_modified = CPU.SRAMModified;
	const uint32 sram_timer = CPU.AutoSaveTimer;
	AheadExtras extras;
	extras.Take();
	bool saved;
	{
		ScreenshotsOff shots;
		saved = QuickSave(g_ahead.state, g_ahead.size);
	}
	if (!saved) // its size was checked: not expected; the frame is shown as it is
	{
		AheadOff("Run-ahead: off for this game (its state does not come back exactly)", "its state could not be saved");
		S9xDeinitUpdate(IPPU.RenderedScreenWidth, IPPU.RenderedScreenHeight);
		return true;
	}
	int spc_end = 0, msu_end = 0;
	S9xGetSamplesEnd(&spc_end, &msu_end);
	auto back = [&] {
		bool ok = false;
		try
		{
			ok = NetLoad(g_ahead.state, true);
		}
		catch (const std::bad_alloc&)
		{
			ok = false;
		}
		S9xSetSamplesEnd(spc_end, msu_end);
		CPU.SRAMModified = sram_modified;
		CPU.AutoSaveTimer = sram_timer;
		extras.Put();
		return ok;
	};
	try
	{
		ScopedFlag mute(g_ahead.mute, true);
		MsuAhead msu;
		for (int i = 0; i < n; i++)
		{
			ScopedFlag hide(g_ahead.hide, i < n - 1);
			IPPU.RenderThisFrame = i == n - 1; // only the frame shown is drawn
			extras.Put(); // (each from the frame the game is on)
			if (i == n - 1)
				before.PutCounters(); // the frame shown counts as that frame did: Show FPS reads the same count in both
			S9xMainLoop();
		}
	}
	catch (...)
	{
		back();
		throw;
	}
	if (!back())
	{
		AheadOff("Run-ahead: off for this game (its state does not come back exactly)", "its state could not be loaded back");
		return true;
	}
	// the emulation, the state kept and put back: the drawing (a shader) and the wait for the screen left out
	const double took = Now() - start - g_ahead.presenting;
	const double frame = IsPal() ? 1.0 / 50 : 1.0 / 60;
	g_ahead.cost += took;
	g_ahead.slow_frames += took > AheadBudget();
	g_ahead.window++;
	g_ahead.over = took > kAheadStuckFrames * frame ? g_ahead.over + 1 : 0;
	char detail[128] = "";
	if (g_ahead.over >= kAheadStuck)
		snprintf(detail, sizeof(detail), "too slow: %d frames in a row over %.0f ms with %d frame(s) ahead (the last %.1f ms)",
			kAheadStuck, kAheadStuckFrames * frame * 1000, n, took * 1000);
	else if (g_ahead.window >= kAheadWindow && g_ahead.slow_frames >= kAheadSlow)
		snprintf(detail, sizeof(detail), "too slow: %.1f ms a frame with %d frame(s) ahead, %u of %u frames over %.1f ms",
			g_ahead.cost / g_ahead.window * 1000, n, unsigned(g_ahead.slow_frames), unsigned(g_ahead.window),
			AheadBudget() * 1000);
	if (detail[0])
		AheadOff("Run-ahead: off for this game (too slow with it)", detail);
	if (g_ahead.window >= kAheadWindow)
	{
		g_ahead.window = g_ahead.slow_frames = 0;
		g_ahead.cost = 0;
	}
	return true;
}

// ---- 2.13: rewind -------------------------------------------------------------------------------------------------
// bsnes's and RetroArch's rewind: while it is on, the game's state is kept before every frame -- the last one whole, each
// one before it as the bytes where it differs from the one after it (runs of equal bytes packed away) -- up to kRewindBytes
// (a minute or more of most games); holding the Rewind shortcut goes back a frame for every frame shown, not heard. Not in
// RetroAchievements' hardcore mode (it forbids it) or during netplay.
constexpr size_t kRewindBytes = 64u << 20;
constexpr size_t kRewindFrames = 60 * 60 * 10; // and not more than ten minutes back

void PutVarint(std::vector<uint8_t>& out, size_t v)
{
	while (v >= 0x80)
	{
		out.push_back(uint8_t(v | 0x80));
		v >>= 7;
	}
	out.push_back(uint8_t(v));
}

bool GetVarint(const std::vector<uint8_t>& in, size_t& pos, size_t& v)
{
	v = 0;
	for (int shift = 0; pos < in.size() && shift < 64; shift += 7)
	{
		const uint8_t b = in[pos++];
		v |= size_t(b & 0x7F) << shift;
		if (!(b & 0x80))
			return true;
	}
	return false;
}

// a XOR b, as pairs of (equal bytes to skip, bytes that differ and their XOR); a run of fewer than 8 equal bytes inside a
// changed stretch stays in it (a pair costs 2 bytes or more)
void PackDelta(const uint8_t* a, const uint8_t* b, size_t n, std::vector<uint8_t>& out)
{
	out.clear();
	size_t i = 0;
	while (i < n)
	{
		size_t z = i;
		while (z < n && a[z] == b[z])
			z++;
		size_t last = z, j = z;
		while (j < n && j - last < 8)
		{
			if (a[j] != b[j])
				last = j;
			j++;
		}
		const size_t end = z < n ? last + 1 : n;
		PutVarint(out, z - i);
		PutVarint(out, end - z);
		for (size_t k = z; k < end; k++)
			out.push_back(uint8_t(a[k] ^ b[k]));
		i = end;
	}
}

bool ApplyDelta(const std::vector<uint8_t>& d, uint8_t* buf, size_t n)
{
	size_t p = 0, at = 0;
	while (p < d.size())
	{
		size_t skip, len;
		if (!GetVarint(d, p, skip) || !GetVarint(d, p, len) || skip > n - at || len > n - at - skip || len > d.size() - p)
			return false;
		at += skip;
		for (size_t k = 0; k < len; k++)
			buf[at + k] ^= d[p + k];
		at += len;
		p += len;
	}
	return true;
}

void RewindClear()
{
	netplay::State().swap(g_rewind.cur);
	std::deque<std::vector<uint8_t>>().swap(g_rewind.back);
	g_rewind.bytes = 0;
}

// (a game whose MSU-1 files are in a .msu1 pack: going back would read the zip again from its start, frame after frame;
// Satellaview broadcasts aren't part of the state)
bool RewindAllowed()
{
	return fe::Config().rewind && !g_rewind.failed && !ra::HardcoreActive() && !g_net.armed &&
		!(Settings.MSU1 && S9xMSU1PackUsed()) && !Settings.BS;
}

// Before a frame runs: the game's state now kept (the one before it packed against it).
void RewindPush()
{
	try
	{
		ScreenshotsOff shots;
		if (!g_rewind.size)
		{
			g_rewind.size = S9xFreezeSize();
			if (!g_rewind.size || g_rewind.size + kNetTail > netplay::kMaxState)
				throw std::bad_alloc();
			OrbisLog("[emu] rewind on: state %u bytes", unsigned(g_rewind.size));
		}
		if (!QuickSave(g_rewind.next, g_rewind.size))
			throw std::bad_alloc();
		if (g_rewind.cur.size() == g_rewind.next.size())
		{
			PackDelta(g_rewind.cur.data(), g_rewind.next.data(), g_rewind.cur.size(), g_rewind.packed);
			g_rewind.back.emplace_back(g_rewind.packed.begin(), g_rewind.packed.end());
			g_rewind.bytes += g_rewind.back.back().size();
			while (!g_rewind.back.empty() && (g_rewind.bytes > kRewindBytes || g_rewind.back.size() > kRewindFrames))
			{
				g_rewind.bytes -= g_rewind.back.front().size();
				g_rewind.back.pop_front(); // the oldest frame forgotten
			}
		}
		g_rewind.cur.swap(g_rewind.next);
	}
	catch (const std::bad_alloc&)
	{
		g_rewind.failed = true;
		g_rewind.failed_why = "Rewind: off for this game (not enough memory)";
		g_rewind.size = 0;
		RewindClear();
		OrbisLog("[emu] rewind: the game's state can't be kept (out of memory or too large): off for this game");
		Osd("%s", fe::T(g_rewind.failed_why));
	}
}

// The Rewind shortcut held: the state before the frame before loaded (the frame then runs, shown, not heard). With
// nothing older kept the oldest one is loaded again (the picture stays there).
void RewindStep()
{
	if (g_rewind.cur.empty())
		return;
	if (!g_rewind.back.empty())
	{
		if (!ApplyDelta(g_rewind.back.back(), g_rewind.cur.data(), g_rewind.cur.size()))
		{
			OrbisLog("[emu] rewind: a kept frame doesn't fit the state: nothing older");
			RewindClear();
			return;
		}
		g_rewind.bytes -= g_rewind.back.back().size();
		g_rewind.back.pop_back();
	}
	bool ok = false;
	try
	{
		ok = NetLoad(g_rewind.cur, true);
	}
	catch (const std::bad_alloc&)
	{
		ok = false;
	}
	if (!ok)
	{
		g_rewind.failed = true;
		g_rewind.failed_why = "Rewind: off for this game (a kept state could not be loaded)";
		g_rewind.size = 0;
		RewindClear();
		OrbisLog("[emu] rewind: a kept state could not be loaded: off for this game");
		Osd("%s", fe::T(g_rewind.failed_why));
	}
}
} // namespace

FrameResult RunFrame()
{
	if (!g.loaded)
		return FrameResult::Quit;

	ps5input::Poll();
	const ps5input::PadState& p1 = ps5input::Pad(0);
	const uint32_t raw = p1.buttons;
	const uint32_t physical = p1.raw_buttons;
	if (g.wait_release)
	{
		g.wait_release = physical != 0;
		g.prev_p1 = raw; // never pass a menu button through as a new game button
	}
	const uint32_t pressed = raw & ~g.prev_p1;
	const uint32_t pressed_physical = pressed & physical;
	g.prev_p1 = raw;
	const fe::Settings& bindings = fe::Config();
	if (!g.wait_release && fe::shortcuts::JustPressed(physical, pressed_physical, bindings.shortcut_pause))
	{
		if (g_net.armed)
			Net().Pause(true); // 2.12: every console waits while this one is in its pause menu
		return FrameResult::OpenMenu;
	}
	if (!g.wait_release && fe::shortcuts::JustPressed(physical, pressed_physical, bindings.shortcut_list))
		return FrameResult::BackToList;
	if (!g.wait_release && fe::shortcuts::JustPressed(physical, pressed_physical, bindings.shortcut_cheats))
	{
		if (!g_net.armed)
			return FrameResult::OpenCheats;
		Osd("%s", fe::T("Netplay: cheats are off"));
	}

	// L2 + D-pad: quick save / load / slot (the D-pad doesn't reach the game while L2 is held)
	fe::Settings& cfg = fe::Config();
	const bool l2 = (p1.raw_buttons & SCE_PAD_BUTTON_L2) != 0;
	if (l2)
	{
		if (pressed & SCE_PAD_BUTTON_UP)
			Osd(fe::T(SaveState(cfg.state_slot) ? "State saved to slot %d" : "Could not save slot %d"), cfg.state_slot);
		else if (pressed & SCE_PAD_BUTTON_DOWN)
		{
			const bool refused = LoadStateRefused(); // RetroAchievements' hardcore mode (LoadState logs the refusal)
			const bool loaded = LoadState(cfg.state_slot);
			if (refused && g_net.armed && !ra::HardcoreActive())
				Osd("%s", fe::T("Netplay: only the host can load a state"));
			else if (refused)
				Osd("%s", fe::T("Hardcore mode: loading states is off"));
			else
				Osd(fe::T(loaded ? "State loaded from slot %d" : "Slot %d is empty"), cfg.state_slot);
		}
		else if (pressed & (SCE_PAD_BUTTON_LEFT | SCE_PAD_BUTTON_RIGHT))
		{
			cfg.state_slot = (cfg.state_slot + ((pressed & SCE_PAD_BUTTON_RIGHT) ? 1 : 9)) % 10;
			Osd(fe::T(StateExists(cfg.state_slot) ? "State slot: %d (used)" : "State slot: %d (empty)"), cfg.state_slot);
		}
	}

	// R2: fast forward (2.12: not during netplay: every console runs at the same pace). 2.13 (snes9xPS5#5): Settings, Fast
	// forward: Off (the default), Hold R2 (as before) or Toggle R2: R2 pressed and let go turns it on, the same again
	// off; not when R2 was part of a shortcut set to a chord with it (R2 + L3, R2 + Triangle) meanwhile
	const bool r2 = (physical & SCE_PAD_BUTTON_R2) != 0;
	bool r2_chord = false;
	for (const int s : {bindings.shortcut_pause, bindings.shortcut_list, bindings.shortcut_cheats, bindings.shortcut_rewind})
		r2_chord = r2_chord || (fe::shortcuts::Valid(s) && (fe::shortcuts::kChoices[s].buttons & SCE_PAD_BUTTON_R2) &&
			fe::shortcuts::Held(physical, s));
	if (cfg.fast_forward != 2 || g_net.armed || g.wait_release)
	{
		g.ff_on = g.ff_on && cfg.fast_forward == 2 && !g_net.armed;
		g.r2_alone = false;
	}
	else if (r2)
		g.r2_alone = ((pressed_physical & SCE_PAD_BUTTON_R2) || g.r2_alone) && !r2_chord;
	else if (g.r2_alone)
	{
		g.r2_alone = false;
		g.ff_on = !g.ff_on;
		Osd("%s", fe::T(g.ff_on ? "Fast forward: on" : "Fast forward: off"));
	}
	g.fast_forward = !g_net.armed && (cfg.fast_forward == 1 ? r2 : cfg.fast_forward == 2 && g.ff_on);

	// Multitap only when a third controller shows up (2.12: during netplay, as the session has it)
	const bool want_tap = ps5input::Pad(2).connected || ps5input::Pad(3).connected;
	if (want_tap != g.multitap && !g_net.armed)
		SetControllers(want_tap);

	netplay::Pad net_pads[netplay::kMaxPlayers] = {};
	for (int p = 0; p < ps5input::kMaxPads; p++)
	{
		const ps5input::PadState& ps = ps5input::Pad(p);
		uint32_t b = ps.connected ? ps.buttons : 0;
		if (p == 0 && g.wait_release)
			b = 0;
		if (p == 0 && l2)
			b &= ~uint32_t(SCE_PAD_BUTTON_UP | SCE_PAD_BUTTON_DOWN | SCE_PAD_BUTTON_LEFT | SCE_PAD_BUTTON_RIGHT);
		if (p == 0)
		{
			// Keep active shortcut chord buttons out of SNES button reports.
			if (fe::shortcuts::Held(physical, bindings.shortcut_pause))
				b &= ~fe::shortcuts::kChoices[bindings.shortcut_pause].buttons;
			if (fe::shortcuts::Held(physical, bindings.shortcut_list))
				b &= ~fe::shortcuts::kChoices[bindings.shortcut_list].buttons;
			if (fe::shortcuts::Held(physical, bindings.shortcut_cheats))
				b &= ~fe::shortcuts::kChoices[bindings.shortcut_cheats].buttons;
			if (fe::shortcuts::Held(physical, bindings.shortcut_rewind) && RewindAllowed()) // 2.13: when rewind can be used
				b &= ~fe::shortcuts::kChoices[bindings.shortcut_rewind].buttons;
		}
		if (g_net.armed)
		{
			// 2.12: this console's players 1 to n go to the session, as SNES buttons
			if (p < netplay::kMaxPlayers)
				for (int i = 0; i < B_COUNT; i++)
					if (b & kPadFor[i])
						net_pads[p] |= netplay::Pad(1u << i);
			continue;
		}
		for (int i = 0; i < B_COUNT; i++)
			S9xReportButton(MakeId(p, i), (b & kPadFor[i]) != 0);
	}

	if (g_net.armed)
		return NetFrame(net_pads);

	IPPU.RenderThisFrame = !g.fast_forward || (g.frame % 4) == 0;
	// 2.13: rewind: the Rewind shortcut held goes back a frame; else the state before this frame is kept
	const bool rewinding = RewindAllowed() && !g_rewind.cur.empty() && !g.wait_release &&
		fe::shortcuts::Held(physical, bindings.shortcut_rewind);
	if (g_rewind.was_rewinding && !rewinding)
		ra::OnReset(); // the achievements start over from where the rewind left the game (no progress from frames run again)
	g_rewind.was_rewinding = rewinding;
	if (cfg.rewind && !g_rewind.told && !g.wait_release && !g_net.armed && RewindOffForGame() &&
		fe::shortcuts::JustPressed(physical, pressed_physical, bindings.shortcut_rewind))
	{
		g_rewind.told = true;
		Osd("%s", fe::T(Settings.BS ? "Rewind: off for this game (Satellaview broadcasts are not part of its state)" :
			(Settings.MSU1 && S9xMSU1PackUsed()) ? "Rewind: off for this game (its MSU-1 files are in a .msu1 pack)" :
			g_rewind.failed_why ? g_rewind.failed_why : "Rewind: off for this game (not enough memory)"));
	}
	if (rewinding || g.fast_forward || cfg.run_ahead <= 0)
		g_ahead.over = 0; // frames not run ahead (a rewind, fast forward, the setting off) break a run of slow ones
	if (rewinding)
	{
		RewindStep();
		IPPU.RenderThisFrame = TRUE;
	}
	else if (RewindAllowed())
		RewindPush();
	else if (g_rewind.size)
	{
		g_rewind.size = 0; // turned off (or hardcore came, or netplay): what was kept is let go
		RewindClear();
	}
	// 2.13: run-ahead (not while fast forwarding: frames are dropped then anyway; not going back)
	const int ahead = g.fast_forward || rewinding ? 0 : cfg.run_ahead;
	const bool ran_ahead = ahead > 0 && RunAhead(ahead);
	if (!ran_ahead)
	{
		ScopedFlag back(g_rewind.active, rewinding);
		S9xMainLoop();
	}
	// 2.11: every emulated frame, drawn or not (fast forward), goes through RetroAchievements; then the answers that came
	// (2.13: not a frame run again going back: it would count its hits twice)
	if (!rewinding)
		ra::Frame();
	ra::Pump();
	g.frame++;
	if (g.frame == 1)
		StartStep("running");
	// A cheat added to the file while the game runs is picked up within a few seconds: one stat a second, no search.
	if (g.frame % 60 == 0 && SyncCheatsFromFile(false))
		Osd(fe::T("Cheats updated: %d"), CheatCount());
	if (g.frame == 60 || g.frame == 240 || g.frame % 3600 == 0)
		OrbisLog("[emu] frame %u: audio queued %d, underruns %llu, shader %.1f ms", g.frame, ps5audio::Queued(),
			(unsigned long long)ps5audio::Underruns(), ps5video::TakeShaderMs());

	if (!g.fast_forward && !Settings.Mute && ps5audio::Available())
	{
		if (IsPal())
			WaitAudioBelow(ps5audio::kCapacity / 2);
		else if (ps5audio::Queued() > ps5audio::kCapacity * 3 / 4)
			WaitAudioBelow(ps5audio::kCapacity / 2);
	}
	else if (!g.fast_forward && IsPal())
	{
		// muted PAL game, or no sound output: pace on the clock instead
		static double next = 0;
		const double now = Now();
		if (next < now - 0.1)
			next = now;
		next += 0.02;
		if (next > now)
			usleep(useconds_t((next - now) * 1e6));
	}

	if (g.quit)
		return FrameResult::Quit;
	return FrameResult::Continue;
}

// ---- 2.12: netplay ---------------------------------------------------------------------------------------------
static bool NetStart(bool host, const std::string& address, uint16_t port, int players)
{
	g_net.error.clear();
	g_net.error_arg.clear();
	const std::string refused = NetplayRefusal();
	if (!refused.empty())
	{
		g_net.error = refused;
		return false;
	}
	players = std::max(1, std::min(netplay::kMaxPlayers, players));
	if (g_net.armed)
	{
		g_net.error = "Disconnect first.";
		return false;
	}
	g_net.screenshots = Settings.SnapshotScreenshots;
	g_net.cheats = Cheat.enabled;
	g_net.superfx = Settings.SuperFXClockMultiplier;
	g_net.overclock = Settings.OverclockMode;
	g_net.overclock_lines = Settings.OverclockExtraScanlines;
	auto undo = [] {
		Settings.SnapshotScreenshots = g_net.screenshots;
		Settings.SuperFXClockMultiplier = g_net.superfx;
		Settings.OverclockMode = g_net.overclock;
		Settings.OverclockExtraScanlines = g_net.overclock_lines;
		if (g_net.cheats && !Cheat.enabled)
			S9xCheatsEnable();
		netplay::State().swap(g_net.offline);
	};
	Settings.SnapshotScreenshots = FALSE; // a state's picture isn't the game
	if (Cheat.enabled)
		S9xCheatsDisable(); // the game's own bytes back (a cheat on one console only would set them apart)
	try
	{
		const uint32 size = S9xFreezeSize();
		if (!size || size > netplay::kMaxState)
		{
			g_net.error = "This game's state is unavailable or too large for netplay.";
			undo();
			return false;
		}
		g_net.state_size = size;
		if (size + kNetTail > netplay::kMaxState)
		{
			g_net.error = "This game's state is unavailable or too large for netplay.";
			undo();
			return false;
		}
		// a game whose state doesn't come back exactly can't be kept the same on two consoles (both ways of loading)
		netplay::State a, b, c;
		const bool same = NetSave(a) && NetLoad(a) && NetSave(b) && NetLoad(a, true) && NetSave(c) &&
			StateHash(a) == StateHash(b) && StateHash(a) == StateHash(c);
		if (!same)
		{
			if (!a.empty())
				NetLoad(a);
			g_net.error = "This game does not restore its state exactly: it can't be played over the network.";
			undo();
			return false;
		}
		if (!host)
			g_net.offline.swap(a); // put back after the session
	}
	catch (const std::bad_alloc&)
	{
		g_net.error = "Not enough memory for netplay.";
		undo();
		return false;
	}
	const std::string identity = NetIdentity();
	const bool ok = host ? Net().Host(port, identity, players, NetSettings()) : Net().Join(address, port, identity, players);
	if (!ok)
	{
		g_net.error = Net().GetStatus().error;
		g_net.error_arg = Net().GetStatus().error_arg;
		Net().Stop();
		if (!host && !g_net.offline.empty())
			NetLoad(g_net.offline);
		undo();
		return false;
	}
	g_net.armed = true;
	g_rewind = Rewind(); // 2.13: nothing to go back to from a session (and nothing kept during it)
	g_net.host = host;
	g_net.local = players;
	g_net.event = Net().GetStatus().event;
	g_net.phase = Net().GetStatus().phase;
	g_net.wait_since = 0;
	g_net.wait_logged = false;
	g_net.waits = 0;
	Net().Pause(true); // the menu that started it is open
	std::string shown = identity;
	std::replace(shown.begin(), shown.end(), '\n', ' ');
	OrbisLog("[netplay] %s, %d player(s) here; identity: %s", host ? "hosting" : "joining", players, shown.c_str());
	return true;
}

bool NetplayHost(uint16_t port, int players)
{
	return NetStart(true, "", port, players);
}

bool NetplayJoin(const std::string& address, uint16_t port, int players)
{
	return NetStart(false, address, port, players);
}

void NetplayStop()
{
	if (!g_net.armed)
	{
		Net().Stop();
		return;
	}
	{
		// the session's counts (a session that failed writes no "disconnected" line of its own)
		const netplay::Status& st = Net().GetStatus();
		const unsigned long long rollbacks = st.rollbacks, replayed = st.replayed, resyncs = st.resyncs;
		Net().Stop();
		OrbisLog("[netplay] the session: %llu rollback(s), %llu frame(s) replayed, %llu resync(s), %llu frame(s) shown again "
				 "while waiting", rollbacks, replayed, resyncs, (unsigned long long)g_net.waits);
	}
	g_net.armed = false;
	g_net.phase = netplay::Phase::Off;
	if (!g_net.host && !g_net.offline.empty())
	{
		// a console that joined: its own game as it was before the session (and its battery save, untouched)
		bool ok = false;
		try
		{
			ok = NetLoad(g_net.offline);
		}
		catch (const std::bad_alloc&)
		{
		}
		if (ok)
			OrbisLog("[netplay] this console's game is back as it was before the session");
		else
		{
			g_net.restore_failed = true;
			g_net.error = "Your game could not be put back after netplay: close it and open it again.";
			OrbisLog("[netplay] this console's game could not be put back: no battery save until it is opened again");
		}
	}
	netplay::State().swap(g_net.offline);
	Settings.SnapshotScreenshots = g_net.screenshots;
	Settings.SuperFXClockMultiplier = g_net.superfx;
	Settings.OverclockMode = g_net.overclock;
	Settings.OverclockExtraScanlines = g_net.overclock_lines;
	ra::OnReset(); // the achievements (paused during the session) start over from the game as it is now
	if (g_net.cheats && !Cheat.enabled && !ra::HardcoreActive())
		S9xCheatsEnable();
	SetControllers(ps5input::Pad(2).connected || ps5input::Pad(3).connected);
	g.wait_release = true;
	g_net.wait_since = 0;
	g_net.wait_logged = false;
	ps5video::InvalidateSnes();
}

bool RunAheadOffForGame()
{
	return g.loaded && g_ahead.off;
}

bool RewindOffForGame()
{
	return g.loaded && (g_rewind.failed || (Settings.MSU1 && S9xMSU1PackUsed()) || Settings.BS);
}

bool NetplayActive()
{
	return g_net.armed;
}

bool NetplayIsHost()
{
	return g_net.armed && g_net.host;
}

const netplay::Status& NetplayStatus()
{
	return Net().GetStatus();
}

std::string NetplayError()
{
	if (g_net.error.empty())
		return "";
	// a setting the host refused by its identity key: named as the player knows it
	static const struct
	{
		const char* key;
		const char* label;
	} kLabels[] = {
		{"region", "the region (PAL or NTSC)"},
		{"interpolation", "sound interpolation (snes9x.conf)"},
		{"vram_access", "VRAM access (snes9x.conf)"},
		{"echo_buffer", "separate echo buffer (snes9x.conf)"},
		{"hdma_timing", "HDMA timing (snes9x.conf)"},
		{"game_hacks", "game-specific fixes (snes9x.conf)"},
		{"cpu_timing", "CPU timing or overclock (snes9x.conf)"},
		{"gsu_cycles", "Super FX cycle mode (snes9x.conf)"},
		{"up_and_down", "Up + Down at once (snes9x.conf)"},
		{"sprites_per_line", "sprites per line (snes9x.conf)"},
		{"memory_map", "the ROM's memory map (snes9x.conf)"},
		{"msu1", "MSU-1 (the game's .msu files)"},
	};
	const char* arg = g_net.error_arg.c_str();
	for (const auto& l : kLabels)
		if (g_net.error_arg == l.key)
			arg = l.label;
	char text[512];
	snprintf(text, sizeof(text), fe::T(g_net.error.c_str()), fe::T(arg));
	return text;
}

void NetplayPoll()
{
	if (!g_net.armed)
		return;
	Net().Poll();
	NetCheck();
}

std::string NetplayRefusal()
{
	if (!g.loaded)
		return "Load a game first.";
	if (g_net.armed)
		return "";
	if (g_net.restore_failed)
		return "Your game could not be put back after netplay: close it and open it again.";
	if (ra::HardcoreActive())
		return "Hardcore mode is on: turn it off in the pause menu to play over the network.";
	if (Settings.SRTC || Settings.SPC7110RTC)
		return "This game has a clock chip (it reads the console's time): it can't be played over the network.";
	return "";
}

std::string NetplayLocalAddress()
{
	// the console's own answer first (libSceNetCtl: the IP address it got), else the address it goes out on (no packet
	// is sent: a UDP socket's connect only picks the route)
	sceNetCtlInit(); // already done by the covers' code most of the time (an error then, harmless)
	char info[1024] = {}; // the union SceNetCtlInfo, with room to spare
	in_addr probe = {};
	if (sceNetCtlGetInfo(SCE_NET_CTL_INFO_IP_ADDRESS, info) == 0)
	{
		info[15] = 0;
		if (inet_pton(AF_INET, info, &probe) == 1 && probe.s_addr != htonl(INADDR_ANY))
			return info;
	}
	const int fd = socket(AF_INET, SOCK_DGRAM, 0);
	if (fd < 0)
		return "";
	sockaddr_in to = {};
	to.sin_family = AF_INET;
	to.sin_port = htons(53);
	inet_pton(AF_INET, "192.0.2.1", &to.sin_addr); // TEST-NET-1: never answered, only routed
	std::string out;
	if (connect(fd, reinterpret_cast<sockaddr*>(&to), sizeof(to)) == 0)
	{
		sockaddr_in me = {};
		socklen_t size = sizeof(me);
		char ip[INET_ADDRSTRLEN] = "";
		if (getsockname(fd, reinterpret_cast<sockaddr*>(&me), &size) == 0 && me.sin_addr.s_addr != htonl(INADDR_ANY) &&
			inet_ntop(AF_INET, &me.sin_addr, ip, sizeof(ip)))
			out = ip;
	}
	close(fd);
	return out;
}
} // namespace emu
