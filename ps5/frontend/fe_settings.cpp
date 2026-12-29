// Snes9x PS5 frontend: settings file.
// SPDX-License-Identifier: MIT

#include "fe_settings.h"
#include "fe_shortcuts.h"
#include "ProsperoVideo.h"

#include "OrbisPaths.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <unistd.h>

namespace fe
{
namespace
{
std::string IniPath()
{
	return OrbisRoot() + "/snes9x-ps5.ini";
}

int Clamp(int v, int lo, int hi)
{
	return v < lo ? lo : (v > hi ? hi : v);
}

constexpr int kShaderCount = 13; // ps5crt::Shader::Count
} // namespace

Settings& Config()
{
	static Settings s;
	return s;
}

void Settings::Load()
{
	// off by default (2.6.1); the host tests turn the default on (orbis_paths.cpp reads the same variable)
	if (const char* d = getenv("SNES9X_LOGS_DEFAULT"))
		debug_logs = atoi(d) != 0;
	FILE* f = fopen(IniPath().c_str(), "r");
	if (!f)
		return;
	char line[1024];
	while (fgets(line, sizeof(line), f))
	{
		line[strcspn(line, "\r\n")] = 0;
		char* eq = strchr(line, '=');
		if (!eq || line[0] == '#' || line[0] == ';')
			continue;
		*eq = 0;
		const std::string key = line;
		const char* val = eq + 1;
		if (key == "shader")
			shader = Clamp(atoi(val), 0, kShaderCount - 1);
		else if (key == "aspect")
			aspect = Clamp(atoi(val), 0, int(ps5video::Aspect::Count) - 1);
		else if (key == "border")
			border = Clamp(atoi(val), 0, 2);
		else if (key == "border_download")
			border_download = atoi(val) != 0;
		else if (key == "scanlines")
			scanlines = atoi(val) != 0;
		else if (key == "smooth")
			smooth = atoi(val) != 0;
		else if (key == "show_fps")
			show_fps = atoi(val) != 0;
		else if (key == "audio")
			audio = atoi(val) != 0;
		else if (key == "state_slot")
			state_slot = Clamp(atoi(val), 0, 9);
		else if (key == "shortcut_pause")
			shortcut_pause = Clamp(atoi(val), 0, shortcuts::kCount - 1);
		else if (key == "shortcut_list")
			shortcut_list = Clamp(atoi(val), 0, shortcuts::kCount - 1);
		else if (key == "shortcut_cheats")
			shortcut_cheats = Clamp(atoi(val), 0, shortcuts::kCount - 1);
		else if (key == "shortcut_rewind")
			shortcut_rewind = Clamp(atoi(val), 0, shortcuts::kCount - 1);
		else if (key == "transparency")
			transparency = atoi(val) != 0;
		else if (key == "superfx_clock")
			superfx_clock = Clamp(atoi(val), 50, 400);
		else if (key == "run_ahead")
			run_ahead = Clamp(atoi(val), 0, 4);
		else if (key == "rewind")
			rewind = atoi(val) != 0;
		else if (key == "hd_mode7")
			hd_mode7 = atoi(val) != 0;
		else if (key == "cpu_overclock")
		{
			// one of the row's steps: the nearest one at or above (a value typed by hand)
			static const int steps[] = {0, 25, 50, 100, 200};
			const int v = Clamp(atoi(val), 0, 200);
			int i = 0;
			while (i < 4 && steps[i] < v)
				i++;
			cpu_overclock = steps[i];
		}
		else if (key == "fast_forward")
			fast_forward = Clamp(atoi(val), 0, 2);
		else if (key == "covers_download")
			covers_download = atoi(val) != 0;
		else if (key == "debug_logs")
			debug_logs = atoi(val) != 0;
		else if (key == "language")
			language = Clamp(atoi(val), 0, 4);
		else if (key == "last_dir")
			last_dir = val;
		else if (key == "last_rom")
			last_rom = val;
		else if (key == "last_tab")
			last_tab = Clamp(atoi(val), 0, 2);
		else if (key == "ra_hardcore")
			ra_hardcore = atoi(val) != 0;
		else if (key == "netplay_address")
			netplay_address = std::string(val).substr(0, 15);
		else if (key == "netplay_port")
			netplay_port = Clamp(atoi(val), 1, 65535);
		else if (key == "netplay_players")
			netplay_players = Clamp(atoi(val), 1, 4);
	}
	fclose(f);
	// If manually-edited ini values conflict, restore distinct, reachable defaults.
	if (shortcut_pause == shortcut_list || shortcut_pause == shortcut_cheats || shortcut_list == shortcut_cheats)
	{
		shortcut_pause = 0;
		shortcut_list = 3;
		shortcut_cheats = 1;
	}
	// 2.13: Rewind came after the others: on a chord one of them has, the first chord none of them has
	for (int i = 0; i < shortcuts::kCount &&
		 (shortcut_rewind == shortcut_pause || shortcut_rewind == shortcut_list || shortcut_rewind == shortcut_cheats); i++)
		shortcut_rewind = i;
	OrbisLog("[settings] loaded %s", IniPath().c_str());
}

void Settings::Save() const
{
	const std::string tmp = IniPath() + ".tmp";
	FILE* f = fopen(tmp.c_str(), "w");
	if (!f)
	{
		OrbisLog("[settings] can't write %s", tmp.c_str());
		return;
	}
	fprintf(f, "# Snes9x PS5\n");
	fprintf(f, "shader=%d\n", shader);
	fprintf(f, "aspect=%d\n", aspect);
	fprintf(f, "border=%d\n", border);
	fprintf(f, "border_download=%d\n", border_download ? 1 : 0);
	fprintf(f, "scanlines=%d\n", scanlines ? 1 : 0);
	fprintf(f, "smooth=%d\n", smooth ? 1 : 0);
	fprintf(f, "show_fps=%d\n", show_fps ? 1 : 0);
	fprintf(f, "audio=%d\n", audio ? 1 : 0);
	fprintf(f, "state_slot=%d\n", state_slot);
	fprintf(f, "shortcut_pause=%d\n", shortcut_pause);
	fprintf(f, "shortcut_list=%d\n", shortcut_list);
	fprintf(f, "shortcut_cheats=%d\n", shortcut_cheats);
	fprintf(f, "shortcut_rewind=%d\n", shortcut_rewind);
	fprintf(f, "transparency=%d\n", transparency ? 1 : 0);
	fprintf(f, "superfx_clock=%d\n", superfx_clock);
	fprintf(f, "run_ahead=%d\n", run_ahead);
	fprintf(f, "rewind=%d\n", rewind ? 1 : 0);
	fprintf(f, "hd_mode7=%d\n", hd_mode7 ? 1 : 0);
	fprintf(f, "cpu_overclock=%d\n", cpu_overclock);
	fprintf(f, "fast_forward=%d\n", fast_forward);
	fprintf(f, "covers_download=%d\n", covers_download ? 1 : 0);
	fprintf(f, "debug_logs=%d\n", debug_logs ? 1 : 0);
	fprintf(f, "language=%d\n", language);
	fprintf(f, "last_dir=%s\n", last_dir.c_str());
	fprintf(f, "last_rom=%s\n", last_rom.c_str());
	fprintf(f, "last_tab=%d\n", last_tab);
	fprintf(f, "ra_hardcore=%d\n", ra_hardcore ? 1 : 0);
	fprintf(f, "netplay_address=%s\n", netplay_address.c_str());
	fprintf(f, "netplay_port=%d\n", netplay_port);
	fprintf(f, "netplay_players=%d\n", netplay_players);
	bool ok = ferror(f) == 0;
	ok = fflush(f) == 0 && ok;
	ok = fsync(fileno(f)) == 0 && ok;
	ok = fclose(f) == 0 && ok;
	if (!ok || rename(tmp.c_str(), IniPath().c_str()) != 0)
	{
		remove(tmp.c_str());
		OrbisLog("[settings] can't save %s (disk full?)", IniPath().c_str());
	}
}
} // namespace fe
