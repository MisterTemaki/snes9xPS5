// Snes9x PS5 frontend (2.13): this console's internet address, for the Netplay screen. It is the address the internet
// sees (the router's, the one the others enter to join over the internet), asked of a public service in the background
// (fe_publicip.cpp). It is shown on the Netplay screen only; on the console it is not written to the logs.
// SPDX-License-Identifier: MIT
#pragma once

#include <string>

namespace fe
{
namespace publicip
{
enum class State
{
	Idle,    // not asked yet
	Looking, // being asked
	Found,   // known (address)
	Failed   // no service answered with an address (no internet, or the services unreachable)
};

// Starts a lookup in the background, unless one is running or one found the address less than ten minutes ago.
void Lookup();

// Where the lookup is; the address once found. (A lookup in flight when the app leaves just ends with it.)
State Current(std::string* address);
} // namespace publicip
} // namespace fe
