// Snes9x PS5 frontend: settings kept in /data/snes9x/snes9x-ps5.ini (key=value lines).
// SPDX-License-Identifier: MIT
#pragma once

#include <string>

namespace fe
{
struct Settings
{
	int shader = 1; // ps5crt::Shader: CRT Easymode style unless another is picked (0 = Off)
	int aspect = 0; // ps5video::Aspect
	int border = 0; // art around the picture: 0 Off, 1 Auto (the game's own, else default), 2 Default frame
	bool border_download = true; // Auto also downloads the game's border from The Bezel Project (border_download=0 turns it off)
	bool scanlines = false; // with the shader Off
	bool smooth = false; // Smooth picture: bilinear filtering, with the shader Off, when the scale isn't whole
	bool show_fps = false;
	bool audio = true;
	int state_slot = 0; // 0..9
	int shortcut_pause = 0; // L3+R3 by default
	int shortcut_list = 3; // Touchpad+Options
	int shortcut_cheats = 1; // L2+R3
	int shortcut_rewind = 5; // 2.13: L2+Triangle, held
	bool transparency = true; // Snes9x "Transparency"
	int superfx_clock = 100; // % (Snes9x SuperFXClockMultiplier)
	// 2.13: run-ahead (RetroArch's Run-Ahead): 0 off, 1-4 frames run ahead of the one the game is on, the last one shown
	int run_ahead = 0;
	// 2.13: rewind (bsnes's): the game's state kept before every frame while on; the Rewind shortcut held goes back
	bool rewind = false;
	// 2.13: HD Mode 7: a Mode 7 frame drawn at twice the width and height, the plane sampled at every half pixel (gfx.cpp)
	bool hd_mode7 = false;
	// 2.13: CPU overclock (Snes9x's overclock by extra scanlines, upstream be512eab): lines added to every frame for the
	// CPU only, as a % of the frame's lines: 0 (off), 25, 50, 100 or 200
	int cpu_overclock = 0;
	// 2.13 (snes9xPS5#5): Settings, Fast forward with R2: 0 off (the default: a trigger touched by accident sped the game
	// up), 1 while R2 is held (as before 2.13), 2 R2 turns it on and off
	int fast_forward = 0;
	bool covers_download = true; // fetch box art from libretro-thumbnails
	bool debug_logs = false;     // boot.log and the others in /data/snes9x/logs (OrbisLogSetEnabled); off by default
	int language = 0;            // fe::Language: 0 English (the default), 1 Spanish, 2 Portuguese (Brazil), 3 French, 4 German
	std::string last_dir; // the browser reopens here
	std::string last_rom; // and puts the cursor on this file
	int last_tab = 0; // the shelf's tab (fe_tabs.h): 0 Internal, 1 USB, 2 Network
	// 2.11: RetroAchievements' hardcore mode (fe_ra.h), on unless the player turns it off, as RetroAchievements asks. It
	// changes nothing until a RetroAchievements account is logged in.
	bool ra_hardcore = true;
	// 2.12: netplay (fe_netplay.h): the host's address to join, the TCP port, and how many players this console brings
	std::string netplay_address;
	int netplay_port = 55435;
	int netplay_players = 1; // 1-4: this console's controllers 1 to n

	void Load();
	void Save() const;
};

Settings& Config();
} // namespace fe
