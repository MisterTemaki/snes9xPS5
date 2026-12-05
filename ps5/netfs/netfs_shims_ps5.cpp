// Snes9x PS5 netfs: what libsmb2 and libnfs need from the console's libc and a native title cannot give them.
// Linked in with --wrap (NETFS_WRAPPED_PS5 in the Makefile), PS5 build only:
//
//  - fcntl(fd, F_SETFL/F_GETFL) on a socket: the console's own fcntl first (it works in SwanStationPS5's libnfs on
//    a console); if it refuses, setsockopt(SO_NBIO), the console's own switch, and getsockopt to read it back.
//  - (up to 2.11 also getaddrinfo / freeaddrinfo: the system's jumps to address 0 in a native title. They are
//    now mitrt's, with the rest of <netdb.h>: mitrt/src/ps5rt_netdb.cpp, on libSceNet's resolver, the same way, in
//    place of the SDK's GPL libc.a(netdb.o), which libnfs's getnameinfo and libsmb2's getprotobyname brought in.)
//
// UNVERIFIED on a console (spike S2 in the plan): SO_NBIO's value. It is Sony's documented name; the number is
// taken from the SDK headers of other homebrew.
//
// SPDX-License-Identifier: MIT
#ifdef __PROSPERO__

#include <arpa/inet.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <sys/socket.h>

#include <cstdarg>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <mutex>

#include "ProsperoSce.h"

#ifndef SO_NBIO
#define SO_NBIO 0x1200
#endif

extern "C"
{
int __real_fcntl(int fd, int cmd, ...);

int __wrap_fcntl(int fd, int cmd, ...)
{
	va_list ap;
	va_start(ap, cmd);
	long arg = va_arg(ap, long); // an int or a pointer; both travel in the same register
	va_end(ap);
	// The console's own fcntl first (SwanStationPS5's libnfs sets O_NONBLOCK on its sockets with it, and works);
	// SO_NBIO only if that is refused.
	const int r = __real_fcntl(fd, cmd, arg);
	if (r != -1 && cmd == F_GETFL && !(r & O_NONBLOCK))
	{
		// an earlier F_SETFL may have gone through SO_NBIO (the real fcntl refused it then): its flag is the truth
		int on = 0;
		socklen_t len = sizeof on;
		if (getsockopt(fd, SOL_SOCKET, SO_NBIO, &on, &len) == 0 && on)
			return r | O_NONBLOCK;
		return r;
	}
	if (r != -1 && cmd == F_SETFL)
	{
		// 2.10 (as Stella PS5's): an earlier F_SETFL may have fallen back to SO_NBIO; when it is on, it follows this one
		// too (clearing O_NONBLOCK through the console's fcntl would otherwise leave the socket non-blocking)
		int on = 0;
		socklen_t len = sizeof on;
		const int want = (arg & O_NONBLOCK) != 0;
		if (getsockopt(fd, SOL_SOCKET, SO_NBIO, &on, &len) == 0 && on && !want)
			setsockopt(fd, SOL_SOCKET, SO_NBIO, &want, sizeof want);
		return r;
	}
	if (r != -1 || (cmd != F_SETFL && cmd != F_GETFL))
		return r;
	if (cmd == F_SETFL)
	{
		int on = (arg & O_NONBLOCK) != 0;
		if (setsockopt(fd, SOL_SOCKET, SO_NBIO, &on, sizeof on) == 0)
			return 0;
	}
	else
	{
		int on = 0;
		socklen_t len = sizeof on;
		if (getsockopt(fd, SOL_SOCKET, SO_NBIO, &on, &len) == 0)
			return O_RDWR | (on ? O_NONBLOCK : 0);
	}
	return r;
}
}

#endif // __PROSPERO__
