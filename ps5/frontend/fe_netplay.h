// Snes9x PS5 netplay: up to four players on up to four consoles running the same Snes9x PS5, as RetroArch's netplay
// does it -- one console hosts, the others join it by IP address and port, every console runs the game itself, and the
// pads travel over TCP. A pad that hasn't arrived yet is guessed (the last one seen); when the real one differs, the
// frames since are run again from a saved state (rollback), unseen and unheard. The host sends the game's state to a
// console that joins, and again whenever someone joins or leaves or two consoles disagree (a state checksum is
// compared once a second). Its own protocol: it does not talk to RetroArch.
//
// The host is the hub: each console that joins sends its pads to the host, and the host sends every console the pads
// of all the others. Each console plays one to four players (the controllers it brings); players are numbered in
// the order they joined, the host's first.
//
// The design follows FBNeo PS5 2.4's two-console netplay (MIT, the same author), widened to four players and to
// joining or leaving during a game.
// SPDX-License-Identifier: MIT
#pragma once

#include <array>
#include <cstddef>
#include <cstdint>
#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace netplay
{
constexpr int kMaxPlayers = 4;
constexpr uint16_t kDefaultPort = 55435; // RetroArch's netplay port too
constexpr size_t kMaxState = 16u * 1024 * 1024;
constexpr uint32_t kProtocol = 1;

using Pad = uint16_t; // the SNES pad's buttons (bit i: fe_emu.cpp's SnesBtn i)
using Pads = std::array<Pad, kMaxPlayers>;
using State = std::vector<uint8_t>;

// The game's shape for a session, from the host: which players are in it, whether the multitap is plugged in (it
// stays in once a third player came, for the rest of the session), and the host's settings that change how the game
// runs (text, the application's own format).
struct Setup
{
	int players = 0; // bit i: player i+1 is in the session
	bool multitap = false;
	std::string settings;
};

struct Hooks
{
	std::function<bool(State&)> save;                 // the game's state now
	std::function<bool(const State&, bool rollback)> load; // back to a state save() gave (rollback: to run frames again,
	                                                       // a quick load; otherwise the full one, the same on every console)
	std::function<void(const Pads&, bool visible)> run; // one frame with these pads; !visible: a replay (no picture, no sound)
	std::function<bool(const Setup&)> setup;          // before the host's state is loaded (both ends)
	std::function<uint32_t(const State&)> hash;       // a checksum of the game's own bytes in a state (null: the whole state)
	std::function<void(const char*)> log;             // one line for the log (null: none)
};

enum class Phase
{
	Off,
	Listening,     // hosting, nobody else in yet (the host's game goes on)
	Connecting,    // joining: the TCP connection is being made
	Handshake,     // joining: connected, waiting for the host to let us in
	Synchronizing, // the state is on its way (someone joined or left, or a resynchronization)
	Playing,
	Failed,
};
enum class Result
{
	Ran,   // a frame was run and shown
	Wait,  // nothing run: a pad is late, the game is paused, or the state is on its way (show the last frame again)
	Failed,
};

struct Player
{
	bool used = false;  // in the session
	bool local = false; // a controller of this console
	std::string where;  // the host: the console's address; a console that joined: "host" or ""
	int ping_ms = -1;   // the host: its round trip to that console
};

struct Status
{
	Phase phase = Phase::Off;
	bool host = false;
	bool paused_local = false, paused_any = false;
	uint32_t epoch = 0, frame = 0;
	uint64_t rollbacks = 0, replayed = 0, resyncs = 0;
	int prediction_limit = 8;
	std::array<Player, kMaxPlayers> players = {};
	int first_local = 0, local_count = 0;
	bool multitap = false;
	int ping_ms = -1; // a console that joined: its round trip to the host
	// why the session stopped: an English format with at most one %s (error_arg), translated by the menus
	std::string error, error_arg;
	// the last thing that happened ("Player %d joined"...): an English format with at most one %d; event counts them
	std::string notice;
	int notice_arg = 0;
	uint32_t event = 0;
};

class Session
{
public:
	explicit Session(Hooks hooks);
	~Session();
	Session(const Session&) = delete;
	Session& operator=(const Session&) = delete;

	// identity: "key=value" lines that every console must share (the build, the game, the settings that change how it
	// runs); the host names the first line that differs to a console it refuses. local: this console's players (1-4).
	// settings: the host's Setup::settings.
	bool Host(uint16_t port, const std::string& identity, int local, const std::string& settings);
	bool Join(const std::string& ipv4, uint16_t port, const std::string& identity, int local);
	void Stop();
	// Nonblocking; called by Advance, and while the menus are open (every console must keep answering).
	void Poll();
	// This console paused (the pause menu): the game waits on every console until nobody is paused.
	void Pause(bool paused);
	// The host: its state changed outside the frames (a state loaded, a reset): sent to every console again.
	void Resync();
	// One frame with this console's pads (local[0..local-1]).
	Result Advance(const Pad* local);
	const Status& GetStatus() const;
	bool Active() const; // hosting or joined (not Off or Failed)

private:
	struct Impl;
	std::unique_ptr<Impl> m;
};

uint32_t Checksum(const uint8_t* data, size_t size); // CRC-32 (zlib's polynomial)

// The first "key=value" line of `theirs` whose value differs from `mine` (or that one of them lacks): its key, or ""
// when they agree.
std::string FirstDifference(const std::string& mine, const std::string& theirs);
} // namespace netplay
