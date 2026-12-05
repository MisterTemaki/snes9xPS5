// Snes9x PS5 netplay: rollback, the host's hub and nonblocking TCP (fe_netplay.h).
// SPDX-License-Identifier: MIT
#include "fe_netplay.h"

#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>

#include <algorithm>
#include <cerrno>
#include <chrono>
#include <cstdarg>
#include <cstdio>
#include <cstring>
#include <deque>
#include <limits>
#include <map>
#include <new>

namespace netplay
{
namespace
{
constexpr uint32_t kMagic = 0x53394e31; // "S9N1"
constexpr size_t kBudget = 64u * 1024 * 1024; // the rollback ring's states, at most
constexpr size_t kSmall = 4096;               // any message but a state
constexpr size_t kHeader = 12;
constexpr int kMaxAhead = 64;     // a console's pads at most this many frames past ours
constexpr size_t kMaxQueued = 256; // pads waiting per player, at most
enum Msg : uint32_t
{
	Hello = 1, // joiner -> host: protocol, players, identity
	Welcome,   // host -> joiner: its players (a bit per player)
	RefuseMsg, // host -> joiner: why not (code, detail)
	Epoch,     // host -> all: the session's shape and the game's state
	Ready,     // joiner -> host: the state is loaded
	Start,     // host -> all: everyone has it, play from frame 0
	Input,     // joiner -> host: its pads for a frame
	Relay,     // host -> joiners: some players' pads for a frame
	Hash,      // joiner -> host: a state checksum
	PauseMsg,  // joiner -> host: paused or not
	PauseAll,  // host -> joiners: anyone paused
	Ping,
	Pong,
	kLastMsg = Pong
};
enum RefuseCode : uint8_t
{
	kDiffers = 1, // detail: the identity's key
	kFull = 2,
	kProtocolDiffers = 3,
};

double Now()
{
	return std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count();
}
void Put32(State& out, uint32_t n)
{
	for (int i = 24; i >= 0; i -= 8)
		out.push_back(uint8_t(n >> i));
}
void Put16(State& out, uint16_t n)
{
	out.push_back(uint8_t(n >> 8));
	out.push_back(uint8_t(n));
}
uint32_t Get32(const uint8_t* p)
{
	return uint32_t(p[0]) << 24 | uint32_t(p[1]) << 16 | uint32_t(p[2]) << 8 | p[3];
}
uint16_t Get16(const uint8_t* p)
{
	return uint16_t(p[0] << 8 | p[1]);
}
int Bits(int mask)
{
	int n = 0;
	for (int i = 0; i < kMaxPlayers; i++)
		n += (mask >> i) & 1;
	return n;
}
bool Nonblocking(int fd)
{
	const int flags = fcntl(fd, F_GETFL, 0);
	if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0)
		return false;
#ifdef SO_NOSIGPIPE
	// best effort: sends use MSG_NOSIGNAL where there is one, and the app ignores SIGPIPE (ProsperoCrash.cpp)
	int yes = 1;
	setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes));
#endif
	return true;
}
bool Again()
{
	return errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR;
}
bool LowLatency(int fd)
{
	int yes = 1;
	return setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, sizeof(yes)) == 0;
}

// One TCP connection: framed messages (magic, type, size, body), queued and sent as the socket takes them.
struct Conn
{
	int fd = -1;
	State rx, tx;
	size_t sent = 0;
	double last_rx = 0, last_tx = 0;
	std::string why; // why it broke
	bool big_ok = false; // may receive a state (a joiner: the host's Epoch)

	void Close()
	{
		if (fd >= 0)
			close(fd);
		fd = -1;
		State().swap(rx);
		State().swap(tx);
		sent = 0;
	}
	bool Queue(uint32_t type, const State& body)
	{
		if (fd < 0)
			return false;
		if (body.size() > kMaxState + kSmall || tx.size() - sent + body.size() + kHeader > 4 * (kMaxState + kSmall))
		{
			// the other end isn't reading: the connection goes (its owner sees fd < 0 and says why)
			Close();
			why = "Netplay send queue limit exceeded.";
			return false;
		}
		if (sent)
		{
			tx.erase(tx.begin(), tx.begin() + long(sent));
			sent = 0;
		}
		Put32(tx, kMagic);
		Put32(tx, type);
		Put32(tx, uint32_t(body.size()));
		tx.insert(tx.end(), body.begin(), body.end());
		return true;
	}
	bool Flush()
	{
		size_t budget = 1024 * 1024;
		while (fd >= 0 && sent < tx.size() && budget)
		{
			const size_t count = std::min(budget, tx.size() - sent);
#ifdef MSG_NOSIGNAL
			const ssize_t n = send(fd, tx.data() + sent, count, MSG_NOSIGNAL);
#else
			const ssize_t n = send(fd, tx.data() + sent, count, 0);
#endif
			if (n < 0 && Again())
				break;
			if (n <= 0)
			{
				why = "The netplay connection was lost.";
				return false;
			}
			sent += size_t(n);
			budget -= size_t(n);
			last_tx = Now();
		}
		if (sent == tx.size())
		{
			tx.clear();
			sent = 0;
		}
		return true;
	}
	bool Pending() const { return sent < tx.size(); }
	// Reads what has come and hands each whole message to `on`; false when the connection broke or broke the rules
	// (`why` says which). `on` returns false to stop reading (the session changed under it).
	template <typename F> bool Receive(F&& on)
	{
		size_t budget = 1024 * 1024, messages = 0;
		bool first = true; // what is already in the buffer (left by a handler that stopped reading) comes first
		while (fd >= 0 && budget)
		{
			if (!first || rx.empty())
			{
				uint8_t buffer[16384];
				const ssize_t n = recv(fd, buffer, std::min(sizeof(buffer), budget), 0);
				if (n < 0 && Again())
					break;
				if (n <= 0)
				{
					// the other end closed (a close with our data still unread there comes as a reset)
					why = n == 0 || errno == ECONNRESET ? "closed" : "The netplay connection was lost.";
					return false;
				}
				last_rx = Now();
				budget -= size_t(n);
				rx.insert(rx.end(), buffer, buffer + n);
				if (rx.size() > kMaxState + 2 * kSmall)
				{
					why = "Netplay receive limit exceeded.";
					return false;
				}
			}
			first = false;
			size_t used = 0;
			while (rx.size() - used >= kHeader)
			{
				const uint8_t* h = rx.data() + used;
				const uint32_t magic = Get32(h), type = Get32(h + 4), size = Get32(h + 8);
				if (magic != kMagic || type < Hello || type > kLastMsg || size > kMaxState + kSmall ||
					(size > kSmall && !(type == Epoch && big_ok)))
				{
					why = "Invalid netplay packet.";
					return false;
				}
				if (rx.size() - used < kHeader + size)
					break;
				if (++messages > 4096)
				{
					why = "Excessive netplay message rate.";
					return false;
				}
				const State body(h + kHeader, h + kHeader + size);
				used += kHeader + size;
				const bool more = on(type, body);
				if (fd < 0)
					return false; // closed by the handler (rx is gone with it)
				if (!more)
				{
					rx.erase(rx.begin(), rx.begin() + long(used));
					return true;
				}
			}
			rx.erase(rx.begin(), rx.begin() + long(used));
		}
		return true;
	}
};
} // namespace

uint32_t Checksum(const uint8_t* data, size_t size)
{
	static uint32_t table[256];
	static bool ready = false;
	if (!ready)
	{
		for (uint32_t i = 0; i < 256; i++)
		{
			uint32_t c = i;
			for (int k = 0; k < 8; k++)
				c = (c >> 1) ^ (0xedb88320u & (0u - (c & 1u)));
			table[i] = c;
		}
		ready = true;
	}
	uint32_t crc = ~0u;
	for (size_t i = 0; i < size; ++i)
		crc = table[(crc ^ data[i]) & 0xff] ^ (crc >> 8);
	return ~crc;
}

std::string FirstDifference(const std::string& mine, const std::string& theirs)
{
	auto parse = [](const std::string& text) {
		std::vector<std::pair<std::string, std::string>> out;
		size_t pos = 0;
		while (pos < text.size())
		{
			size_t end = text.find('\n', pos);
			if (end == std::string::npos)
				end = text.size();
			const std::string line = text.substr(pos, end - pos);
			const size_t eq = line.find('=');
			if (!line.empty())
				out.emplace_back(eq == std::string::npos ? line : line.substr(0, eq),
					eq == std::string::npos ? "" : line.substr(eq + 1));
			pos = end + 1;
		}
		return out;
	};
	const auto a = parse(mine), b = parse(theirs);
	for (const auto& kv : a)
	{
		auto it = std::find_if(b.begin(), b.end(), [&](const std::pair<std::string, std::string>& o) { return o.first == kv.first; });
		if (it == b.end() || it->second != kv.second)
			return kv.first;
	}
	for (const auto& kv : b)
		if (std::find_if(a.begin(), a.end(), [&](const std::pair<std::string, std::string>& o) { return o.first == kv.first; }) == a.end())
			return kv.first;
	return "";
}

struct Session::Impl
{
	Hooks hooks;
	Status st;
	std::string identity, settings;
	int local = 1;
	int listener = -1;
	Conn host; // a joiner's connection to the host

	struct Client
	{
		Conn c;
		int stage = 0; // 0: Hello awaited, 1: in (its players taken), 2: about to be closed (refused)
		int mask = 0;  // its players
		uint32_t ready_epoch = 0;
		bool ready = false;
		bool paused = false;
		double since = 0;     // connected (stage 0) / asked to load the state (stage 1)
		double ping_at = 0;   // the last Ping sent
		uint32_t ping_token = 0;
		int ping_ms = -1;
		std::string where;
		std::map<uint32_t, uint32_t> hashes; // its state checksums by frame
	};
	std::vector<std::unique_ptr<Client>> clients;

	// the session's shape
	int players = 0, local_mask = 0;
	bool multitap = false;
	uint32_t epoch = 0;
	bool remote_paused = false; // a joiner: the host says someone is paused
	double phase_since = 0, ping_at = 0;
	uint32_t ping_token = 0;

	// rollback
	struct Frame
	{
		uint32_t number = 0;
		State state;
		Pads pads = {};
	};
	std::deque<Frame> history;
	std::array<std::map<uint32_t, Pad>, kMaxPlayers> confirmed;
	std::array<uint32_t, kMaxPlayers> next = {};
	std::array<Pad, kMaxPlayers> previous = {};
	std::map<uint32_t, Pads> locals;
	std::map<uint32_t, uint32_t> hashes;
	size_t state_size = 0;

	explicit Impl(Hooks h) : hooks(std::move(h)) {}
	~Impl() { Close(); }

	void Log(const char* fmt, ...) __attribute__((format(printf, 2, 3)))
	{
		if (!hooks.log)
			return;
		char line[512];
		va_list ap;
		va_start(ap, fmt);
		vsnprintf(line, sizeof(line), fmt, ap);
		va_end(ap);
		hooks.log(line);
	}
	void Notice(const char* fmt, int arg)
	{
		st.notice = fmt;
		st.notice_arg = arg;
		++st.event;
	}
	void ClearRollback()
	{
		history.clear();
		for (auto& c : confirmed)
			c.clear();
		next.fill(0);
		previous.fill(0);
		locals.clear();
		hashes.clear();
		for (auto& c : clients)
			c->hashes.clear();
		st.frame = 0;
	}
	void Close()
	{
		host.Close();
		for (auto& c : clients)
			c->c.Close();
		clients.clear();
		if (listener >= 0)
			close(listener);
		listener = -1;
		ClearRollback();
	}
	// The session stops. The sockets and the clients' records are let go by Finish, once the call that failed has
	// returned (it may be walking through them).
	void Fail(const char* why, const std::string& arg = "")
	{
		if (Failed())
			return;
		Log("[netplay] stopped: %s%s%s", why, arg.empty() ? "" : " ", arg.c_str());
		st.phase = Phase::Failed;
		st.error = why;
		st.error_arg = arg;
	}
	void Finish()
	{
		if (Failed() && (listener >= 0 || host.fd >= 0 || !clients.empty() || !history.empty()))
			Close();
	}
	bool Failed() const { return st.phase == Phase::Failed; }
	void SetPhase(Phase p)
	{
		st.phase = p;
		phase_since = Now();
	}
	// the players as the menus show them
	void Roster()
	{
		for (int i = 0; i < kMaxPlayers; i++)
		{
			Player& p = st.players[size_t(i)];
			p.used = (players >> i) & 1;
			p.local = (local_mask >> i) & 1;
			p.where.clear();
			p.ping_ms = -1;
			if (!p.used || p.local)
				continue;
			if (!st.host)
			{
				p.where = "";
				continue;
			}
			for (auto& c : clients)
				if ((c->mask >> i) & 1)
				{
					p.where = c->where;
					p.ping_ms = c->ping_ms;
				}
		}
		st.multitap = multitap;
		st.first_local = 0;
		for (int i = 0; i < kMaxPlayers; i++)
			if ((local_mask >> i) & 1)
			{
				st.first_local = i;
				break;
			}
		st.local_count = Bits(local_mask);
	}

	bool Begin(int players_here)
	{
		Close();
		st = {};
		if (players_here < 1 || players_here > kMaxPlayers || identity.empty() || identity.size() > 2048 ||
			settings.size() > 1024 || !hooks.save || !hooks.load || !hooks.run || !hooks.setup)
		{
			Fail("Invalid netplay setup.");
			return false;
		}
		local = players_here;
		players = local_mask = 0;
		multitap = false;
		epoch = 0;
		remote_paused = false;
		state_size = 0;
		return true;
	}

	// ---- the game's state -------------------------------------------------------------------------------
	uint32_t HashOf(const State& s) const
	{
		return hooks.hash ? hooks.hash(s) : Checksum(s.data(), s.size());
	}
	bool Save(State& s)
	{
		s.clear();
		if (!hooks.save(s) || s.empty() || s.size() > kMaxState)
		{
			Fail("This game's state is unavailable or too large for netplay.");
			return false;
		}
		if (state_size != s.size())
		{
			state_size = s.size();
			st.prediction_limit = int(std::max<size_t>(1, std::min<size_t>(8, kBudget / s.size() - 1)));
		}
		return true;
	}
	bool RemotePlayers() const
	{
		return (players & ~local_mask) != 0;
	}
	uint32_t MinNext() const
	{
		uint32_t m = std::numeric_limits<uint32_t>::max();
		for (int i = 0; i < kMaxPlayers; i++)
			if (((players & ~local_mask) >> i) & 1)
				m = std::min(m, next[size_t(i)]);
		return m;
	}
	Pad Predict(int slot, uint32_t frame) const
	{
		const auto& c = confirmed[size_t(slot)];
		auto p = c.upper_bound(frame);
		return p == c.begin() ? previous[size_t(slot)] : std::prev(p)->second;
	}
	Pads PadsFor(uint32_t frame) const
	{
		Pads pads = {};
		const auto mine = locals.find(frame);
		for (int i = 0; i < kMaxPlayers; i++)
		{
			if (!((players >> i) & 1))
				continue;
			if ((local_mask >> i) & 1)
				pads[size_t(i)] = mine != locals.end() ? mine->second[size_t(i)] : 0;
			else
				pads[size_t(i)] = Predict(i, frame);
		}
		return pads;
	}

	// ---- the host -----------------------------------------------------------------------------------------
	int FreeMask() const
	{
		return ((1 << kMaxPlayers) - 1) & ~players;
	}
	// Someone joined or left, a resynchronization, or the host's state changed: everyone gets the host's state and
	// starts again from frame 0 of a new epoch. With nobody else in, the host just plays on.
	void NewEpoch(const char* why)
	{
		players = local_mask;
		for (auto& c : clients)
			if (c->stage == 1)
				players |= c->mask;
		int top = 0;
		for (int i = 0; i < kMaxPlayers; i++)
			if ((players >> i) & 1)
				top = i;
		multitap = multitap || top >= 2;
		ClearRollback();
		Roster();
		bool anyone = false;
		for (auto& c : clients)
			anyone = anyone || c->stage == 1;
		Setup setup;
		setup.players = players;
		setup.multitap = multitap;
		setup.settings = settings;
		if (!hooks.setup(setup))
		{
			Fail("Netplay could not set up the game.");
			return;
		}
		if (!anyone)
		{
			SetPhase(Phase::Listening);
			Log("[netplay] hosting: nobody else in (%s)", why);
			return;
		}
		++epoch;
		State state;
		if (!Save(state))
			return;
		// the host takes the same way back into the state as the others (whatever loading fixes up, it does here too)
		if (!hooks.load(state, false))
		{
			Fail("This game's state cannot be restored.");
			return;
		}
		SetPhase(Phase::Synchronizing);
		st.epoch = epoch;
		Log("[netplay] epoch %u (%s): players %x, multitap %s, state %zu bytes", unsigned(epoch), why, unsigned(players),
			multitap ? "on" : "off", state.size());
		for (auto& c : clients)
		{
			if (c->stage != 1)
				continue;
			State body;
			Put32(body, epoch);
			body.push_back(uint8_t(players));
			body.push_back(uint8_t(multitap));
			body.push_back(uint8_t(c->mask));
			Put16(body, uint16_t(settings.size()));
			body.insert(body.end(), settings.begin(), settings.end());
			body.insert(body.end(), state.begin(), state.end());
			c->ready = false;
			c->since = Now();
			if (!c->c.Queue(Epoch, body))
				c->c.why = "Netplay send queue limit exceeded.";
		}
	}
	void Drop(size_t index, const char* why)
	{
		Client& c = *clients[index];
		const bool was_in = c.stage == 1;
		int first = 0;
		for (int i = 0; i < kMaxPlayers; i++)
			if ((c.mask >> i) & 1)
			{
				first = i;
				break;
			}
		Log("[netplay] %s: %s", c.where.c_str(), why);
		c.c.Close();
		clients.erase(clients.begin() + long(index));
		if (was_in)
		{
			Notice("Player %d left the game", first + 1);
			NewEpoch("a console left");
		}
		UpdatePauseAll();
	}
	void BroadcastPause()
	{
		State body{uint8_t(st.paused_any)};
		for (auto& c : clients)
			if (c->stage == 1)
				c->c.Queue(PauseAll, body);
	}
	void UpdatePauseAll()
	{
		bool any = st.paused_local;
		for (auto& c : clients)
			any = any || (c->stage == 1 && c->paused);
		if (any != st.paused_any)
		{
			st.paused_any = any;
			BroadcastPause();
		}
	}
	void Accept()
	{
		for (int tries = 0; tries < 4 && listener >= 0; tries++)
		{
			sockaddr_in from = {};
			socklen_t size = sizeof(from);
			const int fd = accept(listener, reinterpret_cast<sockaddr*>(&from), &size);
			if (fd < 0)
				return;
			if (clients.size() >= kMaxPlayers - 1)
			{
				close(fd);
				continue;
			}
			if (!Nonblocking(fd))
			{
				Log("[netplay] a connection couldn't be made nonblocking: errno %d (%s)", errno, strerror(errno));
				close(fd);
				continue;
			}
			if (!LowLatency(fd)) // best effort: the pads go out a little later without it
				Log("[netplay] TCP_NODELAY refused: errno %d (%s)", errno, strerror(errno));
			std::unique_ptr<Client> c(new Client);
			c->c.fd = fd;
			c->c.last_rx = c->c.last_tx = c->since = Now();
			char ip[INET_ADDRSTRLEN] = "?";
			inet_ntop(AF_INET, &from.sin_addr, ip, sizeof(ip));
			c->where = ip;
			Log("[netplay] %s connected", ip);
			clients.push_back(std::move(c));
		}
	}
	void RefuseClient(Client& c, uint8_t code, const std::string& detail)
	{
		State body{code};
		body.insert(body.end(), detail.begin(), detail.end());
		c.c.Queue(RefuseMsg, body);
		c.stage = 2;
		c.since = Now();
		Log("[netplay] %s refused (%u %s)", c.where.c_str(), unsigned(code), detail.c_str());
	}
	// false: the session changed (stop reading this client's messages for now)
	bool FromClient(Client& c, uint32_t type, const State& body)
	{
		if (type == Ping)
		{
			if (body.size() != 4)
				return Bad(c, "Invalid heartbeat.");
			c.c.Queue(Pong, body);
			return true;
		}
		if (type == Pong)
		{
			if (body.size() != 4)
				return Bad(c, "Invalid heartbeat.");
			if (Get32(body.data()) == c.ping_token)
				c.ping_ms = int((Now() - c.ping_at) * 1000 + 0.5);
			return true;
		}
		if (c.stage == 2)
			return true; // refused: only its goodbye is awaited
		if (c.stage == 0)
		{
			if (type != Hello || body.size() < 5 || body.size() > kSmall)
				return Bad(c, "Netplay handshake is incomplete.");
			const uint32_t proto = Get32(body.data());
			const int want = body[4];
			const std::string theirs(body.begin() + 5, body.end());
			if (proto != kProtocol)
			{
				RefuseClient(c, kProtocolDiffers, "proto");
				return true;
			}
			const std::string key = FirstDifference(identity, theirs);
			if (!key.empty())
			{
				RefuseClient(c, kDiffers, key);
				return true;
			}
			const int free_mask = FreeMask();
			if (want < 1 || want > kMaxPlayers || Bits(free_mask) < want)
			{
				RefuseClient(c, kFull, std::to_string(Bits(free_mask)));
				return true;
			}
			int mask = 0;
			for (int i = 0; i < kMaxPlayers && Bits(mask) < want; i++)
				if ((free_mask >> i) & 1)
					mask |= 1 << i;
			c.mask = mask;
			c.stage = 1;
			c.paused = false;
			c.c.big_ok = false;
			State welcome{uint8_t(mask)};
			c.c.Queue(Welcome, welcome);
			int first = 0;
			while (!((mask >> first) & 1))
				first++;
			Log("[netplay] %s joined: player(s) %x", c.where.c_str(), unsigned(mask));
			Notice("Player %d joined the game", first + 1);
			NewEpoch("a console joined");
			return false;
		}
		// stage 1
		if (type == Ready)
		{
			if (body.size() != 4)
				return Bad(c, "Invalid netplay ready message.");
			const uint32_t e = Get32(body.data());
			if (e > epoch)
				return Bad(c, "Invalid netplay ready message.");
			if (e == epoch && st.phase == Phase::Synchronizing)
			{
				c.ready = true;
				MaybeStart();
				return st.phase == Phase::Synchronizing; // started: read on in the new frame numbers
			}
			return true;
		}
		if (type == PauseMsg)
		{
			if (body.size() != 1 || body[0] > 1)
				return Bad(c, "Invalid pause message.");
			c.paused = body[0] != 0;
			UpdatePauseAll();
			return true;
		}
		if (type == Input)
		{
			// epoch, frame, then its players' pads (two bytes each, in player order)
			if (body.size() != 8 + 2 * size_t(Bits(c.mask)))
				return Bad(c, "Invalid input packet length.");
			const uint32_t e = Get32(body.data()), frame = Get32(body.data() + 4);
			if (e < epoch || st.phase != Phase::Playing || !c.ready)
				return true; // the state before this one: no longer counts
			if (e > epoch)
				return Bad(c, "Invalid netplay input sequence.");
			int first = 0;
			while (!((c.mask >> first) & 1))
				first++;
			if (frame != next[size_t(first)] || uint64_t(frame) > uint64_t(st.frame) + kMaxAhead ||
				confirmed[size_t(first)].size() >= kMaxQueued)
				return Bad(c, "Invalid netplay input sequence.");
			size_t at = 8;
			for (int i = 0; i < kMaxPlayers; i++)
				if ((c.mask >> i) & 1)
				{
					const Pad pad = Get16(body.data() + at);
					at += 2;
					if (pad & 0xf000)
						return Bad(c, "Invalid netplay input sequence.");
					confirmed[size_t(i)][frame] = pad;
					next[size_t(i)] = frame + 1;
				}
			// passed on to the other consoles
			State relay;
			Put32(relay, epoch);
			Put32(relay, frame);
			relay.push_back(uint8_t(c.mask));
			relay.insert(relay.end(), body.begin() + 8, body.end());
			for (auto& o : clients)
				if (o.get() != &c && o->stage == 1)
					o->c.Queue(Relay, relay);
			return true;
		}
		if (type == Hash)
		{
			if (body.size() != 12)
				return Bad(c, "Invalid state checksum packet.");
			const uint32_t e = Get32(body.data()), frame = Get32(body.data() + 4);
			if (e != epoch || st.phase != Phase::Playing)
				return true;
			if (frame % 60 || uint64_t(frame) > uint64_t(st.frame) + kMaxAhead || c.hashes.size() > 32)
				return Bad(c, "Invalid state checksum sequence.");
			c.hashes[frame] = Get32(body.data() + 8);
			return true;
		}
		return Bad(c, "Unexpected netplay message.");
	}
	bool Bad(Client& c, const char* why)
	{
		c.c.why = why;
		c.c.Close();
		return false;
	}
	void MaybeStart()
	{
		if (st.phase != Phase::Synchronizing)
			return;
		for (auto& c : clients)
			if (c->stage == 1 && !c->ready)
				return;
		State body;
		Put32(body, epoch);
		for (auto& c : clients)
			if (c->stage == 1)
				c->c.Queue(Start, body);
		ClearRollback();
		SetPhase(Phase::Playing);
		st.paused_any = !st.paused_any; // sent again below, as it is now
		UpdatePauseAll();
		Log("[netplay] epoch %u: every console has the state, playing", unsigned(epoch));
	}
	void PollHost()
	{
		if (listener >= 0 && clients.size() < kMaxPlayers - 1)
			Accept();
		const double now = Now();
		for (size_t i = 0; i < clients.size();)
		{
			Client& c = *clients[i];
			bool ok = c.c.Flush();
			if (ok && c.stage == 2 && !c.c.Pending())
			{
				// refused, and told why: closed once it had time to read it
				if (now - c.since > 1.0)
					ok = false;
			}
			if (ok)
				ok = c.c.Receive([&](uint32_t type, const State& body) { return FromClient(c, type, body); });
			if (ok && c.c.fd >= 0)
				ok = c.c.Flush();
			if (Failed())
				return;
			if (ok && c.c.fd >= 0)
			{
				if (now - c.c.last_rx > 20)
					c.c.why = "The other console stopped responding.", ok = false;
				else if (c.stage == 0 && now - c.since > 15)
					c.c.why = "Netplay handshake timed out.", ok = false;
				else if (c.stage == 1 && st.phase == Phase::Synchronizing && !c.ready && now - c.since > 90)
					c.c.why = "Netplay synchronization timed out.", ok = false;
			}
			if (!ok || c.c.fd < 0)
			{
				Drop(i, c.c.why.empty() ? "closed" : c.c.why.c_str());
				if (Failed())
					return;
				continue;
			}
			if (c.stage == 1 && now - c.ping_at > 1.0)
			{
				c.ping_at = now;
				c.ping_token = ++ping_token;
				State token;
				Put32(token, c.ping_token);
				c.c.Queue(Ping, token);
				c.c.Flush();
			}
			++i;
		}
		Roster();
	}

	// ---- a console that joined ----------------------------------------------------------------------------
	bool FromHost(uint32_t type, const State& body)
	{
		if (type == Ping)
		{
			if (body.size() != 4)
				return BadHost("Invalid heartbeat.");
			host.Queue(Pong, body);
			return true;
		}
		if (type == Pong)
		{
			if (body.size() != 4)
				return BadHost("Invalid heartbeat.");
			if (Get32(body.data()) == ping_token)
				st.ping_ms = int((Now() - ping_at) * 1000 + 0.5);
			return true;
		}
		if (type == RefuseMsg)
		{
			if (body.empty() || body.size() > 256)
				return BadHost("Invalid netplay packet.");
			const std::string detail(body.begin() + 1, body.end());
			if (body[0] == kFull)
				Fail("The game is full: no player left for this console.");
			else if (body[0] == kProtocolDiffers)
				Fail("The host runs another version of Snes9x PS5.");
			else if (detail == "app" || detail == "proto" || detail == "build")
				Fail("The host runs another version of Snes9x PS5.");
			else if (detail == "rom" || detail == "sram")
				Fail("The host is playing another game, or another version of it.");
			else
				Fail("A setting differs from the host's: %s", detail);
			return false;
		}
		if (st.phase == Phase::Handshake)
		{
			if (type != Welcome || body.size() != 1 || !body[0] || (body[0] & ~((1 << kMaxPlayers) - 1)) ||
				Bits(body[0]) != local)
				return BadHost("Netplay handshake is incomplete.");
			local_mask = body[0];
			host.big_ok = true;
			SetPhase(Phase::Synchronizing);
			if (st.paused_local) // paused since it asked to join (the Netplay screen is open): the others wait for it
				host.Queue(PauseMsg, State{1});
			Log("[netplay] in: player(s) %x, waiting for the game's state", unsigned(local_mask));
			return true;
		}
		if (type == Epoch)
		{
			if (body.size() < 9)
				return BadHost("Invalid netplay packet.");
			const uint32_t e = Get32(body.data());
			const int who = body[4], tap = body[5], mine = body[6];
			const size_t settings_size = Get16(body.data() + 7);
			if (e <= epoch || tap > 1 || (who & ~((1 << kMaxPlayers) - 1)) || !mine || (mine & ~who) ||
				Bits(mine) != local || body.size() < 9 + settings_size + 1)
				return BadHost("Invalid netplay packet.");
			epoch = e;
			players = who;
			local_mask = mine;
			multitap = tap != 0;
			Setup setup;
			setup.players = players;
			setup.multitap = multitap;
			setup.settings.assign(body.begin() + 9, body.begin() + 9 + long(settings_size));
			const State state(body.begin() + 9 + long(settings_size), body.end());
			if (state.size() > kMaxState)
				return BadHost("Invalid netplay packet.");
			ClearRollback();
			if (!hooks.setup(setup))
			{
				Fail("This console can't take the host's settings.");
				return false;
			}
			if (!hooks.load(state, false))
			{
				Fail("The host's game state could not be restored.");
				return false;
			}
			State check;
			if (!Save(check))
				return false;
			if (HashOf(check) != HashOf(state))
			{
				Fail("This game does not restore its state exactly: it can't be played over the network.");
				return false;
			}
			st.epoch = epoch;
			Roster();
			State ready;
			Put32(ready, epoch);
			host.Queue(Ready, ready);
			SetPhase(Phase::Synchronizing);
			Log("[netplay] epoch %u: the host's state loaded (%zu bytes), players %x, multitap %s", unsigned(epoch),
				state.size(), unsigned(players), multitap ? "on" : "off");
			return false;
		}
		if (type == Start)
		{
			if (body.size() != 4 || Get32(body.data()) > epoch)
				return BadHost("Invalid netplay packet.");
			if (Get32(body.data()) == epoch && st.phase == Phase::Synchronizing)
			{
				ClearRollback();
				SetPhase(Phase::Playing);
				Log("[netplay] epoch %u: playing", unsigned(epoch));
				return false;
			}
			return true;
		}
		if (type == PauseAll)
		{
			if (body.size() != 1 || body[0] > 1)
				return BadHost("Invalid pause message.");
			remote_paused = body[0] != 0;
			st.paused_any = remote_paused || st.paused_local;
			return true;
		}
		if (type == Relay)
		{
			if (body.size() < 9)
				return BadHost("Invalid input packet length.");
			const uint32_t e = Get32(body.data()), frame = Get32(body.data() + 4);
			const int mask = body[8];
			if (e < epoch || st.phase != Phase::Playing)
				return true;
			if (e > epoch || !mask || (mask & ~players) || (mask & local_mask) ||
				body.size() != 9 + 2 * size_t(Bits(mask)))
				return BadHost("Invalid netplay input sequence.");
			size_t at = 9;
			for (int i = 0; i < kMaxPlayers; i++)
				if ((mask >> i) & 1)
				{
					const Pad pad = Get16(body.data() + at);
					at += 2;
					if (frame != next[size_t(i)] || uint64_t(frame) > uint64_t(st.frame) + kMaxAhead || (pad & 0xf000) ||
						confirmed[size_t(i)].size() >= kMaxQueued)
						return BadHost("Invalid netplay input sequence.");
					confirmed[size_t(i)][frame] = pad;
					next[size_t(i)] = frame + 1;
				}
			return true;
		}
		return BadHost("Unexpected netplay message.");
	}
	bool BadHost(const char* why)
	{
		Fail(why);
		return false;
	}
	void PollJoiner()
	{
		const double now = Now();
		if (st.phase == Phase::Connecting)
		{
			pollfd p = {host.fd, POLLOUT, 0};
			const int ready = poll(&p, 1, 0);
			if (ready < 0 && !Again())
			{
				Fail("Netplay connection failed.");
				return;
			}
			if (ready > 0)
			{
				int error = 0;
				socklen_t size = sizeof(error);
				if (getsockopt(host.fd, SOL_SOCKET, SO_ERROR, &error, &size) < 0 || error)
				{
					Log("[netplay] connection refused or unreachable: errno %d (%s)", error, strerror(error));
					Fail("Could not connect. Check the host's IP address, the port, and the host's router.");
					return;
				}
				if (!LowLatency(host.fd)) // best effort, as on the host
					Log("[netplay] TCP_NODELAY refused: errno %d (%s)", errno, strerror(errno));
				host.last_rx = host.last_tx = now;
				SetPhase(Phase::Handshake);
				State hello;
				Put32(hello, kProtocol);
				hello.push_back(uint8_t(local));
				hello.insert(hello.end(), identity.begin(), identity.end());
				host.Queue(Hello, hello);
			}
			else
			{
				if (now - phase_since > 15)
					Fail("Netplay connection timed out.");
				return;
			}
		}
		// read first: a host that closed is said as such, not as a failed send
		// read until the session changed shape (a new state) and then on, so a whole burst is taken at once
		for (int rounds = 0; rounds < 8 && !Failed() && host.fd >= 0; rounds++)
		{
			bool stopped = false;
			const bool ok = host.Receive([&](uint32_t type, const State& body) {
				const bool more = FromHost(type, body);
				stopped = stopped || !more;
				return more;
			});
			if (Failed())
				return;
			if (!ok)
			{
				Fail(host.why == "closed" ? "The host closed the session." : host.why.c_str());
				return;
			}
			if (!stopped)
				break;
		}
		if (!host.Flush())
		{
			Fail("The netplay connection was lost.");
			return;
		}
		if (host.fd < 0)
		{
			Fail(host.why.empty() ? "The netplay connection was lost." : host.why.c_str());
			return;
		}
		if (now - host.last_rx > 20)
		{
			Fail("The host stopped responding.");
			return;
		}
		if (st.phase == Phase::Handshake && now - phase_since > 15)
		{
			Fail("The host did not answer.");
			return;
		}
		if (st.phase == Phase::Synchronizing && now - phase_since > 90)
		{
			Fail("Netplay synchronization timed out.");
			return;
		}
		if (now - ping_at > 1.0 && st.phase != Phase::Handshake)
		{
			ping_at = now;
			State token;
			Put32(token, ++ping_token);
			host.Queue(Ping, token);
			host.Flush();
		}
	}

	void Poll()
	{
		if (st.phase == Phase::Off || Failed())
			return;
		if (st.host)
			PollHost();
		else
			PollJoiner();
	}

	// ---- frames -------------------------------------------------------------------------------------------
	bool Reconcile()
	{
		if (st.phase != Phase::Playing)
			return !Failed();
		auto dirty = history.end();
		for (auto p = history.begin(); p != history.end() && dirty == history.end(); ++p)
			for (int i = 0; i < kMaxPlayers; i++)
			{
				if (!(((players & ~local_mask) >> i) & 1))
					continue;
				const auto& c = confirmed[size_t(i)];
				auto actual = c.find(p->number);
				if (actual != c.end() && actual->second != p->pads[size_t(i)])
				{
					dirty = p;
					break;
				}
			}
		if (dirty != history.end())
		{
			if (!hooks.load(dirty->state, true))
			{
				Fail("Rollback state restore failed.");
				return false;
			}
			++st.rollbacks;
			for (auto p = dirty; p != history.end(); ++p)
			{
				if (p != dirty && !Save(p->state))
					return false;
				p->pads = PadsFor(p->number);
				hooks.run(p->pads, false);
				++st.replayed;
			}
		}
		const uint32_t min_next = MinNext();
		for (const auto& frame : history)
			if (frame.number && frame.number % 60 == 0 && min_next >= frame.number && !hashes.count(frame.number))
			{
				const uint32_t h = HashOf(frame.state);
				hashes[frame.number] = h;
				if (!st.host)
				{
					State body;
					Put32(body, epoch);
					Put32(body, frame.number);
					Put32(body, h);
					host.Queue(Hash, body);
				}
			}
		if (st.host)
			for (auto& c : clients)
			{
				if (c->stage != 1)
					continue;
				for (auto p = c->hashes.begin(); p != c->hashes.end();)
				{
					auto mine = hashes.find(p->first);
					if (mine == hashes.end())
					{
						if (!hashes.empty() && p->first < hashes.begin()->first)
							p = c->hashes.erase(p); // older than anything kept here
						else
							++p;
						continue;
					}
					if (mine->second != p->second)
					{
						Log("[netplay] %s: the game differs at frame %u (%08x here, %08x there): sending the state again",
							c->where.c_str(), unsigned(p->first), unsigned(mine->second), unsigned(p->second));
						++st.resyncs;
						Notice("The consoles disagreed: the game was synchronized again", 0);
						NewEpoch("a resynchronization");
						return !Failed();
					}
					p = c->hashes.erase(p);
				}
			}
		while (hashes.size() > 64)
			hashes.erase(hashes.begin());
		while (history.size() > 1 && history.front().number + 1 < min_next)
		{
			locals.erase(history.front().number);
			history.pop_front();
		}
		if (!history.empty())
			for (int i = 0; i < kMaxPlayers; i++)
			{
				auto& c = confirmed[size_t(i)];
				while (!c.empty() && c.begin()->first < history.front().number)
				{
					previous[size_t(i)] = c.begin()->second;
					c.erase(c.begin());
				}
			}
		return !Failed();
	}

	void SendLocal(uint32_t frame, const Pads& pads)
	{
		State body;
		Put32(body, epoch);
		Put32(body, frame);
		if (st.host)
			body.push_back(uint8_t(local_mask));
		for (int i = 0; i < kMaxPlayers; i++)
			if ((local_mask >> i) & 1)
				Put16(body, pads[size_t(i)]);
		if (st.host)
		{
			for (auto& c : clients)
				if (c->stage == 1)
					c->c.Queue(Relay, body);
		}
		else
			host.Queue(Input, body);
	}

	Result Advance(const Pad* in)
	{
		Poll();
		if (Failed())
			return Result::Failed;
		Pads mine = {};
		for (int i = 0, k = 0; i < kMaxPlayers; i++)
			if ((local_mask >> i) & 1)
				mine[size_t(i)] = Pad(in[k++] & 0x0fff);
		if (st.host && st.phase == Phase::Listening)
		{
			// alone: the game runs as it would offline
			hooks.run(mine, true);
			++st.frame;
			return Result::Ran;
		}
		if (st.phase != Phase::Playing)
			return Result::Wait;
		if (!Reconcile())
			return Result::Failed;
		if (st.phase != Phase::Playing || st.paused_any)
			return Result::Wait;
		if (st.frame == std::numeric_limits<uint32_t>::max())
		{
			Fail("Netplay frame counter exhausted.");
			return Result::Failed;
		}
		const uint32_t min_next = MinNext();
		if (RemotePlayers() && st.frame >= min_next && st.frame - min_next >= uint32_t(st.prediction_limit))
		{
			// too far ahead of the slowest console: wait for its pads (sent already for the frames run)
			Poll();
			Reconcile();
			return Failed() ? Result::Failed : Result::Wait;
		}
		if (!locals.count(st.frame))
		{
			locals[st.frame] = mine;
			SendLocal(st.frame, mine);
		}
		Poll(); // this frame's pads out now, not at the next refresh
		if (Failed())
			return Result::Failed;
		if (!Reconcile())
			return Result::Failed;
		if (st.phase != Phase::Playing || st.paused_any)
			return Result::Wait;
		Frame frame;
		frame.number = st.frame;
		frame.pads = PadsFor(st.frame);
		if (!Save(frame.state))
			return Result::Failed;
		hooks.run(frame.pads, true);
		history.push_back(std::move(frame));
		++st.frame;
		if (!Reconcile())
			return Result::Failed;
		return Result::Ran;
	}
};

Session::Session(Hooks h) : m(new Impl(std::move(h))) {}
Session::~Session() = default;

bool Session::Host(uint16_t port, const std::string& identity, int local, const std::string& settings)
{
	m->identity = identity;
	m->settings = settings;
	if (!m->Begin(local))
		return false;
	m->st.host = true;
	if (!port)
	{
		m->Fail("Invalid netplay setup.");
		return false;
	}
	const int fd = socket(AF_INET, SOCK_STREAM, 0);
	if (fd < 0 || !Nonblocking(fd))
	{
		if (fd >= 0)
			close(fd);
		m->Fail("Could not open a netplay socket.");
		return false;
	}
	int yes = 1;
	setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
	sockaddr_in address = {};
	address.sin_family = AF_INET;
	address.sin_port = htons(port);
	address.sin_addr.s_addr = htonl(INADDR_ANY);
	if (bind(fd, reinterpret_cast<sockaddr*>(&address), sizeof(address)) < 0 || listen(fd, 4) < 0)
	{
		const int e = errno;
		close(fd);
		m->Log("[netplay] TCP %u: bind/listen failed, errno %d (%s)", unsigned(port), e, strerror(e));
		m->Fail("Could not host: the port may already be in use.");
		return false;
	}
	m->listener = fd;
	m->local_mask = (1 << local) - 1;
	m->players = m->local_mask;
	try
	{
		m->NewEpoch("hosting");
	}
	catch (const std::bad_alloc&)
	{
		m->Fail("Not enough memory for netplay.");
	}
	m->Finish();
	if (m->Failed())
		return false;
	m->Log("[netplay] hosting on TCP %u: %d player(s) here", unsigned(port), local);
	return true;
}

bool Session::Join(const std::string& ip, uint16_t port, const std::string& identity, int local)
{
	m->identity = identity;
	m->settings.clear();
	if (!m->Begin(local))
		return false;
	m->st.host = false;
	sockaddr_in address = {};
	address.sin_family = AF_INET;
	address.sin_port = htons(port);
	if (!port || inet_pton(AF_INET, ip.c_str(), &address.sin_addr) != 1)
	{
		m->Fail("Enter the host's IPv4 address (four numbers, as 192.168.0.10).");
		return false;
	}
	m->host.fd = socket(AF_INET, SOCK_STREAM, 0);
	if (m->host.fd < 0 || !Nonblocking(m->host.fd))
	{
		m->Fail("Could not open a netplay socket.");
		return false;
	}
	const int result = connect(m->host.fd, reinterpret_cast<sockaddr*>(&address), sizeof(address));
	if (result < 0 && errno != EINPROGRESS && errno != EWOULDBLOCK)
	{
		m->Log("[netplay] connect to %s:%u failed at once, errno %d (%s)", ip.c_str(), unsigned(port), errno, strerror(errno));
		m->Fail("Could not start the netplay connection.");
		return false;
	}
	m->SetPhase(Phase::Connecting);
	m->Log("[netplay] joining %s on TCP %u: %d player(s) here", ip.c_str(), unsigned(port), local);
	return true;
}

void Session::Stop()
{
	if (m->st.phase != Phase::Off && !m->Failed())
		m->Log("[netplay] disconnected (epoch %u, frame %u, %llu rollback(s), %llu frame(s) replayed, %llu resync(s))",
			unsigned(m->epoch), unsigned(m->st.frame), (unsigned long long)m->st.rollbacks,
			(unsigned long long)m->st.replayed, (unsigned long long)m->st.resyncs);
	m->Close();
	m->st.phase = Phase::Off;
}

void Session::Poll()
{
	try
	{
		m->Poll();
	}
	catch (const std::bad_alloc&)
	{
		m->Fail("Not enough memory for netplay.");
	}
	m->Finish();
}

void Session::Pause(bool paused)
{
	if (m->st.paused_local == paused)
		return;
	m->st.paused_local = paused;
	if (m->st.host)
		m->UpdatePauseAll();
	else
	{
		m->st.paused_any = paused || m->remote_paused;
		if (m->st.phase == Phase::Playing || m->st.phase == Phase::Synchronizing)
		{
			m->host.Queue(PauseMsg, State{uint8_t(paused)});
			m->host.Flush();
		}
	}
	m->Finish();
}

void Session::Resync()
{
	if (!m->st.host || (m->st.phase != Phase::Playing && m->st.phase != Phase::Synchronizing))
		return;
	try
	{
		m->NewEpoch("the host's game changed");
	}
	catch (const std::bad_alloc&)
	{
		m->Fail("Not enough memory for netplay.");
	}
	m->Finish();
}

Result Session::Advance(const Pad* local)
{
	Result r = Result::Failed;
	try
	{
		r = m->Advance(local);
	}
	catch (const std::bad_alloc&)
	{
		m->Fail("Not enough memory for netplay.");
	}
	m->Finish();
	return m->Failed() ? Result::Failed : r;
}

const Status& Session::GetStatus() const
{
	return m->st;
}

bool Session::Active() const
{
	return m->st.phase != Phase::Off && m->st.phase != Phase::Failed;
}
} // namespace netplay
