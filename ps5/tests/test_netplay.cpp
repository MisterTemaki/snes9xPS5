// Snes9x PS5 netplay (frontend/fe_netplay.cpp) over real TCP on 127.0.0.1, with a deterministic stand-in for the game:
// up to four consoles in one process, pads that change every few frames (so guesses go wrong and frames are run
// again), consoles that fall behind at random, and the results checked frame by frame against a run of the same pads
// without any network.
// SPDX-License-Identifier: MIT
#include "fe_netplay.h"

#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <csignal>
#include <map>
#include <memory>
#include <random>
#include <string>
#include <thread>
#include <vector>

using netplay::Pad;
using netplay::Pads;

namespace
{
int g_checks = 0, g_failed = 0;
void Check(bool ok, const char* what)
{
	++g_checks;
	if (!ok)
		++g_failed;
	printf("%s %s\n", ok ? "ok  " : "FAIL", what);
	fflush(stdout);
}

// The stand-in game: four accumulators fed by the pads, and a frame count.
struct Machine
{
	uint32_t frame = 0;
	uint32_t acc[4] = {1, 2, 3, 4};
	size_t filler = 4096; // the state's size (as a real game's would be)
	bool multitap = false;
	int players = 0;
	int corrupt_at = -1; // a fault: this machine adds one to an accumulator whenever it runs this frame (a desynchronization
	                     // that a replay of the frame doesn't heal)
	std::map<uint32_t, std::vector<uint32_t>> seen; // the latest result of each frame (replays overwrite)
	uint64_t visible = 0, replayed = 0;

	void Run(const Pads& p)
	{
		frame++;
		for (int i = 0; i < 4; i++)
			acc[i] = acc[i] * 2654435761u + p[size_t(i)] + frame * (i + 1);
		if (int(frame) == corrupt_at)
			acc[0]++;
		seen[frame] = {acc[0], acc[1], acc[2], acc[3]};
	}
	bool Save(netplay::State& s) const
	{
		s.assign(filler, 0);
		memcpy(s.data(), &frame, 4);
		memcpy(s.data() + 4, acc, 16);
		for (size_t i = 20; i < s.size(); i++)
			s[i] = uint8_t(acc[i % 4] >> (i % 24));
		return true;
	}
	bool Load(const netplay::State& s)
	{
		if (s.size() != filler)
			return false;
		memcpy(&frame, s.data(), 4);
		memcpy(acc, s.data() + 4, 16);
		return true;
	}
};

// This console's pad for a player at a frame of the session: changes every 5 to 11 frames.
Pad PadFor(int slot, uint32_t frame, uint32_t seed)
{
	const uint32_t span = 5 + (slot * 3 + seed) % 7;
	uint32_t x = (frame / span + 1) * 2246822519u ^ uint32_t(slot + 1) * 3266489917u ^ seed * 668265263u;
	x ^= x >> 15;
	x *= 2654435761u;
	x ^= x >> 13;
	return Pad(x & 0x0fff);
}

struct Peer
{
	Machine machine;
	std::unique_ptr<netplay::Session> s;
	std::string identity = "app=test\nrom=12345678:1048576\ninterp=2\n";
	int local = 1;
	uint32_t seed = 0;
	std::vector<std::string> log;
	int setups = 0;
	uint64_t rans = 0; // Advance calls that ran a frame
	Machine at_load; // the machine as the host's state left it (the last one loaded)

	Peer()
	{
		netplay::Hooks h;
		h.save = [this](netplay::State& st) { return machine.Save(st); };
		h.load = [this](const netplay::State& st, bool) {
			const bool ok = machine.Load(st);
			at_load = machine;
			at_load.seen.clear();
			return ok;
		};
		h.run = [this](const Pads& p, bool visible) {
			machine.Run(p);
			(visible ? machine.visible : machine.replayed)++;
		};
		h.setup = [this](const netplay::Setup& su) {
			machine.multitap = su.multitap;
			machine.players = su.players;
			setups++;
			return true;
		};
		h.log = [this](const char* line) {
			log.push_back(line);
			if (getenv("NETPLAY_TEST_LOG"))
				printf("    [%p] %s\n", (void*)this, line);
		};
		s.reset(new netplay::Session(h));
	}
	netplay::Result Step()
	{
		const netplay::Status& st = s->GetStatus();
		Pad pads[4] = {};
		for (int k = 0; k < local; k++)
			pads[k] = PadFor(st.first_local + k, st.frame, seed);
		const netplay::Result r = s->Advance(pads);
		if (r == netplay::Result::Ran)
			rans++;
		return r;
	}
	bool Logged(const char* part) const
	{
		for (const auto& l : log)
			if (l.find(part) != std::string::npos)
				return true;
		return false;
	}
};

uint16_t Port()
{
	return uint16_t(42000 + getpid() % 8000);
}
uint16_t g_port_offset = 0;
uint16_t NextPort()
{
	return uint16_t(Port() + (g_port_offset += 7));
}

double Now()
{
	return std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count();
}

// Drives every console until done() or the time runs out. lag: how often a console misses its turn (falls behind).
template <typename F> bool Drive(std::vector<Peer*> peers, F done, double seconds, double lag = 0.3, uint32_t rng_seed = 1)
{
	std::mt19937 rng(rng_seed);
	std::uniform_real_distribution<double> u(0, 1);
	const double end = Now() + seconds;
	while (Now() < end)
	{
		for (Peer* p : peers)
		{
			if (u(rng) < lag)
				p->s->Poll(); // missed its frame: only answers the network
			else
				p->Step();
		}
		if (done())
			return true;
		std::this_thread::sleep_for(std::chrono::microseconds(200));
	}
	return false;
}

bool Playing(const Peer& p)
{
	return p.s->GetStatus().phase == netplay::Phase::Playing;
}

// Every machine's frames after `start` (the state the session began from) against the same pads without the network:
// pad(i, f) for player i at the session's frame f, for the players in `players`.
template <typename P> bool SameAsOffline(std::vector<Peer*> peers, const Machine& start, int players, uint32_t frames, P pad)
{
	Machine ref = start;
	ref.seen.clear();
	for (uint32_t f = 0; f < frames; f++)
	{
		Pads p = {};
		for (int i = 0; i < 4; i++)
			if ((players >> i) & 1)
				p[size_t(i)] = pad(i, f);
		ref.Run(p);
	}
	bool same = true;
	for (Peer* peer : peers)
		for (uint32_t f = start.frame + 1; f <= start.frame + frames; f++)
		{
			auto a = peer->machine.seen.find(f);
			if (a == peer->machine.seen.end() || a->second != ref.seen[f])
			{
				if (same)
					printf("    frame %u differs on a console\n", unsigned(f));
				same = false;
			}
		}
	return same;
}

void TwoConsoles()
{
	Peer host, joiner;
	host.seed = 11;
	joiner.seed = 22;
	const uint16_t port = NextPort();
	Check(host.s->Host(port, host.identity, 1, "fx=100"), "two consoles: hosting starts");
	Check(host.s->GetStatus().phase == netplay::Phase::Listening, "... the host waits for players, its game going on");
	// the host plays alone a while: nobody to wait for
	for (int i = 0; i < 30; i++)
		host.Step();
	Check(host.machine.visible == 30 && host.s->GetStatus().frame == 30, "... alone, every frame runs at once");
	Check(joiner.s->Join("127.0.0.1", port, joiner.identity, 1), "... joining starts");
	const bool in = Drive({&host, &joiner}, [&] { return Playing(host) && Playing(joiner); }, 10, 0);
	Check(in, "... both play after the state went across");
	{
		auto h = host.machine.seen.find(joiner.at_load.frame);
		Check(h != host.machine.seen.end() &&
				h->second == std::vector<uint32_t>(joiner.at_load.acc, joiner.at_load.acc + 4),
			"... the joiner has the host's game");
	}
	Check(joiner.setups == 1 && joiner.machine.players == 3 && !joiner.machine.multitap, "... players 1 and 2, no multitap");
	const Machine start = joiner.at_load;
	const bool ran = Drive({&host, &joiner}, [&] {
		return host.s->GetStatus().frame >= 600 && joiner.s->GetStatus().frame >= 600;
	}, 30, 0.35, 7);
	Check(ran, "... 600 frames on both");
	const auto& hs = host.s->GetStatus();
	const auto& js = joiner.s->GetStatus();
	printf("    host: %llu rollback(s), %llu frame(s) replayed; joiner: %llu, %llu\n", (unsigned long long)hs.rollbacks,
		(unsigned long long)hs.replayed, (unsigned long long)js.rollbacks, (unsigned long long)js.replayed);
	Check(hs.rollbacks + js.rollbacks > 0, "... guesses went wrong and frames were run again");
	Check(hs.resyncs == 0, "... and the consoles never disagreed");
	Check(SameAsOffline({&host, &joiner}, start, 3, 560, [](int i, uint32_t f) { return PadFor(i, f, i == 0 ? 11 : 22); }),
		"... every frame equals the same pads played without the network");
	Check(host.machine.visible == host.rans && joiner.machine.visible == joiner.rans && joiner.rans == js.frame &&
			host.machine.replayed == hs.replayed && joiner.machine.replayed == js.replayed,
		"... one frame shown per frame run, the replays never shown");
	joiner.s->Stop();
	Drive({&host}, [&] { return host.s->GetStatus().phase == netplay::Phase::Listening; }, 5, 0);
	Check(host.s->GetStatus().phase == netplay::Phase::Listening && host.s->GetStatus().event > 0 &&
			host.s->GetStatus().notice == "Player %d left the game" && host.s->GetStatus().notice_arg == 2,
		"... the joiner leaves: the host plays on alone, and says player 2 left");
	host.s->Stop();
}

void FourConsoles()
{
	Peer a, b, c, d;
	a.seed = 1;
	b.seed = 2;
	c.seed = 3;
	d.seed = 4;
	const uint16_t port = NextPort();
	Check(a.s->Host(port, a.identity, 1, ""), "four consoles: hosting starts");
	Check(b.s->Join("127.0.0.1", port, b.identity, 1), "... the second joins");
	Drive({&a, &b}, [&] { return Playing(a) && Playing(b); }, 10, 0);
	Check(c.s->Join("127.0.0.1", port, c.identity, 1), "... the third joins during the game");
	Drive({&a, &b, &c}, [&] { return Playing(a) && Playing(b) && Playing(c) && a.machine.players == 7; }, 10, 0);
	Check(a.machine.multitap && b.machine.multitap && c.machine.multitap, "... a third player: the multitap on every console");
	Check(d.s->Join("127.0.0.1", port, d.identity, 1), "... the fourth joins");
	const bool in = Drive({&a, &b, &c, &d},
		[&] { return Playing(a) && Playing(b) && Playing(c) && Playing(d) && a.machine.players == 15; }, 10, 0);
	Check(in && b.machine.players == 15 && d.machine.players == 15, "... four players in");
	Check(d.s->GetStatus().first_local == 3 && c.s->GetStatus().first_local == 2 && b.s->GetStatus().first_local == 1,
		"... numbered in the order they joined");
	const Machine start = d.at_load;
	Check(a.machine.frame >= start.frame && b.at_load.frame == start.frame && c.at_load.frame == start.frame,
		"... every console starts from the host's state");
	const bool ran = Drive({&a, &b, &c, &d}, [&] {
		for (Peer* p : {&a, &b, &c, &d})
			if (p->s->GetStatus().frame < 400)
				return false;
		return true;
	}, 40, 0.3, 3);
	Check(ran, "... 400 frames on all four");
	Check(SameAsOffline({&a, &b, &c, &d}, start, 15, 360, [](int i, uint32_t f) { return PadFor(i, f, uint32_t(i + 1)); }),
		"... every frame on every console equals the four players' pads played without the network");
	uint64_t rollbacks = 0;
	for (Peer* p : {&a, &b, &c, &d})
		rollbacks += p->s->GetStatus().rollbacks;
	Check(rollbacks > 0 && a.s->GetStatus().resyncs == 0, "... with frames run again, and no disagreement");
	// the third leaves: the others go on with players 1, 2 and 4
	c.s->Stop();
	const bool on = Drive({&a, &b, &d}, [&] { return Playing(a) && Playing(b) && Playing(d) && a.machine.players == 11; }, 10, 0);
	Check(on && b.machine.players == 11 && d.machine.players == 11, "... the third leaves: players 1, 2 and 4 play on");
	Check(a.machine.multitap && d.machine.multitap, "... the multitap stays in");
	const uint32_t f0 = a.s->GetStatus().frame;
	Drive({&a, &b, &d}, [&] { return a.s->GetStatus().frame > f0 + 120 && b.s->GetStatus().frame > f0 + 120 && d.s->GetStatus().frame > f0 + 120; }, 20, 0.2, 5);
	bool agree = true;
	for (uint32_t f = a.machine.frame - 100; f < a.machine.frame - 40; f++)
		if (a.machine.seen[f] != b.machine.seen[f] || a.machine.seen[f] != d.machine.seen[f])
			agree = false;
	Check(agree && a.s->GetStatus().resyncs == 0, "... and the three agree");
	// a free player: someone can take player 3
	Peer e;
	e.seed = 9;
	Check(e.s->Join("127.0.0.1", port, e.identity, 1), "... a new console joins");
	const bool e_in = Drive({&a, &b, &d, &e}, [&] { return Playing(e) && a.machine.players == 15; }, 10, 0);
	Check(e_in && e.s->GetStatus().first_local == 2, "... and takes the free player 3");
	for (Peer* p : {&a, &b, &d, &e})
		p->s->Stop();
}

void TwoPlayersEach()
{
	Peer a, b;
	a.local = 2;
	b.local = 2;
	a.seed = 5;
	b.seed = 6;
	const uint16_t port = NextPort();
	Check(a.s->Host(port, a.identity, 2, ""), "two players on each console: hosting starts");
	Check(b.s->Join("127.0.0.1", port, b.identity, 2), "... joining starts");
	const bool in = Drive({&a, &b}, [&] { return Playing(a) && Playing(b); }, 10, 0);
	Check(in && a.machine.players == 15 && b.s->GetStatus().first_local == 2 && b.s->GetStatus().local_count == 2,
		"... players 1-2 on the host, 3-4 on the other");
	const Machine start = b.at_load;
	Drive({&a, &b}, [&] { return a.s->GetStatus().frame >= 300 && b.s->GetStatus().frame >= 300; }, 20, 0.3, 9);
	Check(SameAsOffline({&a, &b}, start, 15, 260, [](int i, uint32_t f) { return PadFor(i, f, i < 2 ? 5 : 6); }),
		"... every frame equals the pads played without the network");
	// a third console wants a player: none is left
	Peer c;
	Check(c.s->Join("127.0.0.1", port, c.identity, 1), "... a third console asks to join");
	Drive({&a, &b, &c}, [&] { return c.s->GetStatus().phase == netplay::Phase::Failed; }, 10, 0);
	Check(c.s->GetStatus().phase == netplay::Phase::Failed &&
			c.s->GetStatus().error == "The game is full: no player left for this console.",
		"... refused: the game is full");
	Check(Playing(a) && Playing(b) && a.machine.players == 15, "... and the game goes on for the others");
	a.s->Stop();
	b.s->Stop();
}

void Pausing()
{
	Peer a, b;
	a.seed = 7;
	b.seed = 8;
	const uint16_t port = NextPort();
	a.s->Host(port, a.identity, 1, "");
	b.s->Join("127.0.0.1", port, b.identity, 1);
	Drive({&a, &b}, [&] { return Playing(a) && Playing(b); }, 10, 0);
	Drive({&a, &b}, [&] { return a.s->GetStatus().frame > 60 && b.s->GetStatus().frame > 60; }, 10, 0);
	b.s->Pause(true); // the joiner opens its pause menu
	Drive({&a, &b}, [&] { return a.s->GetStatus().paused_any; }, 5, 0);
	const uint32_t af = a.s->GetStatus().frame, bf = b.s->GetStatus().frame;
	for (int i = 0; i < 200; i++)
	{
		a.Step();
		b.s->Poll(); // the pause menu keeps answering
		std::this_thread::sleep_for(std::chrono::microseconds(200));
	}
	Check(a.s->GetStatus().paused_any && a.s->GetStatus().frame <= af + 1 && b.s->GetStatus().frame == bf,
		"pause: one console paused stops the game on both");
	b.s->Pause(false);
	const bool on = Drive({&a, &b}, [&] { return a.s->GetStatus().frame > af + 60 && b.s->GetStatus().frame > bf + 60; }, 10, 0);
	Check(on && !a.s->GetStatus().paused_any && !b.s->GetStatus().paused_any, "... and both go on once it resumes");
	a.s->Pause(true); // the host pauses
	Drive({&a, &b}, [&] { return b.s->GetStatus().paused_any; }, 5, 0);
	Check(b.s->GetStatus().paused_any, "... the host's pause reaches the other console");
	a.s->Pause(false);
	Drive({&a, &b}, [&] { return !b.s->GetStatus().paused_any; }, 5, 0);
	Check(!b.s->GetStatus().paused_any, "... and so does its resume");
	a.s->Stop();
	b.s->Stop();
}

void Desync()
{
	Peer a, b;
	a.seed = 3;
	b.seed = 4;
	const uint16_t port = NextPort();
	a.s->Host(port, a.identity, 1, "");
	b.s->Join("127.0.0.1", port, b.identity, 1);
	Drive({&a, &b}, [&] { return Playing(a) && Playing(b); }, 10, 0);
	b.machine.corrupt_at = int(b.machine.frame + 100); // the joiner's game goes wrong once
	const bool fixed = Drive({&a, &b}, [&] { return a.s->GetStatus().resyncs > 0 && Playing(a) && Playing(b) && b.s->GetStatus().frame > 200; }, 20, 0.2, 4);
	Check(fixed, "a console whose game went wrong: the checksums differ, the host sends its state again");
	Check(a.s->GetStatus().notice == "The consoles disagreed: the game was synchronized again", "... and says so");
	Drive({&a, &b}, [&] { return a.s->GetStatus().frame > 400 && b.s->GetStatus().frame > 400; }, 20, 0.2, 6);
	bool agree = true;
	for (uint32_t f = a.machine.frame - 150; f < a.machine.frame - 30; f++)
		if (a.machine.seen[f] != b.machine.seen[f])
			agree = false;
	Check(agree && a.s->GetStatus().resyncs == 1, "... then the two agree again");
	a.s->Stop();
	b.s->Stop();
}

void Refusals()
{
	const uint16_t port = NextPort();
	Peer a;
	a.s->Host(port, a.identity, 1, "");
	struct Case { const char* identity; const char* error; const char* arg; const char* what; };
	const Case cases[] = {
		{"app=test\nrom=87654321:1048576\ninterp=2\n", "The host is playing another game, or another version of it.", "",
			"another game: refused, and the joiner is told why"},
		{"app=test\nrom=12345678:1048576\ninterp=1\n", "A setting differs from the host's: %s", "interp",
			"another setting: refused, naming it"},
		{"app=other\nrom=12345678:1048576\ninterp=2\n", "The host runs another version of Snes9x PS5.", "",
			"another version: refused"},
	};
	for (const Case& c : cases)
	{
		Peer b;
		b.identity = c.identity;
		b.s->Join("127.0.0.1", port, b.identity, 1);
		Drive({&a, &b}, [&] { return b.s->GetStatus().phase == netplay::Phase::Failed; }, 10, 0);
		Check(b.s->GetStatus().phase == netplay::Phase::Failed && b.s->GetStatus().error == c.error &&
				b.s->GetStatus().error_arg == c.arg, c.what);
	}
	Check(a.s->GetStatus().phase == netplay::Phase::Listening && a.machine.players == 1, "... the host goes on alone");
	// nobody there
	Peer z;
	z.s->Join("127.0.0.1", uint16_t(port + 3), z.identity, 1);
	Drive({&z}, [&] { return z.s->GetStatus().phase == netplay::Phase::Failed; }, 20, 0);
	Check(z.s->GetStatus().phase == netplay::Phase::Failed &&
			z.s->GetStatus().error == "Could not connect. Check the host's IP address, the port, and the host's router.",
		"nobody on that port: could not connect");
	Peer y;
	Check(!y.s->Join("192.168.300.1", port, y.identity, 1) &&
			y.s->GetStatus().error == "Enter the host's IPv4 address (four numbers, as 192.168.0.10).",
		"an address that isn't one: said at once");
	Peer x;
	Check(!x.s->Host(port, x.identity, 1, "") && x.s->GetStatus().error == "Could not host: the port may already be in use.",
		"hosting on a port in use: said at once");
	// garbage on the host's port: that connection is dropped, the host plays on
	const int fd = socket(AF_INET, SOCK_STREAM, 0);
	sockaddr_in addr = {};
	addr.sin_family = AF_INET;
	addr.sin_port = htons(port);
	inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr);
	connect(fd, reinterpret_cast<sockaddr*>(&addr), sizeof(addr));
	const char junk[] = "GET / HTTP/1.1\r\nHost: x\r\n\r\n";
	send(fd, junk, sizeof(junk), 0);
	for (int i = 0; i < 100; i++)
	{
		a.Step();
		std::this_thread::sleep_for(std::chrono::microseconds(500));
	}
	char buf[64];
	const ssize_t n = recv(fd, buf, sizeof(buf), MSG_DONTWAIT);
	Check(n == 0 && a.s->GetStatus().phase == netplay::Phase::Listening && a.Logged("Invalid netplay packet"),
		"something that isn't Snes9x PS5 on the port: dropped, the host plays on");
	close(fd);
	// a huge size in a header
	const int fd2 = socket(AF_INET, SOCK_STREAM, 0);
	connect(fd2, reinterpret_cast<sockaddr*>(&addr), sizeof(addr));
	const uint8_t header[12] = {0x53, 0x39, 0x4e, 0x31, 0, 0, 0, 1, 0x7f, 0xff, 0xff, 0xff};
	send(fd2, header, sizeof(header), 0);
	for (int i = 0; i < 100; i++)
	{
		a.Step();
		std::this_thread::sleep_for(std::chrono::microseconds(500));
	}
	const ssize_t n2 = recv(fd2, buf, sizeof(buf), MSG_DONTWAIT);
	Check(n2 == 0 && a.s->GetStatus().phase == netplay::Phase::Listening, "a message claiming 2 GiB: dropped at its header");
	close(fd2);
	a.s->Stop();
}

void HostLeaves()
{
	Peer a, b;
	const uint16_t port = NextPort();
	a.s->Host(port, a.identity, 1, "");
	b.s->Join("127.0.0.1", port, b.identity, 1);
	Drive({&a, &b}, [&] { return Playing(a) && Playing(b); }, 10, 0);
	a.s->Stop();
	Drive({&b}, [&] { return b.s->GetStatus().phase == netplay::Phase::Failed; }, 10, 0);
	printf("    the joiner: %s\n", b.s->GetStatus().error.c_str());
	Check(b.s->GetStatus().phase == netplay::Phase::Failed && b.s->GetStatus().error == "The host closed the session.",
		"the host stops: the other console is told");
}

void BigState()
{
	Peer a, b;
	a.machine.filler = b.machine.filler = 3 * 1024 * 1024 + 17; // more than a socket takes at once
	const uint16_t port = NextPort();
	a.s->Host(port, a.identity, 1, "");
	b.s->Join("127.0.0.1", port, b.identity, 1);
	const bool in = Drive({&a, &b}, [&] { return Playing(a) && Playing(b); }, 20, 0);
	Check(in && b.at_load.frame == a.at_load.frame && b.at_load.acc[0] == a.at_load.acc[0], "a 3 MiB state goes across in pieces");
	Drive({&a, &b}, [&] { return a.s->GetStatus().frame >= 100 && b.s->GetStatus().frame >= 100; }, 20, 0.2, 2);
	Check(a.s->GetStatus().prediction_limit >= 1 && a.s->GetStatus().prediction_limit <= 8 && a.s->GetStatus().frame >= 100,
		"... and the game runs with a bounded rollback ring");
	a.s->Stop();
	b.s->Stop();
}

void Resync()
{
	Peer a, b;
	const uint16_t port = NextPort();
	a.s->Host(port, a.identity, 1, "");
	b.s->Join("127.0.0.1", port, b.identity, 1);
	Drive({&a, &b}, [&] { return Playing(a) && Playing(b); }, 10, 0);
	Drive({&a, &b}, [&] { return a.s->GetStatus().frame > 50; }, 10, 0);
	// the host loads a state of its own
	a.machine.acc[2] = 0xdeadbeef;
	a.s->Resync();
	const bool again = Drive({&a, &b}, [&] { return Playing(a) && Playing(b) && b.at_load.acc[2] == 0xdeadbeef; }, 10, 0);
	Check(again && a.s->GetStatus().epoch == 2, "the host loads a state: the other console gets it");
	a.s->Stop();
	b.s->Stop();
}

void Identity()
{
	Check(netplay::FirstDifference("a=1\nb=2\n", "a=1\nb=2\n").empty(), "identities: the same");
	Check(netplay::FirstDifference("a=1\nb=2\n", "a=1\nb=3\n") == "b", "... the first that differs is named");
	Check(netplay::FirstDifference("a=1\nb=2\n", "a=1\n") == "b" && netplay::FirstDifference("a=1\n", "a=1\nc=4\n") == "c",
		"... a key only one of them has");
	const uint8_t text[] = "123456789";
	Check(netplay::Checksum(text, 9) == 0xcbf43926u, "the checksum is CRC-32");
}
} // namespace

int main()
{
	signal(SIGPIPE, SIG_IGN);
	Identity();
	TwoConsoles();
	FourConsoles();
	TwoPlayersEach();
	Pausing();
	Desync();
	Resync();
	Refusals();
	HostLeaves();
	BigState();
	printf("%d checks, %d failed\n", g_checks, g_failed);
	return g_failed ? 1 : 0;
}
