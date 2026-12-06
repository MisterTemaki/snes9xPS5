// Snes9x PS5 frontend (2.13): this console's internet address (fe_publicip.h).
//
// One background thread asks, in turn, services that answer a request with the address it came from, as plain text:
// api.ipify.org, ipv4.icanhazip.com and checkip.amazonaws.com (IPv4: netplay joins by an IPv4 address). It asks over
// plain HTTP on the console's own sockets: after the jailbreak the console's HTTPS (libSceHttp2) fails in the app, while
// sockets work (netplay's). The answer is only shown, and counts only when it reads as an IPv4 address.
// SPDX-License-Identifier: MIT

#include "fe_publicip.h"

#include "OrbisPaths.h"
#include "ProsperoSce.h"
#include "ProsperoThread.h"

#include <arpa/inet.h>
#include <cerrno>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <fcntl.h>
#include <mutex>
#include <netdb.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>
#include <vector>

#ifdef __PROSPERO__
extern "C" {
int sceNetResolverCreate(const char* name, int pool, int flags);
int sceNetResolverStartNtoa(int resolver, const char* hostname, uint32_t* addr, int timeout_us, int retries, int flags);
int sceNetResolverDestroy(int resolver);
}
#endif

namespace fe
{
namespace publicip
{
namespace
{
constexpr int kTimeoutMs = 5000; // to connect, and for each send and read

double Seconds()
{
	timespec ts = {};
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return ts.tv_sec + ts.tv_nsec / 1e9;
}

// The services, in the order asked; the host tests give their own (SNES9X_PUBLIC_IP_URL: one http:// URL).
std::vector<std::string> Services()
{
	if (const char* url = getenv("SNES9X_PUBLIC_IP_URL"))
		return {url};
	return {"http://api.ipify.org/", "http://ipv4.icanhazip.com/", "http://checkip.amazonaws.com/"};
}

// "203.0.113.7\n" -> "203.0.113.7"; anything else (an error page, an IPv6 address) -> ""
std::string AddressIn(const std::string& body)
{
	const size_t first = body.find_first_not_of(" \t\r\n");
	const size_t last = body.find_last_not_of(" \t\r\n");
	if (first == std::string::npos || last - first + 1 > 15)
		return "";
	const std::string text = body.substr(first, last - first + 1);
	in_addr a = {};
	return inet_pton(AF_INET, text.c_str(), &a) == 1 ? text : "";
}

// The host's IPv4 address: a number as it is, else the C library's resolver, else (on the console) libSceNet's, as the
// helper's downloads do it (fe_tlshttp.cpp). 0 when none.
uint32_t Resolve(const std::string& host)
{
	in_addr a = {};
	if (inet_pton(AF_INET, host.c_str(), &a) == 1)
		return a.s_addr;
	addrinfo hints = {};
	hints.ai_family = AF_INET;
	hints.ai_socktype = SOCK_STREAM;
	addrinfo* res = nullptr;
	uint32_t found = 0;
	if (getaddrinfo(host.c_str(), nullptr, &hints, &res) == 0)
		for (addrinfo* r = res; r && !found; r = r->ai_next)
			if (r->ai_family == AF_INET && r->ai_addrlen >= sizeof(sockaddr_in))
				found = reinterpret_cast<sockaddr_in*>(r->ai_addr)->sin_addr.s_addr;
	if (res)
		freeaddrinfo(res);
#ifdef __PROSPERO__
	if (!found)
	{
		static int pool = -1;
		if (pool < 0)
		{
			sceNetInit();
			pool = sceNetPoolCreate("publicip-dns", 16 * 1024, 0);
		}
		const int r = pool >= 0 ? sceNetResolverCreate("publicip-dns", pool, 0) : -1;
		uint32_t addr = 0;
		if (r >= 0 && sceNetResolverStartNtoa(r, host.c_str(), &addr, kTimeoutMs * 1000, 2, 0) == 0)
			found = addr;
		if (r >= 0)
			sceNetResolverDestroy(r);
	}
#endif
	return found;
}

// GET http://host[:port]/path: the body when the answer is "200", else "" (why says what went wrong).
std::string Get(const std::string& url, std::string* why)
{
	if (url.compare(0, 7, "http://") != 0)
	{
		*why = "not an http:// address";
		return "";
	}
	const size_t slash = url.find('/', 7);
	std::string host = url.substr(7, slash == std::string::npos ? std::string::npos : slash - 7);
	const std::string path = slash == std::string::npos ? "/" : url.substr(slash);
	int port = 80;
	if (const size_t colon = host.find(':'); colon != std::string::npos)
	{
		port = atoi(host.c_str() + colon + 1);
		host.resize(colon);
	}
	sockaddr_in sa = {};
	sa.sin_family = AF_INET;
	sa.sin_port = htons(uint16_t(port));
	sa.sin_addr.s_addr = Resolve(host);
	if (!sa.sin_addr.s_addr)
	{
		*why = "no address for its name";
		return "";
	}
	const int s = socket(AF_INET, SOCK_STREAM, 0);
	if (s < 0)
	{
		*why = "socket: errno " + std::to_string(errno);
		return "";
	}
	const int flags = fcntl(s, F_GETFL, 0);
	fcntl(s, F_SETFL, flags | O_NONBLOCK);
	int err = connect(s, reinterpret_cast<const sockaddr*>(&sa), sizeof(sa)) == 0 ? 0 : errno;
	if (err == EINPROGRESS)
	{
		pollfd p = {s, POLLOUT, 0};
		const int pr = poll(&p, 1, kTimeoutMs);
		socklen_t len = sizeof(err);
		if (pr == 1)
			getsockopt(s, SOL_SOCKET, SO_ERROR, &err, &len);
		else
			err = pr == 0 ? ETIMEDOUT : errno;
	}
	if (err != 0)
	{
		close(s);
		*why = "connect: errno " + std::to_string(err);
		return "";
	}
	fcntl(s, F_SETFL, flags & ~O_NONBLOCK);
	timeval tv = {kTimeoutMs / 1000, 0};
	setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
	setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
	const std::string request = "GET " + path + " HTTP/1.0\r\nHost: " + host + "\r\nUser-Agent: Snes9xPS5/" SNES9X_PS5_VERSION
		"\r\nAccept: text/plain\r\nConnection: close\r\n\r\n";
#ifdef MSG_NOSIGNAL
	const int send_flags = MSG_NOSIGNAL;
#else
	const int send_flags = 0; // (the app ignores SIGPIPE: ProsperoCrash.cpp)
#endif
	if (send(s, request.data(), request.size(), send_flags) != ssize_t(request.size()))
	{
		close(s);
		*why = "send: errno " + std::to_string(errno);
		return "";
	}
	std::string answer;
	char buf[1024];
	for (;;)
	{
		const ssize_t n = recv(s, buf, sizeof(buf), 0);
		if (n <= 0)
			break;
		answer.append(buf, size_t(n));
		if (answer.size() > 8192) // an address is a few bytes: anything this long isn't one
			break;
	}
	close(s);
	const size_t head = answer.find("\r\n\r\n");
	if (answer.compare(0, 5, "HTTP/") != 0 || head == std::string::npos)
	{
		*why = answer.empty() ? "no answer" : "not an HTTP answer";
		return "";
	}
	const size_t sp = answer.find(' ');
	if (sp == std::string::npos || sp > head || answer.compare(sp + 1, 3, "200") != 0)
	{
		*why = "status " + answer.substr(sp == std::string::npos ? 0 : sp + 1, 3);
		return "";
	}
	return answer.substr(head + 4);
}

struct Worker
{
	std::mutex m;
	State state = State::Idle;
	std::string address;
	double found_at = 0;
	ps5::BigThread thread;
	bool running = false;

	void Run()
	{
		std::string found;
		for (const std::string& url : Services())
		{
			std::string why;
			const std::string body = Get(url, &why);
			found = AddressIn(body);
			OrbisLog("[netplay] internet address: %s %s%s", url.c_str(),
				!found.empty() ? "answered" : why.empty() ? "answered something else" : "did not answer: ", why.c_str());
			if (!found.empty())
				break;
		}
#ifndef __PROSPERO__
		if (!found.empty())
			OrbisLog("[netplay] internet address (host build): %s", found.c_str()); // the tests read it; not on a console
#endif
		std::lock_guard<std::mutex> lock(m);
		if (!found.empty())
		{
			state = State::Found;
			address = found;
			found_at = Seconds();
		}
		else if (state != State::Found)
			state = State::Failed; // (an address found before stays shown: it is most likely still the one)
		running = false;
	}
};

Worker& W()
{
	static Worker* w = new Worker; // never destroyed: the app leaves with _exit (a lookup in flight just ends with it)
	return *w;
}
} // namespace

void Lookup()
{
	Worker& w = W();
	{
		std::lock_guard<std::mutex> lock(w.m);
		if (w.running || (w.state == State::Found && Seconds() - w.found_at < 600))
			return;
	}
	w.thread.join(); // the last lookup, finished
	std::lock_guard<std::mutex> lock(w.m);
	w.running = true;
	if (w.state != State::Found)
		w.state = State::Looking; // (a known address stays shown while it is asked again)
	w.thread = ps5::BigThread([&w] { w.Run(); }, 256 * 1024);
	if (!w.thread.joinable())
	{
		w.running = false;
		if (w.state != State::Found)
			w.state = State::Failed;
	}
}

State Current(std::string* address)
{
	Worker& w = W();
	std::lock_guard<std::mutex> lock(w.m);
	if (address)
		*address = w.address;
	return w.state;
}
} // namespace publicip
} // namespace fe
