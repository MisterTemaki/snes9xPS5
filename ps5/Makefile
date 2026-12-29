# Snes9x PS5
#   make ps5    -> build/ps5/Snes9xPS5.elf   the payload to send with the PS5 Payload Manager / ELF loader: it
#                  installs or updates the dashboard app /data/homebrew/$(TITLE_ID)/ (Snes9x itself, icon
#                  included) and stays running as the helper that lets the app reach /data
#   make app    -> build/app/$(TITLE_ID)/     the app folder on its own (eboot.bin, sce_module/, sce_sys/)
#   make host   -> build/host/                Linux builds of the same code (PS5 calls faked by host/sce_host.cpp)
#   make test   -> host builds + tests/run-tests.sh
#   make dist   -> build/dist/Snes9xPS5-v$(VERSION).elf + snes9x-ps5-v$(VERSION)-src.zip (release names)
#   make send   -> sends Snes9xPS5.elf to $(PS5_HOST):$(PS5_PORT) with the SDK's prospero-deploy
#
# 1.6 follows PS5SX2's layout: eboot.bin is the emulator, a native PS5 title (the console gives the controller
# to the title in front only), and the payload is its installer and helper. Build order:
#   1. build/ps5/Snes9xPS5-helper.elf   the helper alone (payload); the app sends it to the ELF loader itself
#   2. build/app/$(TITLE_ID)/            eboot.bin = Snes9x + the helper from step 1 (native title, signed);
#                                        sce_module/libc.prx; sce_sys/param.json, icon0.png, pic0.dds, pic1.dds
#   3. build/ps5/Snes9xPS5.elf           installer + helper, with the app folder from step 2 built in
#
# Dependencies: the ps5-payload-dev SDK (v0.42 or newer, https://github.com/ps5-payload-dev/sdk) in
# $(PS5_PAYLOAD_SDK), with clang/lld 18 on the host. zlib is vendored in third_party/zlib.

PS5_PAYLOAD_SDK ?= /opt/ps5-payload-sdk
PS5_HOST ?= ps5
PS5_PORT ?= 9021
VERSION ?= 2.13
TITLE_ID ?= PPSA99922
# where the app looks for its updates (Settings, Updates): this repository's GitHub releases
UPDATE_REPO ?= MisterTemaki/snes9xPS5
APP_OUT := build/app/$(TITLE_ID)

ROOT := ..
ZLIB := third_party/zlib

CORE_SRC := apu/apu.cpp apu/bapu/dsp/sdsp.cpp apu/bapu/smp/smp.cpp apu/bapu/smp/smp_state.cpp \
	bsx.cpp c4.cpp c4emu.cpp cheats.cpp cheats2.cpp clip.cpp conffile.cpp controls.cpp cpu.cpp \
	cpuexec.cpp cpuops.cpp crosshairs.cpp dma.cpp dsp.cpp dsp1.cpp dsp2.cpp dsp3.cpp dsp4.cpp \
	fxinst.cpp fxemu.cpp gfx.cpp globals.cpp memmap.cpp obc1.cpp msu1.cpp ppu.cpp stream.cpp \
	sa1.cpp sa1cpu.cpp screenshot.cpp sdd1.cpp sdd1emu.cpp seta.cpp seta010.cpp seta011.cpp \
	seta018.cpp snapshot.cpp snes9x.cpp spc7110.cpp srtc.cpp tile.cpp tileimpl-n1x1.cpp \
	tileimpl-n2x1.cpp tileimpl-h2x1.cpp sha256.cpp bml.cpp movie.cpp fscompat.cpp loadzip.cpp
CORE_C_SRC := unzip/unzip.c unzip/ioapi.c

# netfs: network shares as folders (SMB and NFS), see netfs/netfs_backend.h. The protocol files are swapped
# in by the backend work: backend_smb.cpp / backend_nfs.cpp replace the stubs (which fail with "not built in").
NETFS_CORE_SRC := netfs/netfs_share.cpp netfs/netfs_core.cpp netfs/netfs_cache.cpp netfs/netfs_vfs.cpp netfs/netfs_wrap.cpp netfs/netfs_edit.cpp netfs/netfs_shims_ps5.cpp
# the libc calls netfs answers for /smb/... and /nfs/... paths (netfs/netfs_wrap.cpp has a __wrap_ function for each).
# They go into both links as --wrap, so a call anywhere in the app (the core, minizip, libc++'s file streams) lands
# in netfs first and is passed on to the real call when the path or handle is not netfs's.
NETFS_WRAPPED := fopen fclose fread fseek fseeko ftell ftello rewind feof ferror clearerr \
	fileno fgetc getc ungetc fgets fflush setvbuf flockfile funlockfile open close read pread lseek fstat stat lstat \
	access realpath opendir readdir closedir
# glibc only: the console's libc has no 64-bit variants (off_t is 64 bits), and minizip maps its fopen64 calls to
# fopen on FreeBSD targets (unzip/ioapi.h), so a --wrap of these would leave __real_* undefined in the console link.
# On the host, ioapi.h also turns stat and readdir into stat64 and readdir64 in files that include it first.
NETFS_WRAPPED_LFS64 := fopen64 fseeko64 ftello64 stat64 lstat64 fstat64 readdir64 open64 pread64 lseek64
# console only (netfs/netfs_shims_ps5.cpp): sockets that take SO_NBIO instead of fcntl. getaddrinfo and the rest of
# <netdb.h> are mitrt's (mitrt/src/ps5rt_netdb.cpp, on libSceNet's resolver), linked ahead of the SDK's libc.a (2.12).
NETFS_WRAPPED_PS5 := fcntl
NETFS_WRAP_LLD := $(foreach s,$(NETFS_WRAPPED) $(NETFS_WRAPPED_PS5),--wrap=$(s))
NETFS_WRAP_GCC := $(foreach s,$(NETFS_WRAPPED) $(NETFS_WRAPPED_LFS64),-Wl,--wrap=$(s))
NETFS_SMB_SRC := netfs/backend_smb.cpp
NETFS_NFS_SRC := netfs/backend_nfs.cpp
NETFS_SRC := $(NETFS_CORE_SRC) $(NETFS_SMB_SRC) $(NETFS_NFS_SRC)
# libsmb2 and libnfs (LGPL-2.1) are vendored into these folders, with their notices. While a folder is absent
# its list is empty and nothing is built (versions: third_party/libsmb2/README.snes9xps5, third_party/libnfs/PATCHES.md).
# libsmb2 is built from a config.h of ours (no CMake). It needs no
# PS4_PLATFORM: prospero-clang defines __FreeBSD__, which selects libsmb2's FreeBSD headers. Its fcntl calls reach the
# console shim through the --wrap list above; getaddrinfo, getnameinfo and getprotobyname are mitrt's.
LIBSMB2 := third_party/libsmb2
LIBNFS := third_party/libnfs
LIBSMB2_SRC := $(sort $(wildcard $(LIBSMB2)/lib/*.c))
LIBNFS_SRC := $(sort $(foreach d,lib mount nfs nfs4 portmap nlm nsm rquota,$(wildcard $(LIBNFS)/$(d)/*.c)))
LIBSMB2_INC := -I$(LIBSMB2)/include -I$(LIBSMB2)/include/smb2 -I$(LIBSMB2)/lib
LIBSMB2_FLAGS := -I$(LIBSMB2) $(LIBSMB2_INC) -DHAVE_CONFIG_H -D_FILE_OFFSET_BITS=64 '-D_U_=__attribute__((unused))'
LIBNFS_FLAGS := -DHAVE_CONFIG_H -I$(LIBNFS) -I$(LIBNFS)/include -I$(LIBNFS)/include/nfsc \
	$(addprefix -I$(LIBNFS)/,mount nfs nfs4 nlm nsm portmap rquota)
# netfs/backend_smb.cpp includes libsmb2's headers as system headers (they are not ours to keep -Werror clean)
%/port/netfs/backend_smb.o: EXTRA_FLAGS = $(patsubst -I%,-isystem %,$(LIBSMB2_INC))
%/port/netfs/backend_nfs.o: EXTRA_FLAGS = $(LIBNFS_FLAGS)
%/port/tests/test_netfs.o: EXTRA_FLAGS = -Inetfs

# the app (eboot.bin): the emulator and its frontend
EMU_SRC := coreorbis/main-boot.cpp \
	coreorbis/orbis-shims/orbis_paths.cpp coreorbis/orbis-shims/ProsperoNotify.cpp \
	coreorbis/orbis-shims/ProsperoVideo.cpp coreorbis/orbis-shims/ProsperoAudio.cpp \
	coreorbis/orbis-shims/ProsperoInput.cpp coreorbis/orbis-shims/ProsperoJailbreak.cpp \
	coreorbis/orbis-shims/ProsperoCrash.cpp coreorbis/orbis-shims/ProsperoCrt.cpp coreorbis/orbis-shims/ProsperoUpdate.cpp \
	frontend/fe_emu.cpp frontend/fe_menu.cpp frontend/fe_netscreen.cpp frontend/fe_osk.cpp frontend/fe_ui.cpp frontend/fe_settings.cpp frontend/fe_i18n.cpp frontend/fe_text.cpp \
	frontend/fe_games.cpp frontend/fe_http.cpp frontend/fe_covers.cpp frontend/fe_shelf.cpp frontend/fe_border.cpp frontend/fe_borderimg.cpp frontend/fe_borderfetch.cpp \
	frontend/fe_prefetch.cpp frontend/fe_coverfetch.cpp frontend/fe_coverworker.cpp frontend/fe_7z.cpp \
	frontend/fe_ra.cpp frontend/fe_ramenu.cpp frontend/fe_ranet.cpp frontend/fe_rahash.cpp frontend/fe_netplay.cpp frontend/fe_publicip.cpp $(NETFS_SRC)
# the payloads: the helper, and the installer (= helper + install)
# (the helper also downloads the covers in the background: fe_coverworker.cpp, with the app's HTTPS code; 2.10:
# ProsperoAppPlace.cpp, where the console runs the app from, reads the mount table there -- statfs / getfsstat, from
# libkernel_sys, which only a payload may load: the app's eboot never links it, tools/check_imports.py checks)
HELPER_SRC := coreorbis/orbis-shims/orbis_paths.cpp coreorbis/orbis-shims/ProsperoNotify.cpp \
	coreorbis/orbis-shims/ProsperoHelper.cpp coreorbis/orbis-shims/ProsperoMigrate.cpp coreorbis/orbis-shims/ProsperoCrash.cpp \
	coreorbis/orbis-shims/ProsperoUpdate.cpp coreorbis/orbis-shims/ProsperoAppPlace.cpp coreorbis/orbis-shims/ProsperoRaProxy.cpp \
	frontend/fe_http.cpp frontend/fe_coverfetch.cpp frontend/fe_coverworker.cpp frontend/fe_tlshttp.cpp
# the helper's own HTTPS (fe_tlshttp.cpp): Mbed TLS 3.6 (Apache-2.0), with fe_mbedtls_config.h on its default settings
MBEDTLS := frontend/third_party/mbedtls
MBEDTLS_SRC := $(sort $(wildcard $(MBEDTLS)/library/*.c))
MBEDTLS_FLAGS := -I$(MBEDTLS)/include -Ifrontend '-DMBEDTLS_USER_CONFIG_FILE="fe_mbedtls_config.h"'
INSTALLER_SRC := installer/installer_main.cpp $(HELPER_SRC) coreorbis/orbis-shims/ProsperoInstall.cpp

ZLIB_SRC := $(wildcard $(ZLIB)/*.c)

# 2.11: RetroAchievements' client library, rcheevos 12.5.0 (MIT, third_party/rcheevos/README.snes9xps5): rc_client, the
# server API, the runtime and the SNES hash (rhash, without the disc, encrypted and zip hashers: fe_rahash.cpp unpacks
# archives itself). C, built into the eboot and the host app; its headers and sources are prerequisites of its objects.
RCHEEVOS := third_party/rcheevos
RCHEEVOS_SRC := $(addprefix $(RCHEEVOS)/src/,rc_client.c rc_compat.c rc_util.c rc_version.c \
	rapi/rc_api_common.c rapi/rc_api_info.c rapi/rc_api_runtime.c rapi/rc_api_user.c \
	rcheevos/alloc.c rcheevos/condition.c rcheevos/condset.c rcheevos/consoleinfo.c rcheevos/format.c rcheevos/lboard.c \
	rcheevos/memref.c rcheevos/operand.c rcheevos/rc_validate.c rcheevos/richpresence.c rcheevos/runtime.c \
	rcheevos/runtime_progress.c rcheevos/trigger.c rcheevos/value.c rhash/hash.c rhash/hash_rom.c rhash/md5.c)
RCHEEVOS_HDR := $(wildcard $(RCHEEVOS)/include/*.h $(RCHEEVOS)/src/*.h $(RCHEEVOS)/src/*/*.h)
RCHEEVOS_FLAGS := -I$(RCHEEVOS)/include -I$(RCHEEVOS)/src -DRC_HASH_NO_DISC -DRC_HASH_NO_ENCRYPTED -DRC_HASH_NO_ZIP
# fe_ra.cpp prints rcheevos's version (src/rc_version.h)
%/port/frontend/fe_ra.o: EXTRA_FLAGS = -I$(RCHEEVOS)/src

# .7z archives (frontend/fe_7z.cpp): the LZMA SDK's 7z decoder (public domain, third_party/lzma7z/README.snes9xps5),
# single-threaded, no AES (an archive with a password is refused), no assembler. Every external symbol it defines is
# renamed s9x7z_* (s9x7z_prefix.h, forced into each of its files and included first by fe_7z.cpp), so it can't meet
# another LZMA SDK copy in the same link.
LZMA7Z := third_party/lzma7z
LZMA7Z_SRC := $(addprefix $(LZMA7Z)/,7zAlloc.c 7zArcIn.c 7zBuf.c 7zCrc.c 7zCrcOpt.c 7zDec.c 7zStream.c Bcj2.c Bra.c \
	Bra86.c BraIA64.c CpuArch.c Delta.c Lzma2Dec.c LzmaDec.c Ppmd7.c Ppmd7Dec.c)
LZMA7Z_FLAGS := -DZ7_ST -DZ7_PPMD_SUPPORT -DZ7_EXTRACT_ONLY -I$(LZMA7Z) -include $(LZMA7Z)/s9x7z_prefix.h
%/port/frontend/fe_7z.o: EXTRA_FLAGS = -I$(LZMA7Z)

INCS := -Inetfs -I$(ROOT) -I$(ROOT)/apu -I$(ROOT)/apu/bapu -I$(ROOT)/unzip -I$(ZLIB) \
	-Icoreorbis/include-orbis -Icoreorbis/orbis-shims -Ifrontend -I$(RCHEEVOS)/include
# the core's defines (the Snes9x core takes no version), and the port's: the core's plus what this build is
CORE_DEFS := -DRIGHTSHIFT_IS_SAR -DZLIB -DUNZIP_SUPPORT -DSEVENZIP_SUPPORT
DEFS := $(CORE_DEFS) -DSNES9X_PS5_VERSION='"$(VERSION)"' -DSNES9X_TITLE_ID='"$(TITLE_ID)"' -DSNES9X_UPDATE_REPO='"$(UPDATE_REPO)"'
# 2.10: every object built with DEFS depends on this file, which changes only when one of those values changes. Up to
# 2.9 a new VERSION (or TITLE_ID, UPDATE_REPO) rebuilt nothing: a release built over an earlier build kept the old
# version in the eboot and the payloads (the version the app tells the helper, the installer's notification, the
# shelf's line). The file is written while the Makefile is read (by make -n too), only when its text differs ...
DEFS_STAMP := build/defs.stamp
DEFS_TEXT := $(VERSION) $(TITLE_ID) $(UPDATE_REPO)
ifneq ($(shell cat $(DEFS_STAMP) 2>/dev/null),$(DEFS_TEXT))
$(shell mkdir -p build && printf '%s\n' '$(DEFS_TEXT)' >$(DEFS_STAMP))
endif
# ... and made again when something removed it after the Makefile was read (make clean ps5: clean deletes build/)
$(DEFS_STAMP):
	@mkdir -p $(dir $@) && printf '%s\n' '$(DEFS_TEXT)' >$@
WARN := -Wall -Wno-unused-function -Wno-unused-variable -Wno-unused-but-set-variable -Wno-missing-braces \
	-Wno-char-subscripts -Wno-deprecated-declarations -Wno-sign-compare -Wno-unused-value \
	-Wno-parentheses -Wno-unknown-warning-option
PORT_WARN := -Wall -Wextra -Werror -Wno-unused-parameter -Wno-missing-field-initializers

# the No-Intro name table built into fe_games.o; stb_image in fe_covers.o has warnings of its own
GAMEDB_DEFS := -DGAMEDB_TSV='"$(abspath frontend/data/snes-nointro.tsv)"' -DEXTRACRC_TSV='"$(abspath frontend/data/snes-extra-crc.tsv)"' -DDBART_TSV='"$(abspath frontend/data/snes-db-art.tsv)"'
%/port/frontend/fe_games.o: EXTRA_FLAGS = $(GAMEDB_DEFS)
%/port/frontend/fe_covers.o: EXTRA_FLAGS = -Wno-error -Wno-sign-compare -Wno-unused-but-set-variable -Wno-implicit-fallthrough -DCOVER_MANIFEST_TXT='"$(abspath frontend/data/snes-cover-index.txt)"' -DTITLE_MANIFEST_TXT='"$(abspath frontend/data/snes-title-index.txt)"' -DSNAP_MANIFEST_TXT='"$(abspath frontend/data/snes-snap-index.txt)"'
# the border pack code: the built-in frame is embedded in fe_border.o; stb_image in fe_borderimg.o has warnings of its own
%/port/frontend/fe_border.o: EXTRA_FLAGS = -DBORDER_DEFAULT_PNG='"$(abspath frontend/assets/borders/default.png)"'
# the names of the borders The Bezel Project has are embedded in fe_borderfetch.o (the pictures are downloaded, ADR 006)
%/port/frontend/fe_borderfetch.o: EXTRA_FLAGS = -DBORDER_INDEX_TXT='"$(abspath frontend/data/snes-border-index.txt)"'
%/port/frontend/fe_borderimg.o: EXTRA_FLAGS = -Wno-error -Wno-sign-compare -Wno-unused-but-set-variable -Wno-implicit-fallthrough
# the UI fonts (PS5SX2's: PCSX2's Roboto Regular and PromptFont) built into fe_text.o
%/port/frontend/fe_text.o: EXTRA_FLAGS = -DFE_FONT_DIR='"$(abspath frontend/assets/fonts)"' -Wno-error -Wno-sign-compare -Wno-unused-function
# the helper's HTTPS client: Mbed TLS's headers, and Mozilla's CA list built in
%/port/frontend/fe_tlshttp.o: EXTRA_FLAGS = $(MBEDTLS_FLAGS) -DCACERT_PEM='"$(abspath frontend/data/cacert.pem)"'
# the helper payload is installer_main.cpp without the install step
%/port/installer/helper_main.o: EXTRA_FLAGS = -DSNES9X_HELPER_ONLY

# What an object is built from besides its own source and headers, for both builds. 2.10: explicit targets. Up to 2.9
# these were pattern rules without a recipe (%/port/frontend/fe_games.o: frontend/data/...), which add no prerequisite
# to the rule that builds the object: a new No-Intro table, cover index, CA list, font, built-in border or LZMA SDK
# header left the old one in the eboot.
PS5_OUT := build/ps5
HOST_OUT := build/host
define OBJ_DEPS
$(PS5_OUT)/port/$(1).o $(HOST_OUT)/port/$(1).o: $(2)
endef
$(eval $(call OBJ_DEPS,frontend/fe_covers,frontend/data/snes-cover-index.txt frontend/data/snes-title-index.txt frontend/data/snes-snap-index.txt))
$(eval $(call OBJ_DEPS,frontend/fe_games,frontend/data/snes-nointro.tsv frontend/data/snes-extra-crc.tsv frontend/data/snes-db-art.tsv))
$(eval $(call OBJ_DEPS,frontend/fe_border,frontend/assets/borders/default.png))
$(eval $(call OBJ_DEPS,frontend/fe_borderfetch,frontend/data/snes-border-index.txt))
$(eval $(call OBJ_DEPS,frontend/fe_text,frontend/assets/fonts/Roboto-Regular.ttf frontend/assets/fonts/promptfont.otf frontend/assets/fonts/fa-brands-400.otf))
$(eval $(call OBJ_DEPS,frontend/fe_tlshttp,frontend/data/cacert.pem frontend/fe_mbedtls_config.h))
$(eval $(call OBJ_DEPS,frontend/fe_7z,$(wildcard $(LZMA7Z)/*.h)))
$(eval $(call OBJ_DEPS,frontend/fe_ra,$(RCHEEVOS_HDR)))
$(eval $(call OBJ_DEPS,frontend/fe_rahash,$(RCHEEVOS_HDR)))

# ---------------- PS5 ----------------
PS5_CC  := $(PS5_PAYLOAD_SDK)/bin/prospero-clang
PS5_CXX := $(PS5_PAYLOAD_SDK)/bin/prospero-clang++
# The PS5's CPU is Zen 2 (PS5SX2 builds with the same -march).
PS5_OPT := -O3 -fPIC -march=znver2 -fno-strict-aliasing
# the payloads: notifications, and the kernel access the helper needs (libkernel_sys: sceKernelGetAppInfo)
# the payload SDK's network libraries (its http2_get sample's), for the helper's cover downloads
PS5_PAYLOAD_LIBS := -lkernel_sys -lSceNet -lSceNetCtl -lSceSsl -lSceHttp2 -lpthread

PS5_CORE_OBJ := $(patsubst %.cpp,$(PS5_OUT)/core/%.o,$(CORE_SRC)) $(patsubst %.c,$(PS5_OUT)/core/%.o,$(CORE_C_SRC))
PS5_EMU_OBJ := $(patsubst %.cpp,$(PS5_OUT)/port/%.o,$(EMU_SRC))
PS5_MBEDTLS_OBJ := $(patsubst $(MBEDTLS)/library/%.c,$(PS5_OUT)/mbedtls/%.o,$(MBEDTLS_SRC))
PS5_HELPER_OBJ := $(PS5_OUT)/port/installer/helper_main.o $(patsubst %.cpp,$(PS5_OUT)/port/%.o,$(HELPER_SRC)) $(PS5_MBEDTLS_OBJ)
PS5_INSTALLER_OBJ := $(patsubst %.cpp,$(PS5_OUT)/port/%.o,$(INSTALLER_SRC)) $(PS5_MBEDTLS_OBJ)
PS5_ZLIB_OBJ := $(patsubst $(ZLIB)/%.c,$(PS5_OUT)/zlib/%.o,$(ZLIB_SRC))
PS5_LIBSMB2_OBJ := $(patsubst $(LIBSMB2)/%.c,$(PS5_OUT)/libsmb2/%.o,$(LIBSMB2_SRC))
PS5_LIBNFS_OBJ := $(patsubst $(LIBNFS)/%.c,$(PS5_OUT)/libnfs/%.o,$(LIBNFS_SRC))
PS5_LZMA7Z_OBJ := $(patsubst $(LZMA7Z)/%.c,$(PS5_OUT)/lzma7z/%.o,$(LZMA7Z_SRC))
PS5_RCHEEVOS_OBJ := $(patsubst $(RCHEEVOS)/src/%.c,$(PS5_OUT)/rcheevos/%.o,$(RCHEEVOS_SRC))

ps5: $(PS5_OUT)/Snes9xPS5.elf

$(PS5_OUT)/core/%.o: $(ROOT)/%.cpp
	@mkdir -p $(dir $@)
	$(PS5_CXX) -std=c++17 $(PS5_OPT) $(CORE_DEFS) $(INCS) $(WARN) -c -o $@ $<

$(PS5_OUT)/core/%.o: $(ROOT)/%.c
	@mkdir -p $(dir $@)
	$(PS5_CC) $(PS5_OPT) $(CORE_DEFS) $(INCS) -w -c -o $@ $<

$(PS5_OUT)/mbedtls/%.o: $(MBEDTLS)/library/%.c frontend/fe_mbedtls_config.h
	@mkdir -p $(dir $@)
	$(PS5_CC) -Os -fPIC -march=znver2 $(MBEDTLS_FLAGS) -c -o $@ $<

$(PS5_OUT)/port/%.o: %.cpp coreorbis/include-orbis/*.h coreorbis/orbis-shims/*.h frontend/*.h netfs/*.h $(DEFS_STAMP)
	@mkdir -p $(dir $@)
	$(PS5_CXX) -std=c++17 $(PS5_OPT) $(DEFS) $(INCS) $(PORT_WARN) $(EXTRA_FLAGS) -c -o $@ $<

$(PS5_OUT)/port/installer/helper_main.o: installer/installer_main.cpp coreorbis/include-orbis/*.h coreorbis/orbis-shims/*.h $(DEFS_STAMP)
	@mkdir -p $(dir $@)
	$(PS5_CXX) -std=c++17 $(PS5_OPT) $(DEFS) $(INCS) $(PORT_WARN) $(EXTRA_FLAGS) -c -o $@ $<

$(PS5_OUT)/zlib/%.o: $(ZLIB)/%.c
	@mkdir -p $(dir $@)
	$(PS5_CC) -O2 -fPIC -march=znver2 -DHAVE_UNISTD_H -I$(ZLIB) -w -c -o $@ $<

$(PS5_OUT)/libsmb2/%.o: $(LIBSMB2)/%.c
	@mkdir -p $(dir $@)
	$(PS5_CC) -O2 -fPIC -march=znver2 $(LIBSMB2_FLAGS) -w -c -o $@ $<

$(PS5_OUT)/libnfs/%.o: $(LIBNFS)/%.c
	@mkdir -p $(dir $@)
	$(PS5_CC) -O2 -fPIC -march=znver2 $(LIBNFS_FLAGS) -w -c -o $@ $<

$(PS5_OUT)/lzma7z/%.o: $(LZMA7Z)/%.c $(wildcard $(LZMA7Z)/*.h)
	@mkdir -p $(dir $@)
	$(PS5_CC) -O2 -fPIC -march=znver2 $(LZMA7Z_FLAGS) -w -c -o $@ $<

$(PS5_OUT)/rcheevos/%.o: $(RCHEEVOS)/src/%.c $(RCHEEVOS_HDR)
	@mkdir -p $(dir $@)
	$(PS5_CC) -O2 -fPIC -march=znver2 $(RCHEEVOS_FLAGS) -w -c -o $@ $<

# 2.13: the SDK's crt (the payloads' start-up code) must know the firmwares the payloads start on: it refuses to start
# on a version it has no case for (crt/kernel.c, __kernel_init), so a payload built with an older crt doesn't start at
# all there (the SDK's v0.45 stops at 14.10, v0.50 at 14.22; 14.23, 14.40 and 14.42 are on its master: 14.42 since
# dfcd88c, 2026-12-23). Its __kernel_init checked before a payload is linked, and each payload's own after
# (tools/check_sdk_firmware.py); the payloads are linked again when the SDK (its path, build/sdk.stamp) or its crt1.o
# changes. (NES FCEUmm PS5 1.3's, fceummPS5#3, as Genesis Plus GX PS5 2.5.0 has it.)
LLVM_OBJDUMP ?= $(firstword $(wildcard $(PS5_PAYLOAD_SDK)/bin/llvm-objdump) $(shell command -v llvm-objdump llvm-objdump-18 2>/dev/null) $(wildcard /usr/lib/llvm-18/bin/llvm-objdump) llvm-objdump)
SDK_CRT := $(PS5_PAYLOAD_SDK)/target/lib/crt1.o
SDK_STAMP := build/sdk.stamp
ifneq ($(shell cat $(SDK_STAMP) 2>/dev/null),$(PS5_PAYLOAD_SDK))
$(shell mkdir -p build && printf '%s\n' '$(PS5_PAYLOAD_SDK)' >$(SDK_STAMP))
endif
# (make clean ps5: clean deletes build/ after the line above wrote the stamp)
$(SDK_STAMP):
	@mkdir -p $(dir $@) && printf '%s\n' '$(PS5_PAYLOAD_SDK)' >$@
SDK_FIRMWARE_OK := $(PS5_OUT)/sdk-firmware.ok
$(SDK_FIRMWARE_OK): $(SDK_CRT) $(SDK_STAMP) tools/check_sdk_firmware.py
	@mkdir -p $(dir $@)
	python3 tools/check_sdk_firmware.py $(LLVM_OBJDUMP) $<
	@touch $@

# 1. the helper payload (built into the app, which sends it to the ELF loader when no helper answers)
$(PS5_OUT)/Snes9xPS5-helper.elf: $(PS5_HELPER_OBJ) $(SDK_FIRMWARE_OK) $(SDK_CRT)
	$(PS5_CXX) -o $@ $(filter-out $(SDK_CRT) $(SDK_FIRMWARE_OK),$^) $(PS5_PAYLOAD_LIBS)
	python3 tools/check_sdk_firmware.py $(LLVM_OBJDUMP) $@ || { rm -f $@; exit 1; }

$(PS5_OUT)/helper_data.o: coreorbis/orbis-shims/helper_data.cpp coreorbis/orbis-shims/ProsperoJailbreak.h $(PS5_OUT)/Snes9xPS5-helper.elf $(DEFS_STAMP)
	$(PS5_CXX) -std=c++17 $(PS5_OPT) $(DEFS) $(INCS) $(PORT_WARN) -DHELPER_ELF='"$(abspath $(PS5_OUT)/Snes9xPS5-helper.elf)"' -c -o $@ $<

# 3. the installer + helper, with the app folder built in
APP_FILES = $(APP_OUT)/eboot.bin $(APP_OUT)/sce_sys/param.json $(APP_OUT)/sce_sys/icon0.png $(APP_OUT)/sce_sys/pic0.dds \
	$(APP_OUT)/sce_sys/pic1.dds \
	$(APP_OUT)/sce_module/libc.prx
APP_DATA_DEFS = -DAPP_EBOOT='"$(abspath $(APP_OUT)/eboot.bin)"' -DAPP_PARAM='"$(abspath $(APP_OUT)/sce_sys/param.json)"' \
	-DAPP_ICON0='"$(abspath $(APP_OUT)/sce_sys/icon0.png)"' -DAPP_PIC0='"$(abspath $(APP_OUT)/sce_sys/pic0.dds)"' \
	-DAPP_PIC1='"$(abspath $(APP_OUT)/sce_sys/pic1.dds)"' \
	-DAPP_LIBC='"$(abspath $(APP_OUT)/sce_module/libc.prx)"' \
	$(if $(shell cmp -s app/sce_sys/pic0.dds app/sce_sys/pic1.dds && echo same),-DAPP_PIC1_IS_PIC0)

$(PS5_OUT)/install_data.o: coreorbis/orbis-shims/install_data.cpp coreorbis/orbis-shims/ProsperoInstall.h $(APP_FILES) $(DEFS_STAMP)
	$(PS5_CXX) -std=c++17 $(PS5_OPT) $(DEFS) $(INCS) $(PORT_WARN) $(APP_DATA_DEFS) -c -o $@ $<

$(PS5_OUT)/Snes9xPS5.elf: $(PS5_INSTALLER_OBJ) $(PS5_OUT)/install_data.o $(SDK_FIRMWARE_OK) $(SDK_CRT)
	$(PS5_CXX) -o $@ $(filter-out $(SDK_CRT) $(SDK_FIRMWARE_OK),$^) $(PS5_PAYLOAD_LIBS)
	python3 tools/check_sdk_firmware.py $(LLVM_OBJDUMP) $@ || { rm -f $@; exit 1; }
	@echo "built $@ ($$(stat -c %s $@) bytes)"

$(PS5_OUT)/Snes9xPS5-stripped.elf: $(PS5_OUT)/Snes9xPS5.elf
	$(PS5_PAYLOAD_SDK)/bin/prospero-strip -o $@ $<

strip: $(PS5_OUT)/Snes9xPS5-stripped.elf

# the release files, named with the version: build/dist/Snes9xPS5-v$(VERSION).elf and the sources zip
DIST := build/dist
# + the app folder as a stored zip with its manifest (Snes9xPS5-v$(VERSION)-$(TITLE_ID).zip): attach it to the GitHub
# release tagged v$(VERSION), so the app can update itself (Settings, Updates)
# 2.12: the release's notices (NOTICES-snes9x-v$(VERSION).txt, attached to the release beside the ELF and the app zip):
# the intro, then the whole of each licence of what the app and the payloads are built from
NOTICE_FILES := "Snes9x licence=../LICENSE" "MIT runtime (mitrt)=mitrt/LICENSE" \
	"The payload SDK's libc.a members=tools/sdk-libc-notices.txt" "zlib=third_party/zlib/LICENSE" \
	"LZMA SDK=third_party/lzma7z/License.txt" "libsmb2 (LGPL-2.1)=third_party/libsmb2/COPYING" \
	"libnfs (LGPL-2.1)=third_party/libnfs/COPYING" "libnfs's generated RPC code (BSD 2-Clause)=tools/notice-libnfs-bsd.txt" \
	"GNU Lesser General Public License 2.1 (libsmb2 and libnfs)=third_party/libsmb2/LICENCE-LGPL-2.1.txt" \
	"rcheevos=third_party/rcheevos/LICENSE" "Mbed TLS (the payloads)=frontend/third_party/mbedtls/LICENSE" \
	"CRT shaders=THIRD_PARTY_SHADERS.md" "Roboto Regular=tools/notice-roboto.txt" \
	"PromptFont=frontend/assets/fonts/promptfont-license" "Font Awesome Brands=frontend/assets/fonts/FontAwesome-LICENSE.txt" \
	"Apache License 2.0 (Roboto Regular, Mbed TLS; LLVM's libc++ adds its exception: llvm.org/LICENSE.txt)=tools/notice-apache-2.0.txt" \
	"GNU General Public License 3.0 (the payloads: the payload SDK's start-up and libc.a)=proto/native/COPYING"
NOTICES := $(DIST)/NOTICES-snes9x-v$(VERSION).txt
.PHONY: notices notices-always
notices: $(NOTICES)
# written again on every make dist (make_notices.py stops on a missing file): no listed licence is ever left stale
$(NOTICES): notices-always
	@mkdir -p $(dir $@)
	python3 -B tools/make_notices.py $@ "Snes9x PS5 $(VERSION): notices" tools/notices-intro.txt $(NOTICE_FILES)

dist: $(PS5_OUT)/Snes9xPS5.elf $(APP_FILES) $(NOTICES)
	@mkdir -p $(DIST)
	cp $< $(DIST)/Snes9xPS5-v$(VERSION).elf
	python3 tools/make_release_zip.py $(APP_OUT) $(TITLE_ID) $(DIST)/Snes9xPS5-v$(VERSION)-$(TITLE_ID).zip
	cd ../.. && rm -f $(abspath $(DIST))/snes9x-ps5-v$(VERSION)-src.zip && \
		zip -qr $(abspath $(DIST))/snes9x-ps5-v$(VERSION)-src.zip $(notdir $(abspath ..)) \
		-x '*/ps5/build/*' '*/proto/native/build/*' '*.o'
	@ls -l $(DIST)

send: $(PS5_OUT)/Snes9xPS5.elf
	$(PS5_PAYLOAD_SDK)/bin/prospero-deploy -h $(PS5_HOST) -p $(PS5_PORT) $<

# ---------------- the app (eboot.bin = Snes9x) ----------------
# 2. A native PS5 title linked the way PS5SX2 links its eboot (ps5/coreorbis/link-vk.sh): the start-up and
# operator new / delete of mitrt/ (MIT, our own: _start -> _init_env -> constructors -> main -> exit; mitrt/CLEANROOM.md
# says how it was written, from interface facts only), its <netdb.h> (ps5rt_netdb.o) and its C locale functions
# (mitrt/platform/src/ps5rt_locale.c), the emulator's objects (the same ones, compiled once), a PIE laid out by mitrt's
# linker script (mitrt/platform/link/ps5rt-pie.ld, MIT) against the SDK's system-module stubs and its static libc++/
# libc++abi/libunwind/libc, every defined symbol local (ps5rt-local.map); then ps5-native-tool link (SCE dynamic tables,
# process parameters) and self --sign. The folder carries sce_module/libc.prx, the C runtime module a native
# title needs (1.4/1.5 had none and the console stopped the app with PRX_SCE_MODULE_LOAD_ERROR, 0xa0020102), written by
# mitrt/tools/mkprx.py.
# (Up to 2.11 these were the boilerplate's app_crt.cpp, app_cpp_runtime.cpp and libc_builder, GPL-3.0-or-later, and the
# SDK's GPL libc.a(netdb.o) and libc.a(no-locale.o): none can be in a Snes9x program, whose licence is non-commercial.
# The boilerplate's linker scripts, ps5-pie.ld, ehframe.ld, app-symbols.map and localize.map, gave way to mitrt's two,
# which make the same PIE byte for byte (2.12: sha256 ef728ebb... for both). mitrt is ps5-native-runtime-mit 67bb3df,
# vendored whole, as in Temakix RetroStation's Super Nintendo program; only its runtime, ps5rt_locale.c and its linker
# scripts are used.)
NATIVE := proto/native
NATIVE_TOOL := $(NATIVE)/build/host/ps5-native-tool
MITRT := mitrt
LLD ?= ld.lld
# the SDK's llvm-nm (a wrapper that runs the LLVM the SDK's compiler uses): a plain llvm-nm is only there when the
# llvm package is installed (not on GitHub's runner, which has llvm-nm-18: 2.12's first CI build stopped here)
LLVM_NM ?= $(PS5_PAYLOAD_SDK)/bin/llvm-nm
SDK_LIB := $(PS5_PAYLOAD_SDK)/target/lib
# every system-module stub but the two PS5SX2 leaves out (link-vk.sh), and not libkernel_sys / libkernel_web either
# (2.10): a title can't load them (Media Player Classic PS5 1.5 picked libkernel_sys up through statfs and crashed at
# launch); with them left out such a symbol is a link error. tools/check_imports.py checks the result.
APP_STUBS = $(filter-out %/libScePosixForWebKit.so %/libSceGLSlimVSH.so %/libkernel_sys.so %/libkernel_web.so,\
	$(sort $(wildcard $(SDK_LIB)/*.so)))

$(NATIVE_TOOL): $(NATIVE)/tooling/native/native_app_builder.cpp $(NATIVE)/tooling/native/elf_object.cpp \
		$(NATIVE)/tooling/native/self_container.cpp $(NATIVE)/tooling/native/sce_module_writer.cpp
	@mkdir -p $(dir $@)
	$(HOST_CXX_NATIVE) -std=c++20 -O2 -o $@ $^ -lz
HOST_CXX_NATIVE ?= clang++

# sce_module/libc.prx: module "libc" with the Need_sceLibc marker and forwarders to libSceLibcInternal for the C
# library functions the eboots import (mitrt/libc/exports.txt), and an initialiser that gives libkernel its thread
# and heap hooks. Checked (mitrt/tests/check_prx.py: every export, relocation and the initialiser's calls, decoded
# with objdump), then signed; deterministic: it must match mitrt/libc.prx.sha256.
build/app/libc.prx: $(MITRT)/tools/mkprx.py $(MITRT)/tools/sceelf.py $(MITRT)/libc/exports.txt $(MITRT)/tests/check_prx.py \
		$(MITRT)/libc.prx.sha256 $(NATIVE_TOOL)
	@mkdir -p $(dir $@)
	python3 -B $(MITRT)/tools/mkprx.py --manifest $(MITRT)/libc/exports.txt --out build/app/libc.raw.elf \
		--module-sdk 0x02000009 --companion-sdk 0x08050001
	python3 -B $(MITRT)/tests/check_prx.py build/app/libc.raw.elf $(MITRT)/libc/exports.txt >build/app/libc.check.txt || \
		{ cat build/app/libc.check.txt; exit 1; }
	$(NATIVE_TOOL) self --sign --in build/app/libc.raw.elf --out $@
	cd build/app && sha256sum --check --strict $(abspath $(MITRT)/libc.prx.sha256)

$(APP_OUT)/sce_module/libc.prx: build/app/libc.prx
	@mkdir -p $(dir $@)
	cp $< $@

app: $(APP_FILES)

# operator new / delete (mitrt/src/ps5rt_new.cpp) with exceptions (2.10, as Stella PS5 1.0.2): a failed allocation
# throws std::bad_alloc, as the C++ standard says, instead of stopping the app with SIGILL; the eboot's C++ runtime is
# whole (below), so the throw reaches the catch the code has for it, or std::terminate, which the crash log reports
MITRT_EH_ps5rt_start := -fno-exceptions
MITRT_EH_ps5rt_new := -fexceptions
MITRT_EH_ps5rt_netdb := -fno-exceptions
build/app/ps5rt_start.o build/app/ps5rt_new.o build/app/ps5rt_netdb.o: build/app/%.o: $(MITRT)/src/%.cpp Makefile
	@mkdir -p $(dir $@)
	$(PS5_CXX) -std=c++20 -O2 -Wall -Wextra $(MITRT_EH_$*) -fno-rtti -ffunction-sections -fdata-sections \
		-c -o $@ $<
# The C locale functions libc++'s locale.cpp calls (newlocale, freelocale, the *_l family, __runes_for_locale,
# localeconv, _DefaultRuneLocale...): mitrt's (MIT), an object of the link, so none is ever taken from the SDK's
# libc.a(no-locale.o) (GPL-3.0-or-later). The Snes9x core's iostreams (memmap.cpp, bsx.cpp, bml.cpp) and fe_emu.cpp's
# bring locale.cpp in.
build/app/ps5rt_locale.o: $(MITRT)/platform/src/ps5rt_locale.c $(MITRT)/platform/include/ps5rt/platform.h \
		$(MITRT)/platform/src/ps5rt_host_ctype.h Makefile
	@mkdir -p $(dir $@)
	$(PS5_PAYLOAD_SDK)/bin/prospero-clang -std=gnu11 -O2 -Wall -Wextra -ffunction-sections -fdata-sections \
		-I$(MITRT)/platform/include -c -o $@ $<

MITRT_OBJS = build/app/ps5rt_start.o build/app/ps5rt_new.o build/app/ps5rt_netdb.o build/app/ps5rt_locale.o
# the helper built into the eboot (helper_data.o: sent to the ELF loader when no helper answers) is a separate program,
# carried as data: it is never linked with the eboot's code
EBOOT_OBJS = $(MITRT_OBJS) $(PS5_CORE_OBJ) $(PS5_EMU_OBJ) $(PS5_ZLIB_OBJ) \
	$(PS5_LIBSMB2_OBJ) $(PS5_LIBNFS_OBJ) $(PS5_LZMA7Z_OBJ) $(PS5_RCHEEVOS_OBJ) $(PS5_OUT)/helper_data.o
# 2.10: the C++ runtime is the eboot's own, whole: libc++, libc++abi (__cxa_throw, the personality routine, the
# type_info vtables) and libunwind (which finds the FDEs through the linker script's __eh_frame_hdr_start), named before the
# system stubs. Up to 2.9 they came after them, and libSceLibcInternal's stub won the personality routine,
# __cxa_get_globals and the type_info / std exception vtables while __cxa_throw and the unwinder were static: the mix
# Stella PS5 1.0 crashed with at its first throw. tools/check_imports.py refuses any C++ runtime import, any module
# outside the allow-list and any symbol only libkernel_sys / libkernel_web has.
# 2.12: the link writes every input it loads (--trace) to build/app/snes9x-pie.trace. No object from proto/native (the
# boilerplate, GPL) may be one of them, mitrt's four objects must be, and of the SDK's libc.a only the members of
# SDK_LIBC_ALLOWED may be (an allow-list, as Genesis Plus GX PS5's and FBNeo PS5's: no-locale.o, netdb.o and most of
# that libc.a are GPL). Each allowed member is BSD, ISC or Apache-2.0 WITH LLVM-exception (tools/sdk-libc-notices.txt
# carries their notices). Every check fails when it can't look (no trace, no libc.a member in it, no symbols).
SDK_LIBC_ALLOWED := assert.o arc4random.o emutls.o
PIE_LD := $(MITRT)/platform/link/ps5rt-pie.ld
PIE_MAP := $(MITRT)/platform/link/ps5rt-local.map
build/app/snes9x-pie.elf: $(EBOOT_OBJS) $(PIE_LD) $(PIE_MAP) tools/check_imports.py
	$(LLD) -m elf_x86_64 -pie -z max-page-size=0x4000 --hash-style=gnu \
		-T $(PIE_LD) --eh-frame-hdr --version-script $(PIE_MAP) \
		$(NETFS_WRAP_LLD) -e _start --no-dynamic-linker -o $@ $(EBOOT_OBJS) \
		$(SDK_LIB)/libc++.a $(SDK_LIB)/libc++abi.a $(SDK_LIB)/libunwind.a \
		--as-needed $(APP_STUBS) -L $(SDK_LIB) $(SDK_LIB)/libc.a -lpthread --trace >build/app/snes9x-pie.trace
	python3 tools/check_imports.py $@ $(SDK_LIB) || { rm -f $@; exit 1; }
	@test -s build/app/snes9x-pie.trace || { echo "$@: no link trace: the licence checks can't run"; rm -f $@; exit 1; }
	@if grep -E '(^|/)proto/native/|(^|/)app_c(rt|pp_runtime)\.o' build/app/snes9x-pie.trace; then \
		echo "$@: an object of the boilerplate (GPL) is linked in"; rm -f $@; exit 1; fi
	@lines=$$(grep -F 'libc.a(' build/app/snes9x-pie.trace); \
	test -n "$$lines" || { echo "$@: the trace names no libc.a member (libc++abi always takes assert.o): the allow-list check can't run"; \
		rm -f $@; exit 1; }; \
	bad=$$(printf '%s\n' "$$lines" | sed 's|.*libc\.a(\([^)]*\)).*|\1|' | grep -vxF $(addprefix -e ,$(SDK_LIBC_ALLOWED))); \
	if printf '%s\n' "$$lines" | grep -E 'libc\.a\((no-locale|netdb)\.o\)'; then bad="$$bad (GPL)"; fi; \
	if [ -n "$$bad" ]; then \
		echo "$@: SDK libc.a members outside the allow-list (SDK_LIBC_ALLOWED) are linked in:" $$bad; \
		echo "  (no-locale.o comes with a locale function mitrt's ps5rt_locale.c lacks, netdb.o with a <netdb.h> function"; \
		echo "  ps5rt_netdb.cpp lacks; a new BSD/ISC/MIT member needs its notice in tools/sdk-libc-notices.txt)"; \
		rm -f $@; exit 1; fi
	@for o in ps5rt_start ps5rt_new ps5rt_netdb ps5rt_locale; do grep -q "^build/app/$$o.o$$" build/app/snes9x-pie.trace || \
		{ echo "$@: mitrt's $$o.o is not in the link"; rm -f $@; exit 1; }; done
	@$(LLVM_NM) -D $@ >$@.dynsym && test -s $@.dynsym || \
		{ echo "$@: $(LLVM_NM) -D gave no symbols: the _DefaultRuneLocale check can't run"; rm -f $@ $@.dynsym; exit 1; }
	@if grep -E ' U _DefaultRuneLocale(@|$$)' $@.dynsym; then \
		echo "$@: _DefaultRuneLocale comes from the system: mitrt's ps5rt_locale.o must define it"; \
		rm -f $@ $@.dynsym; exit 1; fi; rm -f $@.dynsym
	@echo "$@: licence checks passed (mitrt's start-up, new/delete, netdb and locale; SDK libc.a: $(SDK_LIBC_ALLOWED) only)"

# the eboot's version record names its components: the start-up object and the modules it loads (the tool's default
# list starts with app_crt.o, which isn't in the link any more)
build/app/eboot.elf: build/app/snes9x-pie.elf $(NATIVE_TOOL)
	@readelf -dW $< | sed -n 's/.*(NEEDED).*\[\(.*\)\].*/--component \1/p' >$@.components && test -s $@.components || \
		{ echo "$@: readelf found no NEEDED module in $<: the version record can't name them"; rm -f $@.components; exit 1; }
	$(NATIVE_TOOL) link --in $< --out $@ --stub-dir $(SDK_LIB) --module-sdk 0x02000009 \
		--companion-sdk 0x08050001 --file-name eboot.elf --component ps5rt_start.o $$(cat $@.components)
	@rm -f $@.components
	python3 tools/prepare_console_elf.py --input $@ --output build/app/eboot-console-ready.elf

$(APP_OUT)/eboot.bin: build/app/eboot.elf $(NATIVE_TOOL)
	@mkdir -p $(dir $@)
	$(NATIVE_TOOL) self --sign --in $< --out $@ --magic 0x1D3D154F
	$(NATIVE_TOOL) self --inspect --file $@

$(APP_OUT)/sce_sys/param.json: app/sce_sys/param.json
	@mkdir -p $(dir $@)
	sed 's/PPSA99922/$(TITLE_ID)/g' $< > $@

$(APP_OUT)/sce_sys/%.png: app/sce_sys/%.png
	@mkdir -p $(dir $@)
	cp $< $@

# pic0.dds (the home screen's background while the icon is selected) and pic1.dds (the launch background):
# 3840x2160 BC7_UNORM DX10 DDS without mipmaps, made from app/sce_sys/background-source.png with the
# ps5-native-app-boilerplate's tools/prepare-assets.sh --background (pinned bc7enc_rdo).
$(APP_OUT)/sce_sys/%.dds: app/sce_sys/%.dds
	@mkdir -p $(dir $@)
	cp $< $@

# ---------------- host ----------------
HOST_CC ?= gcc
HOST_CXX ?= g++
HOST_SAN ?= -fsanitize=address,undefined -fno-omit-frame-pointer
# no _FORTIFY_SOURCE: it turns fread/fgets/read into __fread_chk/..., which --wrap (netfs) does not see
HOST_OPT := -O1 -g -mavx2 -fno-strict-aliasing -U_FORTIFY_SOURCE
# The Snes9x core reads unaligned words and shifts by negative amounts on purpose (x86 only): not our bugs.
HOST_CORE_NOSAN := -fno-sanitize=alignment,shift

HOST_CORE_OBJ := $(patsubst %.cpp,$(HOST_OUT)/core/%.o,$(CORE_SRC)) $(patsubst %.c,$(HOST_OUT)/core/%.o,$(CORE_C_SRC))
HOST_EMU_OBJ := $(patsubst %.cpp,$(HOST_OUT)/port/%.o,$(EMU_SRC) host/sce_host.cpp host/netfs_dirbackend.cpp)
HOST_MBEDTLS_OBJ := $(patsubst $(MBEDTLS)/library/%.c,$(HOST_OUT)/mbedtls/%.o,$(MBEDTLS_SRC))
HOST_HELPER_OBJ := $(HOST_OUT)/port/installer/helper_main.o $(patsubst %.cpp,$(HOST_OUT)/port/%.o,$(HELPER_SRC) host/sce_host.cpp) \
	$(HOST_MBEDTLS_OBJ)
HOST_INSTALLER_OBJ := $(patsubst %.cpp,$(HOST_OUT)/port/%.o,$(INSTALLER_SRC) host/sce_host.cpp) $(HOST_MBEDTLS_OBJ)
HOST_ZLIB_OBJ := $(patsubst $(ZLIB)/%.c,$(HOST_OUT)/zlib/%.o,$(ZLIB_SRC))
HOST_LIBSMB2_OBJ := $(patsubst $(LIBSMB2)/%.c,$(HOST_OUT)/libsmb2/%.o,$(LIBSMB2_SRC))
HOST_LIBNFS_OBJ := $(patsubst $(LIBNFS)/%.c,$(HOST_OUT)/libnfs/%.o,$(LIBNFS_SRC))
HOST_LZMA7Z_OBJ := $(patsubst $(LZMA7Z)/%.c,$(HOST_OUT)/lzma7z/%.o,$(LZMA7Z_SRC))
HOST_RCHEEVOS_OBJ := $(patsubst $(RCHEEVOS)/src/%.c,$(HOST_OUT)/rcheevos/%.o,$(RCHEEVOS_SRC))

host: $(HOST_OUT)/snes9x-ps5-host $(HOST_OUT)/snes9x-ps5-installer $(HOST_OUT)/snes9x-ps5-helper

$(HOST_OUT)/core/%.o: $(ROOT)/%.cpp
	@mkdir -p $(dir $@)
	$(HOST_CXX) -std=c++17 $(HOST_OPT) $(HOST_SAN) $(HOST_CORE_NOSAN) -include cstdint $(CORE_DEFS) $(INCS) $(WARN) -c -o $@ $<

$(HOST_OUT)/core/%.o: $(ROOT)/%.c
	@mkdir -p $(dir $@)
	$(HOST_CC) $(HOST_OPT) $(HOST_SAN) $(CORE_DEFS) $(INCS) -w -c -o $@ $<

$(HOST_OUT)/mbedtls/%.o: $(MBEDTLS)/library/%.c frontend/fe_mbedtls_config.h
	@mkdir -p $(dir $@)
	$(HOST_CC) -O2 -g1 $(MBEDTLS_FLAGS) -c -o $@ $<

$(HOST_OUT)/port/%.o: %.cpp coreorbis/include-orbis/*.h coreorbis/orbis-shims/*.h frontend/*.h netfs/*.h $(DEFS_STAMP)
	@mkdir -p $(dir $@)
	$(HOST_CXX) -std=c++17 $(HOST_OPT) $(HOST_SAN) $(DEFS) $(INCS) $(PORT_WARN) $(EXTRA_FLAGS) -c -o $@ $<

$(HOST_OUT)/port/installer/helper_main.o: installer/installer_main.cpp coreorbis/include-orbis/*.h coreorbis/orbis-shims/*.h $(DEFS_STAMP)
	@mkdir -p $(dir $@)
	$(HOST_CXX) -std=c++17 $(HOST_OPT) $(HOST_SAN) $(DEFS) $(INCS) $(PORT_WARN) $(EXTRA_FLAGS) -c -o $@ $<

$(HOST_OUT)/zlib/%.o: $(ZLIB)/%.c
	@mkdir -p $(dir $@)
	$(HOST_CC) -O2 -DHAVE_UNISTD_H -I$(ZLIB) -w -c -o $@ $<

$(HOST_OUT)/libsmb2/%.o: $(LIBSMB2)/%.c
	@mkdir -p $(dir $@)
	$(HOST_CC) -O2 -g1 -D_GNU_SOURCE $(LIBSMB2_FLAGS) -w -c -o $@ $<

$(HOST_OUT)/libnfs/%.o: $(LIBNFS)/%.c
	@mkdir -p $(dir $@)
	$(HOST_CC) -O2 -g1 $(LIBNFS_FLAGS) -w -c -o $@ $<

# (the SDK reads unaligned words on x86 on purpose, as the core does)
$(HOST_OUT)/lzma7z/%.o: $(LZMA7Z)/%.c $(wildcard $(LZMA7Z)/*.h)
	@mkdir -p $(dir $@)
	$(HOST_CC) $(HOST_OPT) $(HOST_SAN) -fno-sanitize=alignment $(LZMA7Z_FLAGS) -w -c -o $@ $<

$(HOST_OUT)/rcheevos/%.o: $(RCHEEVOS)/src/%.c $(RCHEEVOS_HDR)
	@mkdir -p $(dir $@)
	$(HOST_CC) $(HOST_OPT) $(HOST_SAN) $(RCHEEVOS_FLAGS) -w -c -o $@ $<

# The host installer carries a stand-in app folder (tests/fake-eboot.bin, tests/fake-libc.prx + the real
# param/icon/pic); the host app carries the host helper, which it hands to a fake ELF loader in the tests.
HOST_APP_DEFS = -DAPP_EBOOT='"$(abspath tests/fake-eboot.bin)"' -DAPP_PARAM='"$(abspath app/sce_sys/param.json)"' \
	-DAPP_ICON0='"$(abspath app/sce_sys/icon0.png)"' -DAPP_PIC0='"$(abspath app/sce_sys/pic0.dds)"' \
	-DAPP_PIC1='"$(abspath app/sce_sys/pic1.dds)"' \
	-DAPP_LIBC='"$(abspath tests/fake-libc.prx)"'

$(HOST_OUT)/install_data.o: coreorbis/orbis-shims/install_data.cpp coreorbis/orbis-shims/ProsperoInstall.h \
		tests/fake-eboot.bin tests/fake-libc.prx app/sce_sys/param.json app/sce_sys/icon0.png app/sce_sys/pic0.dds app/sce_sys/pic1.dds \
		$(DEFS_STAMP)
	@mkdir -p $(dir $@)
	$(HOST_CXX) -std=c++17 $(HOST_OPT) $(DEFS) $(INCS) $(PORT_WARN) $(HOST_APP_DEFS) -c -o $@ $<

$(HOST_OUT)/helper_data.o: coreorbis/orbis-shims/helper_data.cpp coreorbis/orbis-shims/ProsperoJailbreak.h $(HOST_OUT)/snes9x-ps5-helper $(DEFS_STAMP)
	@mkdir -p $(dir $@)
	$(HOST_CXX) -std=c++17 $(HOST_OPT) $(DEFS) $(INCS) $(PORT_WARN) -DHELPER_ELF='"$(abspath $(HOST_OUT)/snes9x-ps5-helper)"' -c -o $@ $<

$(HOST_OUT)/snes9x-ps5-helper: $(HOST_HELPER_OBJ)
	$(HOST_CXX) $(HOST_SAN) -o $@ $^ -lpthread

$(HOST_OUT)/snes9x-ps5-installer: $(HOST_INSTALLER_OBJ) $(HOST_OUT)/install_data.o
	$(HOST_CXX) $(HOST_SAN) -o $@ $^ -lpthread

$(HOST_OUT)/snes9x-ps5-host: $(HOST_CORE_OBJ) $(HOST_EMU_OBJ) $(HOST_ZLIB_OBJ) $(HOST_LIBSMB2_OBJ) $(HOST_LIBNFS_OBJ) $(HOST_LZMA7Z_OBJ) $(HOST_RCHEEVOS_OBJ) $(HOST_OUT)/helper_data.o
	$(HOST_CXX) $(HOST_SAN) -o $@ $^ $(NETFS_WRAP_GCC) -lpthread -lm

# netfs's own test: the netfs code, the stub backends and an in-memory share, linked with the same --wrap list
HOST_NETFS_TEST_OBJ := $(patsubst %.cpp,$(HOST_OUT)/port/%.o,$(NETFS_CORE_SRC) netfs/backend_smb_stub.cpp netfs/backend_nfs_stub.cpp \
	tests/test_netfs.cpp)
# minizip, zlib and the 7z reader go into it too: the test opens a .zip, a .gz and a .7z on the fake share
HOST_NETFS_TEST_EXTRA := $(HOST_OUT)/core/unzip/unzip.o $(HOST_OUT)/core/unzip/ioapi.o $(HOST_ZLIB_OBJ) \
	$(HOST_OUT)/port/frontend/fe_7z.o $(HOST_LZMA7Z_OBJ)
$(HOST_OUT)/test-netfs: $(HOST_NETFS_TEST_OBJ) $(HOST_NETFS_TEST_EXTRA) tests/netfs_fake.h
	$(HOST_CXX) $(HOST_SAN) -o $@ $(HOST_NETFS_TEST_OBJ) $(HOST_NETFS_TEST_EXTRA) $(NETFS_WRAP_GCC) -lpthread

test: host $(HOST_OUT)/test-netfs
	bash tests/run-tests.sh

# NFS backend unit test: backend_nfs.cpp against an in-memory libnfs (tests/libnfs_mock.cpp), no network
NFS_TEST := $(HOST_OUT)/nfs-backend-test
$(NFS_TEST): tests/nfs_backend_test.cpp tests/libnfs_mock.cpp tests/libnfs_mock.h netfs/backend_nfs.cpp netfs/backend_nfs.h netfs/netfs_backend.h
	@mkdir -p $(dir $@)
	$(HOST_CXX) -std=c++17 $(HOST_OPT) $(HOST_SAN) $(PORT_WARN) $(LIBNFS_FLAGS) -Inetfs -Itests -o $@ \
		tests/nfs_backend_test.cpp tests/libnfs_mock.cpp netfs/backend_nfs.cpp -lpthread

# the same backend on real libnfs (the objects of the host build), against loopback sockets that misbehave
NFS_LOOP_TEST := $(HOST_OUT)/nfs-loopback-test
$(NFS_LOOP_TEST): tests/nfs_loopback_test.cpp netfs/backend_nfs.cpp netfs/backend_nfs.h netfs/netfs_backend.h $(HOST_LIBNFS_OBJ)
	@mkdir -p $(dir $@)
	$(HOST_CXX) -std=c++17 $(HOST_OPT) $(HOST_SAN) $(PORT_WARN) $(LIBNFS_FLAGS) -Inetfs -o $@ \
		tests/nfs_loopback_test.cpp netfs/backend_nfs.cpp $(HOST_LIBNFS_OBJ) -lpthread

# the same backend against a real NFSv3 server (unfs3): not part of `make test`, needs rpcbind and unfsd
NFS_SERVER_TEST := $(HOST_OUT)/nfs-server-test
$(NFS_SERVER_TEST): tests/nfs_server_test.cpp netfs/backend_nfs.cpp netfs/backend_nfs.h netfs/netfs_backend.h $(HOST_LIBNFS_OBJ)
	@mkdir -p $(dir $@)
	$(HOST_CXX) -std=c++17 $(HOST_OPT) $(HOST_SAN) $(PORT_WARN) $(LIBNFS_FLAGS) -Inetfs -o $@ \
		tests/nfs_server_test.cpp netfs/backend_nfs.cpp $(HOST_LIBNFS_OBJ) -lpthread

test-nfs-server: $(NFS_SERVER_TEST)
	bash tests/nfs_server_test.sh $(NFS_SERVER_TEST)

test-nfs: $(NFS_TEST) $(NFS_LOOP_TEST)
	ASAN_OPTIONS=detect_leaks=1 $(NFS_TEST)
	ASAN_OPTIONS=detect_leaks=1 $(NFS_LOOP_TEST)

# the shelf's tab rules (frontend/fe_tabs.h): header only, so no app code is linked
TABS_TEST := $(HOST_OUT)/tabs-test
$(TABS_TEST): tests/test_tabs.cpp frontend/fe_tabs.h frontend/fe_games.h
	@mkdir -p $(dir $@)
	$(HOST_CXX) -std=c++17 $(HOST_OPT) $(HOST_SAN) $(PORT_WARN) -Ifrontend -o $@ tests/test_tabs.cpp

test-tabs: $(TABS_TEST)
	$(TABS_TEST)

# the shelf's search (frontend/fe_search.h, 2.10): the matching and the view's index mapping, header only as the tabs
SEARCH_TEST := $(HOST_OUT)/search-test
$(SEARCH_TEST): tests/test_search.cpp frontend/fe_search.h frontend/fe_tabs.h frontend/fe_games.h
	@mkdir -p $(dir $@)
	$(HOST_CXX) -std=c++17 $(HOST_OPT) $(HOST_SAN) $(PORT_WARN) -Ifrontend -o $@ tests/test_search.cpp

test-search: $(SEARCH_TEST)
	$(SEARCH_TEST)

# the saved game list (frontend/fe_library.h, 2.10): the file's format, what it refuses, the folders, the selection kept
LIBRARY_TEST := $(HOST_OUT)/library-test
$(LIBRARY_TEST): tests/test_library.cpp frontend/fe_library.h frontend/fe_tabs.h frontend/fe_games.h
	@mkdir -p $(dir $@)
	$(HOST_CXX) -std=c++17 $(HOST_OPT) $(HOST_SAN) $(PORT_WARN) -Ifrontend -o $@ tests/test_library.cpp

test-library: $(LIBRARY_TEST)
	$(LIBRARY_TEST)

# the border pack code (fe_border.cpp, fe_borderimg.cpp) with the renderer, the cover matcher and the game naming
# stood in for by the test: generated PNGs through the lookup order, the window, the backdrop and the rim
BORDER_TEST := $(HOST_OUT)/border-pack-test
BORDER_TEST_OBJ := $(patsubst %.cpp,$(HOST_OUT)/port/%.o,tests/test_border_pack.cpp frontend/fe_border.cpp frontend/fe_borderimg.cpp \
	frontend/fe_borderfetch.cpp frontend/fe_coverfetch.cpp frontend/fe_settings.cpp coreorbis/orbis-shims/orbis_paths.cpp)
$(BORDER_TEST): $(BORDER_TEST_OBJ) $(HOST_ZLIB_OBJ)
	$(HOST_CXX) $(HOST_SAN) -o $@ $^ -lpthread

test-border: $(BORDER_TEST)
	ASAN_OPTIONS=detect_leaks=1 $(BORDER_TEST)

test: test-nfs test-tabs test-search test-library test-border

# the border in the renderer (ProsperoVideo.cpp): picture rectangle in a window, backdrop restore, rim blend; runs against the host's stub video output
BORDER_RENDER_TEST := $(HOST_OUT)/border-render-test
$(BORDER_RENDER_TEST): tests/test_border_render.cpp coreorbis/orbis-shims/ProsperoVideo.h \
	$(addprefix $(HOST_OUT)/port/,coreorbis/orbis-shims/ProsperoVideo.o coreorbis/orbis-shims/ProsperoCrt.o coreorbis/orbis-shims/ProsperoCrash.o coreorbis/orbis-shims/orbis_paths.o host/sce_host.o)
	@mkdir -p $(dir $@)
	$(HOST_CXX) -std=c++17 $(HOST_OPT) $(HOST_SAN) $(PORT_WARN) $(INCS) -o $@ $(filter-out %.h,$^) -lpthread

test-border-render: $(BORDER_RENDER_TEST)
	$(BORDER_RENDER_TEST)

test: test-border-render
.PHONY: test-border-render

# the helper's download loop with its covers and borders lanes (fe_coverworker.cpp), against a fake HTTP client
DOWNLOAD_WORKER_TEST := $(HOST_OUT)/download-worker-test
DOWNLOAD_WORKER_OBJ := $(patsubst %.cpp,$(HOST_OUT)/port/%.o,tests/test_download_worker.cpp frontend/fe_coverworker.cpp frontend/fe_coverfetch.cpp \
	frontend/fe_http.cpp coreorbis/orbis-shims/orbis_paths.cpp coreorbis/orbis-shims/ProsperoCrash.cpp host/sce_host.cpp)
$(DOWNLOAD_WORKER_TEST): $(DOWNLOAD_WORKER_OBJ)
	$(HOST_CXX) $(HOST_SAN) -o $@ $^ -lpthread

test-download-worker: $(DOWNLOAD_WORKER_TEST)
	ASAN_OPTIONS=detect_leaks=1 $(DOWNLOAD_WORKER_TEST)

test: test-download-worker
.PHONY: test-download-worker

# the 7z reader (frontend/fe_7z.cpp) on the archives in tests/7z (made by tests/make_7z_fixtures.py); test-netfs reads
# one of them from its in-memory share
SEVENZIP_TEST := $(HOST_OUT)/test-7z
SEVENZIP_TEST_OBJ := $(patsubst %.cpp,$(HOST_OUT)/port/%.o,tests/test_7z.cpp frontend/fe_7z.cpp)
$(SEVENZIP_TEST): $(SEVENZIP_TEST_OBJ) $(HOST_LZMA7Z_OBJ)
	$(HOST_CXX) $(HOST_SAN) -o $@ $^ -lpthread

test-7z: $(SEVENZIP_TEST)
	ASAN_OPTIONS=detect_leaks=1 $(SEVENZIP_TEST) tests/7z

test: test-7z
.PHONY: test-7z

# 2.11: the RetroAchievements hash of a game (frontend/fe_rahash.cpp with rcheevos) in every container the app opens,
# against RetroAchievements' documented SNES rule computed independently (tests/test_ra_hash.py)
RA_HASH_TEST := $(HOST_OUT)/test-ra-hash
RA_HASH_TEST_OBJ := $(patsubst %.cpp,$(HOST_OUT)/port/%.o,tests/test_ra_hash.cpp frontend/fe_rahash.cpp frontend/fe_7z.cpp) \
	$(HOST_OUT)/core/unzip/unzip.o $(HOST_OUT)/core/unzip/ioapi.o
$(RA_HASH_TEST): $(RA_HASH_TEST_OBJ) $(HOST_LZMA7Z_OBJ) $(HOST_RCHEEVOS_OBJ) $(HOST_ZLIB_OBJ)
	$(HOST_CXX) $(HOST_SAN) -o $@ $^ -lpthread -lm

test-ra-hash: $(RA_HASH_TEST)
	python3 tests/test_ra_hash.py $(RA_HASH_TEST) build/host/ra-hash-work

test: test-ra-hash
.PHONY: test-ra-hash

# 2.12: netplay (frontend/fe_netplay.cpp) over real TCP on 127.0.0.1: up to four consoles in one process, against the
# same pads played without the network
NETPLAY_TEST := $(HOST_OUT)/test-netplay
NETPLAY_TEST_OBJ := $(patsubst %.cpp,$(HOST_OUT)/port/%.o,tests/test_netplay.cpp frontend/fe_netplay.cpp)
$(NETPLAY_TEST): $(NETPLAY_TEST_OBJ)
	$(HOST_CXX) $(HOST_SAN) -o $@ $^ -lpthread

test-netplay: $(NETPLAY_TEST)
	$(NETPLAY_TEST)

test: test-netplay
.PHONY: test-netplay

clean:
	rm -rf build

# the SMB backend against a real Samba (adds `smb-test`, run before the other tests; skipped without smbd)
include tests/smb/smb.mk

.PHONY: ps5 host test test-nfs test-nfs-server test-tabs test-search test-library test-border test-download-worker send strip app dist clean
.SECONDARY:
