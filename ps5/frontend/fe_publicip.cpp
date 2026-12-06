// Snes9x PS5 frontend (2.13): this console's internet address (fe_publicip.h).
//
// One background thread asks, in turn, services that answer a request with the address it came from, as plain text:
// api.ipify.org, ipv4.icanhazip.com and checkip.amazonaws.com (IPv4: netplay joins by an IPv4 address). An answer counts
// only when it reads as an IPv4 address. The console's own HTTPS (fe::Http, libSceHttp2) makes the requests.
// SPDX-License-Identifier: MIT

#include "fe_publicip.h"

#include "fe_http.h"

#include "OrbisPaths.h"

#include <arpa/inet.h>
#include <cstdlib>
#include <ctime>
#include <mutex>
#include <thread>
#include <vector>

namespace fe
{
namespace publicip
{
namespace
{
double Seconds()
{
	timespec ts = {};
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return ts.tv_sec + ts.tv_nsec / 1e9;
}

// The services, in the order asked; the host tests give their own (SNES9X_PUBLIC_IP_URL: one URL).
std::vector<std::string> Services()
{
	if (const char* url = getenv("SNES9X_PUBLIC_IP_URL"))
		return {url};
	return {"https://api.ipify.org", "https://ipv4.icanhazip.com", "https://checkip.amazonaws.com"};
}

// "203.0.113.7\n" -> "203.0.113.7"; anything else (an error page, an IPv6 address) -> ""
std::string AddressIn(const std::vector<uint8_t>& body)
{
	std::string text(body.begin(), body.end());
	const size_t first = text.find_first_not_of(" \t\r\n");
	const size_t last = text.find_last_not_of(" \t\r\n");
	if (first == std::string::npos || last - first + 1 > 15)
		return "";
	text = text.substr(first, last - first + 1);
	in_addr a = {};
	return inet_pton(AF_INET, text.c_str(), &a) == 1 ? text : "";
}

struct Worker
{
	std::mutex m;
	State state = State::Idle;
	std::string address;
	double found_at = 0;
	std::thread thread;
	bool running = false;
	Http http; // used by the thread only, but Abort (any thread)

	~Worker() // the app leaving: the request in flight stopped, the thread waited for
	{
		http.Abort();
		if (thread.joinable())
			thread.join();
	}

	void Run()
	{
		std::string found;
		for (const std::string& url : Services())
		{
			http.SetDeadline(Seconds() + 8); // a service that doesn't answer leaves time for the next
			std::vector<uint8_t> body;
			const int status = http.Get(url, body, 256);
			found = status == 200 ? AddressIn(body) : "";
			OrbisLog("[netplay] internet address: %s %s", url.c_str(),
				!found.empty() ? "answered" : status == 200 ? "answered something else" : "did not answer");
			if (!found.empty() || http.Offline())
				break;
		}
		http.Term();
#ifndef __PROSPERO__
		if (!found.empty())
			OrbisLog("[netplay] internet address (host build): %s", found.c_str()); // the tests read it; not on a console
#endif
		std::lock_guard<std::mutex> lock(m);
		state = found.empty() ? State::Failed : State::Found;
		if (!found.empty())
		{
			address = found;
			found_at = Seconds();
		}
		running = false;
	}
};

Worker& W()
{
	static Worker w;
	return w;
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
	if (w.thread.joinable())
		w.thread.join(); // the last lookup, finished
	std::lock_guard<std::mutex> lock(w.m);
	w.running = true;
	if (w.state != State::Found)
		w.state = State::Looking; // (a known address stays shown while it is asked again)
	try
	{
		w.thread = std::thread([&w] { w.Run(); });
	}
	catch (const std::exception&)
	{
		w.running = false;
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
