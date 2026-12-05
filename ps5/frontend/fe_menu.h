// Snes9x PS5 frontend: the game list and the menus, drawn on the 1920x1080 surface.
// SPDX-License-Identifier: MIT
#pragma once

#include <string>

namespace fe
{
// The ROM browser. Returns the chosen file, or "" when the user picks "quit" (OPTIONS).
std::string RomBrowser();

enum class PauseAction
{
	Resume,
	BackToList,
	Quit,
};
// The in-game menu, over the paused picture.
PauseAction PauseMenu();

// In-game cheat list (single-code/group toggle, all on/off), and controller shortcut configuration.
void CheatMenu();
void ShortcutMenu();

// The settings screen (Triangle on the shelf).
void SettingsMenu();

// Settings > Network shares: the SMB and NFS shares games are read from (fe_netscreen.cpp).
void NetworkMenu();

// 2.11: Settings, RetroAchievements (log in / out, hardcore mode), its row's value, and the pause menu's Achievements
// list (fe_ramenu.cpp)
void RetroAchievementsMenu();
std::string RetroAchievementsValue();
void AchievementsMenu();

// Shows a message box until Cross / Circle is pressed (errors such as a ROM that won't load).
void MessageBox(const std::string& title, const std::string& text);
// 2.12: the pause menu's Netplay screen: host a game or join one, the players, disconnect (fe_netplay.h)
void NetplayMenu();
} // namespace fe
