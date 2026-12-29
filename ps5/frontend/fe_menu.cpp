// Snes9x PS5 frontend: the game list and the menus.
//
// Everything is drawn on the CPU into the 1920x1080 surface with Snes9x's 8x10 font, scaled 3x-5x, and
// shown with ps5video::Present (which waits for vsync, so the menus run at 60 Hz).
//
// SPDX-License-Identifier: MIT

#include "fe_menu.h"

#include "fe_osk.h"

#include "fe_coverworker.h"
#include "fe_emu.h"
#include "fe_games.h"
#include "fe_i18n.h"
#include "fe_publicip.h"
#include "fe_ra.h"
#include "fe_shelf.h"
#include "fe_settings.h"
#include "fe_shortcuts.h"
#include "fe_text.h"
#include "fe_ui.h"

#include "netfs.h"

#include "OrbisPaths.h"
#include "ProsperoJailbreak.h"
#include "ProsperoPlaceText.h"
#include "ProsperoUpdate.h"
#include "ProsperoCrt.h"
#include "ProsperoInput.h"
#include "ProsperoSce.h"
#include "ProsperoVideo.h"

#include "snes9x.h"

#include <dirent.h>
#include <strings.h>
#include <sys/stat.h>

#include <algorithm>
#include <cstdarg>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <unistd.h>
#include <vector>

#ifndef SNES9X_PS5_VERSION
#define SNES9X_PS5_VERSION "dev"
#endif

namespace fe
{
using namespace ui;

namespace
{
using ps5video::Rgb;
std::string Fmt(const char* fmt, ...) __attribute__((format(printf, 1, 2)));
std::string Fmt(const char* fmt, ...)
{
	char buf[512];
	va_list ap;
	va_start(ap, fmt);
	vsnprintf(buf, sizeof(buf), fmt, ap);
	va_end(ap);
	return buf;
}

bool HasRomExtension(const char* name)
{
	static const char* const exts[] = {".sfc", ".smc", ".swc", ".fig", ".bs", ".st", ".zip", ".gz", ".7z", ".bin", ".mgd"};
	const size_t n = strlen(name);
	for (const char* e : exts)
	{
		const size_t m = strlen(e);
		if (n > m && strcasecmp(name + n - m, e) == 0)
			return true;
	}
	return false;
}

struct Entry
{
	std::string name; // shown
	std::string path; // full path
	bool dir = false;
};

std::vector<Entry> ListDir(const std::string& dir)
{
	std::vector<Entry> out;
	DIR* d = opendir(dir.c_str());
	if (!d)
		return out;
	while (dirent* e = readdir(d))
	{
		if (e->d_name[0] == '.')
			continue;
		Entry en;
		en.path = dir + "/" + e->d_name;
		en.dir = OrbisIsDir(en.path);
		if (!en.dir && !HasRomExtension(e->d_name))
			continue;
		en.name = e->d_name;
		if (!en.dir)
		{
			const size_t dot = en.name.find_last_of('.');
			if (dot != std::string::npos && dot > 0)
				en.name.resize(dot);
		}
		out.push_back(std::move(en));
	}
	closedir(d);
	std::sort(out.begin(), out.end(), [](const Entry& a, const Entry& b) {
		if (a.dir != b.dir)
			return a.dir;
		return strcasecmp(a.name.c_str(), b.name.c_str()) < 0;
	});
	return out;
}

std::string RootLabel(const std::string& root)
{
	if (root == OrbisDir("roms"))
		return std::string(T("Console")) + "  (" + root + ")";
	if (root.rfind("/mnt/usb", 0) == 0)
		return "USB " + root.substr(8, 1) + "  (" + root + ")";
	if (root.rfind("/smb/", 0) == 0 || root.rfind("/nfs/", 0) == 0)
		return Fmt(T("Network: %s"), root.substr(5).c_str()) + (root[1] == 's' ? "  (SMB)" : "  (NFS)");
	return root;
}

const char* YesNo(bool b)
{
	return T(b ? "On" : "Off");
}

// Settings::border: nothing, the game's own art from /data/snes9x/borders (else the pack's default, else the built-in
// frame), or the default frame only.
const char* BorderName(int b)
{
	switch (b)
	{
		case 1: return "Auto";
		case 2: return "Default frame";
		default: return "Off";
	}
}

// The settings shared by the game list (Triangle) and the pause menu. Returns true if 'idx' was a setting
// and 'dir' (-1/+1) changed it.
enum SettingRow
{
	S_SHADER,
	S_ASPECT,
	S_BORDER,
	S_SCANLINES,
	S_SMOOTH,
	S_FPS,
	S_AUDIO,
	S_TRANSPARENCY,
	S_SUPERFX,
	S_RUNAHEAD, // 2.13
	S_REWIND,   // 2.13
	S_FASTFORWARD, // 2.13 (snes9xPS5#5)
	S_HDMODE7,  // 2.13
	S_OVERCLOCK, // 2.13
	S_COVERS,
	S_LANGUAGE,
	S_DEBUGLOGS,
	S_UPDATES,
	S_COUNT
};

// ---- updates (ProsperoUpdate.h): the helper checks, downloads and installs; this screen shows it ----------------
struct UpdateView
{
	update::Status st;
	bool helper = false;
	double polled = -1;
};
UpdateView g_upd;

void PollUpdate(bool force)
{
	if (!force && Now() - g_upd.polled < 0.5)
		return;
	g_upd.polled = Now();
	std::string reply;
	g_upd.helper = jailbreak::UpdateRequest("status", reply) && update::Decode(reply, g_upd.st);
}

std::string UpdateValue()
{
	char buf[96];
	if (!g_upd.helper)
		return T("Needs the helper");
	const update::Status& st = g_upd.st;
	switch (st.phase)
	{
		case update::Phase::Checking: return T("Checking...");
		case update::Phase::UpToDate: return T("Up to date");
		case update::Phase::Available:
			snprintf(buf, sizeof(buf), T("Install %s (%.1f MB)"), st.latest.c_str(), st.size / 1048576.0);
			return buf;
		case update::Phase::Downloading:
			snprintf(buf, sizeof(buf), T("Downloading %d%%"), st.total ? int(st.done * 100 / st.total) : 0);
			return buf;
		case update::Phase::Installing:
			snprintf(buf, sizeof(buf), T("Installing %d/%d"), int(st.done), int(st.total));
			return buf;
		case update::Phase::Done: return T("Installed: restart");
		case update::Phase::Failed: return T("Failed: try again");
		default: return T("Check now");
	}
}

void UpdateAction()
{
	std::string reply;
	switch (g_upd.st.phase)
	{
		case update::Phase::Available: jailbreak::UpdateRequest("install", reply); break;
		case update::Phase::Checking:
		case update::Phase::Downloading:
		case update::Phase::Installing: break;
		case update::Phase::Done:
		{
			// the new build, opened in this one's place
			const char* path = "/data/homebrew/" SNES9X_TITLE_ID "/eboot.bin";
			OrbisLog("[update] restarting %s", path);
			Config().Save();
			OrbisLogClose();
			const int rc = sceSystemServiceLoadExec(path, nullptr);
			if (rc == 0)
				for (int i = 0; i < 100; i++)
					usleep(100 * 1000);
			OrbisLogOpen("boot-after-update");
			OrbisLog("[update] sceSystemServiceLoadExec(%s) -> %x: close the app and open it again", path, unsigned(rc));
			break;
		}
		default: jailbreak::UpdateRequest("check", reply); break;
	}
	PollUpdate(true);
}

// The Network shares row: how many shares are set up, and how many of them are connected.
std::string NetworkSummary()
{
	const std::vector<NetfsShareInfo> shares = netfs_shares();
	if (shares.empty())
		return T("None");
	int ready = 0;
	for (const NetfsShareInfo& i : shares)
		ready += i.state == NetfsState::Ready;
	return Fmt(T("%d of %d connected"), ready, int(shares.size()));
}

// The Download all borders row: what the helper is doing (borders/progress.txt), or what the last press asked for.
struct BorderAsk
{
	double at = -1000;
	int queued = 0;
} g_border_ask;

std::string BorderDownloadValue()
{
	const CoverProgress p = ReadBorderProgress();
	const double age = Now() - g_border_ask.at;
	if (p.valid && p.left > 0)
		return Fmt(T("%d left"), int(p.left));
	if (age < 6.0)
		return g_border_ask.queued > 0 ? Fmt(T("%d queued"), g_border_ask.queued) : std::string(T("Nothing to fetch"));
	if (g_border_ask.queued > 0 && !p.valid && age < 120.0)
		return T("Waiting for the helper");
	if (p.valid && p.fetched > 0)
		return Fmt(T("%d fetched"), int(p.fetched));
	return "";
}

std::string SettingLabel(int s)
{
	switch (s)
	{
		case S_SHADER: return T("Shader");
		case S_ASPECT: return T("Aspect ratio");
		case S_BORDER: return T("Border");
		case S_SCANLINES: return T("Scanlines (shader Off)");
		case S_SMOOTH: return T("Smooth picture (shader Off)");
		case S_FPS: return T("Show FPS");
		case S_AUDIO: return T("Sound");
		case S_TRANSPARENCY: return T("Transparency");
		case S_SUPERFX: return T("Super FX clock");
		case S_RUNAHEAD: return T("Run-ahead");
		case S_REWIND: return T("Rewind");
		case S_FASTFORWARD: return T("Fast forward");
		case S_HDMODE7: return T("HD Mode 7");
		case S_OVERCLOCK: return T("CPU overclock");
		case S_COVERS: return T("Download covers");
		case S_LANGUAGE: return T("Language");
		case S_DEBUGLOGS: return T("Debug logs");
		case S_UPDATES: return Fmt(T("Updates (this is %s)"), SNES9X_PS5_VERSION);
		default: return "";
	}
}

std::string SettingValue(int s)
{
	const Settings& c = Config();
	char buf[32];
	switch (s)
	{
		case S_SHADER: return T(ps5crt::Name(ps5crt::Shader(c.shader)));
		case S_ASPECT: return T(ps5video::AspectName(ps5video::Aspect(c.aspect)));
		case S_BORDER: return T(BorderName(c.border));
		case S_SCANLINES: return YesNo(c.scanlines);
		case S_SMOOTH: return YesNo(c.smooth);
		case S_FPS: return YesNo(c.show_fps);
		case S_AUDIO: return YesNo(c.audio);
		case S_TRANSPARENCY: return ra::HardcoreActive() ? T("On (hardcore mode)") : YesNo(c.transparency);
		case S_SUPERFX:
			if (ra::HardcoreActive() && c.superfx_clock < 100)
				return T("100% (hardcore mode)"); // 2.11 review: no underclock (a slow motion) in hardcore
			snprintf(buf, sizeof(buf), "%d%%", c.superfx_clock);
			return buf;
		case S_RUNAHEAD:
			if (c.run_ahead > 0 && emu::NetplayActive())
				return T("Off during netplay"); // every console runs the same frames
			if (c.run_ahead > 0 && emu::RunAheadOffForGame())
				return T("Off for this game");
			return c.run_ahead <= 0 ? T("Off") : c.run_ahead == 1 ? T("1 frame") : Fmt(T("%d frames"), c.run_ahead);
		case S_REWIND:
			if (c.rewind && ra::HardcoreActive())
				return T("Off in hardcore mode"); // RetroAchievements forbids it
			if (c.rewind && emu::NetplayActive())
				return T("Off during netplay");
			if (c.rewind && emu::RewindOffForGame())
				return T("Off for this game");
			return c.rewind ? Fmt(T("On (%s)"), T(shortcuts::Label(c.shortcut_rewind))) : std::string(T("Off"));
		case S_FASTFORWARD:
		{
			// 2.13 (snes9xPS5#5): off unless the player turns it on (a trigger touched by accident sped the game up)
			static const char* const kFastForward[] = {"Off", "Hold R2", "Toggle R2"};
			if (c.fast_forward > 0 && emu::NetplayActive())
				return T("Off during netplay"); // every console runs at the same pace
			return T(kFastForward[std::max(0, std::min(2, c.fast_forward))]);
		}
		case S_HDMODE7: return c.hd_mode7 ? "2x" : T("Off");
		case S_OVERCLOCK: return c.cpu_overclock <= 0 ? std::string(T("Off")) : Fmt("+%d%%", c.cpu_overclock);
		case S_COVERS: return YesNo(c.covers_download);
		case S_LANGUAGE: return LanguageName(c.language);
		case S_DEBUGLOGS: return YesNo(c.debug_logs);
		case S_UPDATES: return UpdateValue();
		default: return "";
	}
}

void ChangeSetting(int s, int dir)
{
	Settings& c = Config();
	const int n = int(ps5video::Aspect::Count);
	switch (s)
	{
		case S_SHADER:
		{
			const int ns = int(ps5crt::Shader::Count);
			c.shader = (c.shader + dir + ns) % ns;
			break;
		}
		case S_ASPECT: c.aspect = (c.aspect + dir + n) % n; break;
		case S_BORDER: c.border = (c.border + dir + 3) % 3; break;
		case S_SCANLINES: c.scanlines = !c.scanlines; break;
		case S_SMOOTH: c.smooth = !c.smooth; break;
		case S_FPS: c.show_fps = !c.show_fps; break;
		case S_AUDIO: c.audio = !c.audio; break;
		case S_TRANSPARENCY:
			if (!ra::HardcoreActive()) // RetroAchievements forbids it off in hardcore: the row is greyed
				c.transparency = !c.transparency;
			break;
		case S_COVERS: c.covers_download = !c.covers_download; break;
		case S_RUNAHEAD: c.run_ahead = (c.run_ahead + dir + 5) % 5; break;
		case S_REWIND: c.rewind = !c.rewind; break;
		case S_FASTFORWARD: c.fast_forward = (c.fast_forward + dir + 3) % 3; break;
		case S_HDMODE7: c.hd_mode7 = !c.hd_mode7; break;
		case S_OVERCLOCK:
		{
			static const int steps[] = {0, 25, 50, 100, 200};
			int i = 0;
			while (i < 4 && steps[i] < c.cpu_overclock)
				i++;
			c.cpu_overclock = steps[(i + dir + 5) % 5];
			break;
		}
		case S_LANGUAGE:
		{
			const int nl = int(Language::Count);
			c.language = (c.language + dir + nl) % nl;
			break;
		}
		case S_DEBUGLOGS:
			c.debug_logs = !c.debug_logs;
			OrbisLogSetEnabled(c.debug_logs); // at once: the line saying so is the last (or first) one written
			break;
		case S_SUPERFX:
		{
			static const int steps[] = {50, 75, 100, 150, 200, 250, 300, 400};
			int i = 0;
			while (i < 7 && steps[i] < c.superfx_clock)
				i++;
			i = std::max(ra::HardcoreActive() ? 2 : 0, std::min(7, i + dir)); // 2.11 review: 100% at least in hardcore
			c.superfx_clock = steps[i];
			break;
		}
	}
	emu::ApplySettings();
}

} // namespace

namespace
{
// 2.10 review: the helper's reason for an update that can't be installed, in the interface's language when it is one of
// ProsperoPlaceText.h's (the folder taken out of the English text and put into the translation); any other as it came.
std::string UpdateErrorText(const std::string& e)
{
	for (const char* t : placetext::kAll)
	{
		const std::string tmpl = t;
		const size_t at = tmpl.find("%s");
		const std::string head = tmpl.substr(0, at), tail = tmpl.substr(at + 2);
		if (e.size() > head.size() + tail.size() && e.compare(0, head.size(), head) == 0 &&
			e.compare(e.size() - tail.size(), tail.size(), tail) == 0)
		{
			char buf[1024];
			snprintf(buf, sizeof(buf), T(t), e.substr(head.size(), e.size() - head.size() - tail.size()).c_str());
			return buf;
		}
	}
	return e;
}

// The text in at most `lines` lines of max_px, cut between words; what doesn't fit ends the last line with "...".
std::vector<std::string> WrapText(const std::string& text, int scale, int max_px, int lines)
{
	std::vector<std::string> out;
	size_t at = 0;
	while (at < text.size() && int(out.size()) < lines)
	{
		while (at < text.size() && text[at] == ' ')
			at++;
		if (int(out.size()) == lines - 1)
		{
			out.push_back(FitText(text.substr(at), scale, max_px));
			break;
		}
		size_t end = at, best = std::string::npos;
		while (end <= text.size())
		{
			const size_t sp = text.find(' ', end);
			const size_t stop = sp == std::string::npos ? text.size() : sp;
			if (TextWidth(text.substr(at, stop - at).c_str(), scale) > max_px)
				break;
			best = stop;
			if (sp == std::string::npos)
				break;
			end = sp + 1;
		}
		if (best == std::string::npos) // one word longer than the line
		{
			out.push_back(FitText(text.substr(at), scale, max_px));
			break;
		}
		out.push_back(text.substr(at, best - at));
		at = best;
	}
	return out;
}
} // namespace

void SettingsMenu()
{
	NavReader nav;
	int sel = 0;
	for (;;)
	{
		PollUpdate(false);
		std::vector<Row> rows;
		for (int s = 0; s < S_COUNT; s++)
			rows.push_back({SettingLabel(s), SettingValue(s)});
		rows.push_back({T("Network shares"), NetworkSummary(), true, true});
		rows.push_back({T("Controller shortcuts"), ""});
		rows.push_back({T("Repair missing covers"), ""});
		rows.push_back({T("Download all borders"), BorderDownloadValue(), true, true});
		rows.push_back({"RetroAchievements", RetroAchievementsValue(), true, true});
		rows.push_back({T("Back"), ""});
		Header(T("Settings"));
		DrawOptionBox(T("Settings"), rows, sel, false);
		if (sel == S_UPDATES && g_upd.st.phase == update::Phase::Failed && !g_upd.st.error.empty())
		{
			// two lines (2.10 review: the folder-place reasons are about 1950 px at this size; the advice at their end
			// was cut off on one line)
			const std::vector<std::string> lines = WrapText(UpdateErrorText(g_upd.st.error), 2, W - 160, 2);
			ps5video::FillRect(0, H - 148, W, 68, kBg); // over the box's bottom edge, which the two lines would cross
			for (size_t i = 0; i < lines.size(); i++)
				DrawText(80, H - 142 + int(i) * 30, lines[i].c_str(), 2, kAccent);
		}
		else if (sel == S_UPDATES && !g_upd.helper)
			DrawText(80, H - 130, FitText(T("Updates are downloaded by the helper: send the payload, then open Settings again."), 2, W - 160).c_str(), 2, kDim);
		Footer((std::string(icon::Cross) + " " + T("Toggle") + "     " + icon::DpadLeftRight + " " + T("Adjust") + "     " + icon::Circle + " " + T("Back")).c_str());
		Present();

		const Nav n = nav.Read();
		const int count = int(rows.size());
		if (n.up)
			sel = (sel + count - 1) % count;
		if (n.down)
			sel = (sel + 1) % count;
		if (sel == S_UPDATES)
		{
			if (n.ok)
				UpdateAction();
		}
		else if (sel < S_COUNT && (n.left || n.right || n.ok))
			ChangeSetting(sel, n.left ? -1 : 1);
		if (n.ok && sel == S_COUNT)
		{
			NetworkMenu();
			nav = NavReader();
		}
		if (n.ok && sel == S_COUNT + 1)
		{
			ShortcutMenu();
			nav = NavReader();
		}
		if (n.ok && sel == S_COUNT + 2)
		{
			const int count = RepairMissingCovers();
			OrbisLog("[settings] queued %d missing covers for retry", count);
			nav = NavReader();
		}
		if (n.ok && sel == S_COUNT + 3)
		{
			g_border_ask.queued = DownloadBorders();
			g_border_ask.at = Now();
		}
		if (n.ok && sel == S_COUNT + 4)
		{
			RetroAchievementsMenu();
			nav = NavReader();
		}
		if (n.back || n.options || (n.ok && sel == S_COUNT + 5))
		{
			Config().Save();
			return;
		}
	}
}

namespace
{
std::string DirTitle(const std::string& dir)
{
	return dir.empty() ? T("Choose where your games are") : dir;
}
} // namespace

// =========================================================================================================
std::string RomBrowser()
{
	Settings& cfg = Config();
	NavReader nav;

	std::vector<std::string> roots = RomRoots();
	std::string dir;
	// Reopen the last folder if it is still there and under one of the roots.
	if (!cfg.last_dir.empty() && OrbisIsDir(cfg.last_dir))
	{
		for (const std::string& r : roots)
			if (cfg.last_dir.rfind(r, 0) == 0)
				dir = cfg.last_dir;
	}
	if (dir.empty() && roots.size() == 1)
		dir = roots[0];

	std::vector<Entry> list;
	int sel = 0, top = 0;
	auto reload = [&](const std::string& select_path) {
		roots = RomRoots();
		if (dir.empty())
		{
			list.clear();
			for (const std::string& r : roots)
				list.push_back({RootLabel(r), r, true});
		}
		else
			list = ListDir(dir);
		sel = 0;
		for (size_t i = 0; i < list.size(); i++)
			if (list[i].path == select_path)
				sel = int(i);
		top = 0;
	};
	reload(cfg.last_rom);

	const int scale = 3;
	const int row_h = 42;
	const int list_y = 190;
	const int rows_visible = (H - 100 - list_y) / row_h;
	double next_rescan = Now() + 3.0;

	for (;;)
	{
		// USB drives come and go: look again every few seconds while on the root list.
		if (dir.empty() && Now() >= next_rescan)
		{
			const std::string keep = list.empty() ? "" : list[sel].path;
			reload(keep);
			next_rescan = Now() + 3.0;
		}

		Header(DirTitle(dir).c_str());
		if (list.empty())
		{
			const char* lines[] = {
				T("No games found here."),
				"",
				T("Copy your SNES ROMs (.sfc .smc .swc .fig .bs .zip .7z) to:"),
				"    /data/snes9x/roms",
				T("or, on a USB drive, to the folder  snes9x/roms"),
				"",
				T("Games on a NAS or PC?  Triangle (Settings), then Network shares."),
			};
			int y = 330;
			for (const char* l : lines)
			{
				DrawText(160, y, FitText(l, 4, W - 320).c_str(), 4, kText);
				y += 60;
			}
		}
		else
		{
			if (sel < top)
				top = sel;
			if (sel >= top + rows_visible)
				top = sel - rows_visible + 1;
			for (int i = 0; i < rows_visible && top + i < int(list.size()); i++)
			{
				const Entry& e = list[top + i];
				const int y = list_y + i * row_h;
				if (top + i == sel)
					ps5video::FillRect(60, y - 6, W - 140, row_h, kSel);
				const std::string label = (e.dir ? "> " : "  ") + e.name;
				DrawText(80, y, FitText(label, scale, W - 260).c_str(), scale, e.dir ? kFolder : kText);
			}
			// scrollbar
			if (int(list.size()) > rows_visible)
			{
				const int track = rows_visible * row_h;
				const int thumb = std::max(30, track * rows_visible / int(list.size()));
				const int ty = list_y + (track - thumb) * top / std::max(1, int(list.size()) - rows_visible);
				ps5video::FillRect(W - 60, list_y, 8, track, kPanel);
				ps5video::FillRect(W - 60, ty, 8, thumb, kAccent);
			}
			char count[64];
			snprintf(count, sizeof(count), "%d / %d", sel + 1, int(list.size()));
			DrawText(W - 80 - TextWidth(count, 3), 104, count, 3, kDim);
		}
		Footer((std::string(icon::Cross) + " " + T("Open") + "     " + icon::Circle + " " + T("Back") + "     " + icon::Triangle + " " + T("Settings") + "     " + icon::Options + " " + T("Quit") + "     " + icon::L1 + " " + icon::R1 + " " + T("Page")).c_str());
		Present();

		const Nav n = nav.Read();
		const int count = int(list.size());
		if (count > 0)
		{
			if (n.up)
				sel = (sel + count - 1) % count;
			if (n.down)
				sel = (sel + 1) % count;
			if (n.pgup || n.left)
				sel = std::max(0, sel - rows_visible);
			if (n.pgdn || n.right)
				sel = std::min(count - 1, sel + rows_visible);
		}
		if (n.triangle)
		{
			SettingsMenu();
			nav = NavReader();
		}
		if (n.options)
			return "";
		if (n.back && !dir.empty())
		{
			// up one level, or back to the list of drives
			bool at_root = false;
			for (const std::string& r : roots)
				at_root |= (dir == r);
			const std::string from = dir;
			if (at_root)
				dir = roots.size() == 1 ? dir : "";
			else
				dir = dir.substr(0, dir.find_last_of('/'));
			if (dir != from)
				reload(from);
		}
		if (n.ok && count > 0)
		{
			const Entry e = list[sel];
			if (e.dir)
			{
				dir = e.path;
				reload("");
			}
			else
			{
				cfg.last_dir = dir;
				cfg.last_rom = e.path;
				cfg.Save();
				return e.path;
			}
		}
	}
}

PauseAction PauseMenu()
{
	Settings& cfg = Config();
	NavReader nav;
	int sel = 0;
	enum Item
	{
		I_RESUME,
		I_SAVE,
		I_LOAD,
		I_SLOT,
		I_CHEATS,
		I_SHORTCUTS,
		I_NETPLAY, // 2.12
		I_ACHIEVEMENTS, // 2.11: with a RetroAchievements account only
		I_HARDCORE, // 2.11: the same
		I_SET0, // the S_* settings follow (not Updates: Settings on the game list has it)
		I_RESET = I_SET0 + S_UPDATES,
		I_LIST,
		I_QUIT,
		I_COUNT
	};
	std::string toast;
	double toast_until = 0;
	bool logged = false;

	for (;;)
	{
		ra::Pump();
		// the paused game, darkened, under the box
		ps5video::FillRect(0, 0, W, H, Rgb(0, 0, 0));
		emu::RedrawLastFrame();
		ps5video::DarkenRect(0, 0, W, H);
		ps5video::DarkenRect(0, 0, W, H);

		// the rows shown: without a RetroAchievements account the menu is 2.10's
		// 2.11 review: not for a login the server refused (it counts as no account this session)
		const bool ra_rows = ra::AccountActive();
		const bool hardcore = ra::HardcoreActive();
		const bool net = emu::NetplayActive();      // 2.12: a netplay session
		const bool net_guest = net && !emu::NetplayIsHost(); // ... joined: only the host loads states or resets
		if (!logged) // what the menu shows, once each time it opens (the host tests read it)
			OrbisLog("[menu] pause menu (RetroAchievements rows: %s%s)", ra_rows ? "yes" : "no",
				!ra_rows ? "" : (ra::HardcoreSetting() ? (ra::SessionSoftcore() ? ", hardcore: on (next game)" : ", hardcore: on") : ", hardcore: off"));
		logged = true;
		std::vector<int> ids;
		for (int i = 0; i < I_COUNT; i++)
			if (ra_rows || (i != I_ACHIEVEMENTS && i != I_HARDCORE))
				ids.push_back(i);
		const int count = int(ids.size());
		sel = std::min(sel, count - 1);

		char slot[64];
		std::vector<Row> rows;
		for (int id : ids)
		{
			Row row;
			switch (id)
			{
				case I_RESUME: row = {T("Resume"), ""}; break;
				case I_SAVE:
					snprintf(slot, sizeof(slot), T("Save state (slot %d)"), cfg.state_slot);
					row = {slot, ""};
					break;
				case I_LOAD:
					snprintf(slot, sizeof(slot), T("Load state (slot %d)"), cfg.state_slot);
					// greyed in hardcore (and on a console that joined a netplay session), with the reason as its value
					row = {slot, hardcore ? T("Off in hardcore mode") : net_guest ? T("The host's only, during netplay") : "",
						!hardcore && !net_guest && emu::StateExists(cfg.state_slot), true};
					break;
				case I_SLOT:
					snprintf(slot, sizeof(slot), T(emu::StateExists(cfg.state_slot) ? "%d (used)" : "%d (empty)"), cfg.state_slot);
					row = {T("State slot"), slot};
					break;
				case I_CHEATS:
					row = {T("Cheat manager"), hardcore ? T("Off in hardcore mode") : net ? T("Off during netplay") : "",
						!hardcore && !net, true};
					break;
				case I_SHORTCUTS: row = {T("Controller shortcuts"), ""}; break;
				case I_NETPLAY:
				{
					const netplay::Status& st = emu::NetplayStatus();
					std::string v = T("Off");
					if (net && st.phase == netplay::Phase::Listening)
						v = T("Hosting");
					else if (net && emu::NetplayIsHost())
						v = Fmt(T("Hosting: %d players"), [&] { int n = 0; for (const auto& pl : st.players) n += pl.used; return n; }());
					else if (net && st.phase == netplay::Phase::Playing)
						v = Fmt(T("Player %d"), st.first_local + 1);
					else if (net)
						v = T("Connecting...");
					row = {T("Netplay"), v, true, true};
					break;
				}
				case I_ACHIEVEMENTS: row = {T("Achievements"), ra::GameSummary(), true, true}; break;
				case I_HARDCORE:
					// 2.11 second review: a game whose set came late is softcore whatever the setting: said here
					row = {T("Hardcore mode"), T(ra::HardcoreSetting() ? (ra::SessionSoftcore() ? "On (next game)" : "On") : "Off")};
					break;
				case I_RESET: row = {T("Reset game"), net_guest ? T("The host's only, during netplay") : "", !net_guest, true}; break;
				case I_LIST: row = {T("Back to the game list"), ""}; break;
				case I_QUIT: row = {T("Quit Snes9x"), ""}; break;
				default:
				{
					const int s = id - I_SET0;
					// 2.12: the Super FX clock is the host's during netplay; 2.13: the CPU overclock too
					const bool forced = (hardcore && (s == S_TRANSPARENCY || (s == S_SUPERFX && cfg.superfx_clock < 100))) ||
						(net && (s == S_SUPERFX || s == S_OVERCLOCK));
					row = {SettingLabel(s), SettingValue(s), !forced};
					break;
				}
			}
			rows.push_back(row);
		}

		DrawOptionBox(FitText(emu::GameName(), 5, 900).c_str(), rows, sel, true);
		if (!toast.empty() && Now() < toast_until)
		{
			toast = FitText(toast, 3, W - 200);
			const int tw = TextWidth(toast.c_str(), 3);
			ps5video::FillRect((W - tw) / 2 - 30, H - 110, tw + 60, 70, kSel);
			DrawText((W - tw) / 2, H - 90, toast.c_str(), 3, kText);
		}
		Present();

		const Nav n = nav.Read();
		if (n.up)
			sel = (sel + count - 1) % count;
		if (n.down)
			sel = (sel + 1) % count;
		if (n.back || n.options || n.menu)
			return PauseAction::Resume;

		const int id = ids[size_t(sel)];
		if (id == I_SLOT && (n.left || n.right || n.ok))
			cfg.state_slot = (cfg.state_slot + (n.left ? 9 : 1)) % 10;
		else if (id == I_HARDCORE && (n.left || n.right || n.ok) && net && !ra::HardcoreSetting())
		{
			toast = T("Netplay: hardcore mode stays off");
			toast_until = Now() + 2.5;
		}
		else if (id == I_HARDCORE && (n.left || n.right || n.ok))
		{
			const bool on = !ra::HardcoreSetting();
			const bool resets = on && ra::GameHasSet();
			std::string refused;
			if (!ra::SetHardcore(on, &refused)) // on: the game is reset (RetroAchievements' rule)
				toast = refused;
			else
				toast = T(on ? (resets ? "Hardcore mode on: the game was reset." : "Hardcore mode on.") : "Hardcore mode off.");
			toast_until = Now() + 3;
		}
		else if (id == I_SET0 + S_SUPERFX && net && (n.left || n.right || n.ok))
		{
			toast = T("Netplay: the host's Super FX clock applies");
			toast_until = Now() + 2.5;
		}
		else if (id == I_SET0 + S_OVERCLOCK && net && (n.left || n.right || n.ok))
		{
			toast = T("Netplay: the host's CPU overclock applies");
			toast_until = Now() + 2.5;
		}
		else if (id >= I_SET0 && id < I_SET0 + S_UPDATES && (n.left || n.right || n.ok))
		{
			if (id - I_SET0 == S_TRANSPARENCY && hardcore)
			{
				toast = T("Hardcore mode: Transparency stays on.");
				toast_until = Now() + 2.5;
			}
			ChangeSetting(id - I_SET0, n.left ? -1 : 1);
			cfg.Save();
		}
		else if (n.ok)
		{
			switch (id)
			{
				case I_RESUME: return PauseAction::Resume;
				case I_SAVE:
					toast = T(emu::SaveState(cfg.state_slot) ? "State saved." : "Could not save the state.");
					toast_until = Now() + 2.0;
					cfg.Save();
					break;
				case I_LOAD:
					if (emu::LoadStateRefused())
					{
						toast = T(hardcore ? "Hardcore mode: loading states is off" : "Netplay: only the host can load a state");
						toast_until = Now() + 2.5;
						break;
					}
					if (emu::LoadState(cfg.state_slot))
					{
						cfg.Save();
						emu::Osd(T("State loaded from slot %d"), cfg.state_slot);
						return PauseAction::Resume;
					}
					toast = T("This slot is empty.");
					toast_until = Now() + 2.0;
					break;
				case I_CHEATS:
					if (hardcore || net)
					{
						toast = T(hardcore ? "Hardcore mode: cheats are off" : "Netplay: cheats are off");
						toast_until = Now() + 2.5;
						break;
					}
					CheatMenu();
					nav = NavReader();
					break;
				case I_SHORTCUTS:
					ShortcutMenu();
					nav = NavReader();
					break;
				case I_NETPLAY:
					NetplayMenu();
					nav = NavReader();
					break;
				case I_ACHIEVEMENTS:
					AchievementsMenu();
					nav = NavReader();
					break;
				case I_RESET:
					if (net_guest)
					{
						toast = T("Netplay: only the host can reset the game");
						toast_until = Now() + 2.5;
						break;
					}
					emu::Reset();
					return PauseAction::Resume;
				case I_LIST: return PauseAction::BackToList;
				case I_QUIT: return PauseAction::Quit;
				default: break;
			}
		}
	}
}


// 2.12: the Netplay screen (pause menu). Every console loads the same game; one hosts, the others join it with its
// address and port; each says how many of its controllers play.
void NetplayMenu()
{
	Settings& cfg = Config();
	NavReader nav;
	int sel = 0;
	int sel_id = 0; // the row picked, by what it is: rows for the players come and go above it as they join and leave
	std::string toast;
	double toast_until = 0;
	bool toast_bad = false;
	const std::string me = emu::NetplayLocalAddress();
	enum Id
	{
		N_STATUS,
		N_PLAYER, // + the player's index
		N_INTERNET = N_PLAYER + netplay::kMaxPlayers, // 2.13: this console's internet address
		N_ADDRESS,
		N_PORT,
		N_PLAYERS,
		N_HOST,
		N_JOIN,
		N_STOP,
		N_BACK
	};
	OrbisLog("[menu] netplay screen (this console: %s)", me.empty() ? "address unknown" : me.c_str());
	publicip::Lookup(); // 2.13: the address to give the others over the internet, asked in the background
	for (;;)
	{
		std::string internet;
		const publicip::State internet_state = publicip::Current(&internet);
		const netplay::Status& st = emu::NetplayStatus();
		const bool active = emu::NetplayActive();
		const bool host = emu::NetplayIsHost();
		int count = 0;
		for (const netplay::Player& pl : st.players)
			count += pl.used;
		std::string status = T("Off");
		if (active)
			switch (st.phase)
			{
				case netplay::Phase::Listening: status = T("Hosting: waiting for players"); break;
				case netplay::Phase::Connecting:
				case netplay::Phase::Handshake: status = T("Connecting..."); break;
				case netplay::Phase::Synchronizing: status = T("Sending the game to every console..."); break;
				case netplay::Phase::Playing:
					status = host ? Fmt(T("Hosting: %d players"), count) : Fmt(T("Player %d"), st.first_local + 1);
					break;
				default: break;
			}
		std::vector<int> ids;
		std::vector<Row> rows;
		ids.push_back(N_STATUS);
		rows.push_back({T("Netplay"), status, true, true});
		if (active && st.phase != netplay::Phase::Connecting && st.phase != netplay::Phase::Handshake)
			for (int i = 0; i < netplay::kMaxPlayers; i++)
			{
				const netplay::Player& pl = st.players[size_t(i)];
				if (!pl.used)
					continue;
				std::string who = pl.local ? T("this console") : pl.where.empty() ? T("another console") : pl.where;
				if (!pl.local && pl.ping_ms >= 0)
					who = Fmt(T("%s (%d ms)"), who.c_str(), pl.ping_ms);
				else if (!pl.local && !host && st.ping_ms >= 0)
					who = Fmt(T("%s (%d ms)"), who.c_str(), st.ping_ms);
				ids.push_back(N_PLAYER + i);
				rows.push_back({Fmt(T("Player %d"), i + 1), who, true, true});
			}
		ids.push_back(N_INTERNET);
		rows.push_back({T("This console's internet address"),
			internet_state == publicip::State::Found ? internet :
			internet_state == publicip::State::Failed ? T("Not found (no internet?)") : T("Looking it up..."),
			true, true});
		ids.push_back(N_ADDRESS);
		rows.push_back({T("Host's address"), cfg.netplay_address.empty() ? T("Enter it to join") : cfg.netplay_address, !active, true});
		ids.push_back(N_PORT);
		rows.push_back({T("TCP port"), std::to_string(cfg.netplay_port), !active, true});
		ids.push_back(N_PLAYERS);
		rows.push_back({T("Players on this console"), std::to_string(cfg.netplay_players), !active});
		ids.push_back(N_HOST);
		rows.push_back({T("Host a game"), "", !active});
		ids.push_back(N_JOIN);
		rows.push_back({T("Join a game"), "", !active});
		ids.push_back(N_STOP);
		rows.push_back({T("Disconnect"), "", active});
		ids.push_back(N_BACK);
		rows.push_back({T("Back"), ""});
		const int n_rows = int(rows.size());
		{
			const auto at = std::find(ids.begin(), ids.end(), sel_id);
			if (at != ids.end())
				sel = int(at - ids.begin());
			sel = std::max(0, std::min(sel, n_rows - 1)); // a player's row gone: the row now in its place
			sel_id = ids[size_t(sel)];
		}

		ps5video::FillRect(0, 0, W, H, Rgb(0, 0, 0));
		emu::RedrawLastFrame();
		ps5video::DarkenRect(0, 0, W, H);
		ps5video::DarkenRect(0, 0, W, H);
		DrawOptionBox(T("Netplay"), rows, sel, true);
		// what to do, or what went wrong, under the box
		std::string info;
		uint32_t color = kDim;
		const std::string error = emu::NetplayError();
		if (!toast.empty() && Now() < toast_until)
		{
			info = toast;
			color = toast_bad ? kBad : kGood;
		}
		else if (!error.empty() && !active)
		{
			info = error;
			color = kBad;
		}
		else if (host && internet_state == publicip::State::Found)
			info = Fmt(T("Hosting: on this network the others join %s; over the internet, %s (the router forwards TCP port %d to this console)."),
				me.empty() ? "?" : me.c_str(), internet.c_str(), cfg.netplay_port);
		else if (host)
			info = me.empty() ? Fmt(T("Hosting on TCP port %d: give the others this console's address and the port."), cfg.netplay_port)
							  : Fmt(T("Hosting: the others join %s, TCP port %d."), me.c_str(), cfg.netplay_port);
		else if (!active)
		{
			const std::string why = emu::NetplayRefusal();
			info = !why.empty() ? T(why.c_str()) :
				Fmt(T("Load the same game on every console. One hosts; the others join it with its address (this console: %s)."),
					me.empty() ? "?" : me.c_str());
			if (!why.empty())
				color = kBad;
		}
		const std::vector<std::string> lines = WrapText(info, 3, W - 240, 3);
		int y = H - 60 - int(lines.size()) * 40;
		for (const std::string& line : lines)
		{
			DrawText((W - TextWidth(line.c_str(), 3)) / 2, y, line.c_str(), 3, color);
			y += 40;
		}
		Present();

		const Nav k = nav.Read();
		if (k.up)
			sel = (sel + n_rows - 1) % n_rows;
		if (k.down)
			sel = (sel + 1) % n_rows;
		sel_id = ids[size_t(sel)];
		if (k.back || k.options || k.menu)
		{
			cfg.Save();
			return;
		}
		const int id = sel_id;
		if (id == N_PLAYERS && !active && (k.left || k.right || k.ok))
			cfg.netplay_players = (cfg.netplay_players + (k.left ? 2 : 0)) % netplay::kMaxPlayers + 1;
		if (!k.ok || !rows[size_t(sel)].enabled)
			continue;
		toast_bad = false;
		switch (id)
		{
			case N_ADDRESS:
			{
				std::string text = cfg.netplay_address;
				if (EditText(T("Host's IPv4 address"), text, false, 15))
					cfg.netplay_address = text;
				nav = NavReader();
				break;
			}
			case N_PORT:
			{
				std::string text = std::to_string(cfg.netplay_port);
				if (EditText(T("TCP port (1-65535)"), text, false, 5))
				{
					char* end = nullptr;
					const long port = strtol(text.c_str(), &end, 10);
					if (!text.empty() && end && !*end && port > 0 && port <= 65535)
						cfg.netplay_port = int(port);
				}
				nav = NavReader();
				break;
			}
			case N_HOST:
			case N_JOIN:
			{
				if (id == N_JOIN && cfg.netplay_address.empty())
				{
					toast = T("Enter the host's address first.");
					toast_bad = true;
					toast_until = Now() + 3;
					break;
				}
				const bool ok = id == N_HOST ? emu::NetplayHost(uint16_t(cfg.netplay_port), cfg.netplay_players) :
					emu::NetplayJoin(cfg.netplay_address, uint16_t(cfg.netplay_port), cfg.netplay_players);
				cfg.Save();
				toast = ok ? T(id == N_HOST ? "Hosting. Resume to play: the game goes on while the others join." :
					"Joining. Resume when you are in: every console plays the host's game.") : emu::NetplayError();
				toast_bad = !ok;
				toast_until = Now() + 4;
				if (ok)
					sel_id = N_BACK; // what comes next: back to the pause menu, and Resume
				break;
			}
			case N_STOP:
			{
				const bool was_host = host;
				emu::NetplayStop();
				const std::string error = emu::NetplayError();
				toast = !error.empty() ? error : T(was_host ? "Disconnected." : "Disconnected: your game is back as it was.");
				toast_bad = !error.empty();
				toast_until = Now() + 3;
				break;
			}
			case N_BACK: cfg.Save(); return;
			default: break;
		}
	}
}

// Cheat groups are read from the game already loaded by emu::LoadGame, and again whenever the cheat file changes
// (a code added over FTP shows up here by itself).
// A scrolled list is essential: RetroArch files can contain hundreds of codes.
void CheatMenu()
{
	NavReader nav;
	int sel = 0;
	int top = 0;
	constexpr int kVisible = 14;
	bool first = true;
	for (;;)
	{
		emu::RefreshCheats(first);
		first = false;
		const int count = emu::CheatCount();
		const int visible = std::min(count, kVisible);
		// the list may have become shorter under the selection
		sel = std::max(0, std::min(sel, count - 1));
		top = std::max(0, std::min(top, count - visible));
		if (count == 0)
		{
			Header(T("Cheats"));
			DrawOptionBox(T("No cheats found"), {{T("Place a matching .cht file in /data/snes9x/cheats"), ""}, {T("Back"), ""}}, 1, false);
			DrawText(150, H - 184, FitText(emu::CheatStatus(), 3, W - 300).c_str(), 3, kText);
			Footer(T("Copy .cht file over FTP, it loads by itself     Circle: Back"));
		}
		else
		{
			if (sel < top) top = sel;
			if (sel >= top + visible) top = sel - visible + 1;
			std::vector<Row> rows;
			rows.reserve(size_t(visible));
			for (int i = 0; i < visible; ++i)
			{
				const int index = top + i;
				rows.push_back({FitText(emu::CheatName(index), 3, 670), T(emu::CheatEnabled(index) ? "ON" : "OFF")});
			}
			Header(emu::GameName().c_str());
			char caption[120];
			snprintf(caption, sizeof(caption), T("Cheats %d-%d / %d"), top + 1, top + visible, count);
			DrawOptionBox(caption, rows, sel - top, true);
			Footer(T("Cross: Toggle   L1/R1: Page   Triangle: All ON   Square: All OFF   Circle: Back"));
		}
		Present();
		const Nav n = nav.Read();
		if (n.back || n.menu) return;
		if (count == 0) continue;
		if (n.up) sel = (sel + count - 1) % count;
		if (n.down) sel = (sel + 1) % count;
		if (n.pgup) sel = std::max(0, sel - kVisible);
		if (n.pgdn) sel = std::min(count - 1, sel + kVisible);
		// The navigation arrows auto-repeat; a toggle must react only to the edge,
		// otherwise holding Left/Right flips the cheat repeatedly and hammers storage.
		const uint32_t pressed_lr = ps5input::Pressed() & (SCE_PAD_BUTTON_LEFT | SCE_PAD_BUTTON_RIGHT);
		if (n.ok || pressed_lr)
		{
			if (!emu::ToggleCheat(sel))
				OrbisLog("[cheats] could not persist toggle for group %d", sel);
		}
		if (n.triangle) emu::SetAllCheats(true);
		if (ps5input::Pressed() & SCE_PAD_BUTTON_SQUARE) emu::SetAllCheats(false);
	}
}


void ShortcutMenu()
{
	NavReader nav;
	int sel = 0;
	for (;;)
	{
		Settings& cfg = Config();
		int* items[] = {&cfg.shortcut_pause, &cfg.shortcut_list, &cfg.shortcut_cheats, &cfg.shortcut_rewind};
		constexpr int kItems = 4;
		std::vector<Row> rows = {
			{T("Pause menu"), T(shortcuts::Label(*items[0]))},
			{T("Return to game shelf"), T(shortcuts::Label(*items[1]))},
			{T("Cheat manager"), T(shortcuts::Label(*items[2]))},
			{T("Rewind (hold)"), T(shortcuts::Label(*items[3]))}, // 2.13
			{T("Back"), ""}
		};
		Header(T("Controller shortcuts"));
		DrawOptionBox(T("Button shortcuts"), rows, sel, false);
		Footer(T("Left / Right: Reassign     Cross: Next option     Circle: Back"));
		Present();
		const Nav n = nav.Read();
		if (n.back || n.options || (n.ok && sel == kItems)) { cfg.Save(); return; }
		if (n.up) sel = (sel + kItems) % (kItems + 1);
		if (n.down) sel = (sel + 1) % (kItems + 1);
		if (sel < kItems && (n.left || n.right || n.ok))
		{
			// Never let two actions share a chord; skip existing bindings.
			const int dir = n.left ? -1 : 1;
			for (int i = 0; i < shortcuts::kCount; i++)
			{
				const int proposed = (*items[sel] + dir + shortcuts::kCount) % shortcuts::kCount;
				*items[sel] = proposed;
				bool taken = false;
				for (int k = 1; k < kItems; k++)
					taken = taken || proposed == *items[(sel + k) % kItems];
				if (!taken)
					break;
			}
			cfg.Save();
		}
	}
}

void MessageBox(const std::string& title, const std::string& text)
{
	NavReader nav;
	for (;;)
	{
		Header("");
		const int bw = 1400, bh = 300;
		const int bx = (W - bw) / 2, by = (H - bh) / 2;
		ps5video::FillRect(bx - 4, by - 4, bw + 8, bh + 8, kAccent);
		ps5video::FillRect(bx, by, bw, bh, kPanel);
		DrawText(bx + 40, by + 30, FitText(title, 5, bw - 80).c_str(), 5, kAccent);
		if (text.find('\n') == std::string::npos)
			DrawText(bx + 40, by + 130, FitText(text, 3, bw - 80).c_str(), 3, kText);
		else
		{
			// a few lines (a ROM's path, then why it did not open), skipping the blank ones
			int y = by + 100;
			for (size_t i = 0, e; i < text.size() && y < by + bh - 80; i = e + 1)
			{
				e = text.find('\n', i);
				if (e == std::string::npos)
					e = text.size();
				if (e > i)
				{
					DrawText(bx + 40, y, FitText(text.substr(i, e - i), 3, bw - 80).c_str(), 3, kText);
					y += 46;
				}
			}
		}
		DrawText(bx + 40, by + bh - 70, (std::string(icon::Cross) + " " + T("OK")).c_str(), 3, kDim);
		Present();
		const Nav n = nav.Read();
		if (n.ok || n.back || n.options)
			return;
	}
}
} // namespace fe
