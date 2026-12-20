# retroforge-xenia-keys — LD_PRELOAD library for Xenia Edge (Xbox 360): its GTK window's key events
# reach Xenia with Windows virtual keys and the typed character, so its ImGui text boxes take text
# (see src/retroforge-xenia-keys.c).
#
# A shared library has to be dynamic, so like retroforge-gptk-interpose it cannot dodge the build
# container's newer glibc by linking statically. It references nothing past dlsym, malloc, free and
# strcmp; `make` checks that no symbol it imports needs a glibc newer than 2.34 (dlsym's version since
# it moved into libc), so it loads beside the AppImage's own libraries on the image's glibc.
#
#   make            aarch64 -> build/libretroforge-xenia-keys.so
#   make host       x86_64 (for tests/test-xenia-keys.sh) -> build/libretroforge-xenia-keys.host.so
#   make install    DESTDIR=... PREFIX=/usr
#
# Run inside the build image:
#   docker run --rm -v "$PWD":/src -w /src retroforge-build -c 'make -C apps/retroforge-xenia-keys'

CROSS   ?= aarch64-linux-gnu-
CC      := $(CROSS)gcc
HOSTCC  ?= cc
STRIP   := $(CROSS)strip
OBJDUMP := $(CROSS)objdump

CFLAGS  := -O2 -std=c11 -Wall -Wextra -fPIC -shared
LDLIBS  := -ldl

PREFIX  ?= /usr
DESTDIR ?=
LIB     := build/libretroforge-xenia-keys.so
HOSTLIB := build/libretroforge-xenia-keys.host.so
SRC     := src/retroforge-xenia-keys.c

.PHONY: all host clean install

all: $(LIB)

$(LIB): $(SRC)
	@mkdir -p build
	$(CC) $(CFLAGS) -o $@ $(SRC) $(LDLIBS)
	$(STRIP) --strip-unneeded $@
	@newest=$$($(OBJDUMP) -T $@ | grep -o 'GLIBC_[0-9.]*' | sort -uV | tail -1); \
	  echo "[retroforge] xenia-keys: $@ (needs $$newest)"; \
	  [ "$$(printf '%s\n' "$$newest" GLIBC_2.34 | sort -V | tail -1)" = GLIBC_2.34 ] \
	    || { echo "[retroforge] xenia-keys: $$newest is newer than GLIBC_2.34" >&2; rm -f $@; exit 1; }

$(HOSTLIB): $(SRC)
	@mkdir -p build
	$(HOSTCC) $(CFLAGS) -o $@ $(SRC) $(LDLIBS)

host: $(HOSTLIB)

clean:
	rm -rf build

install: $(LIB)
	install -Dm0644 $(LIB) $(DESTDIR)$(PREFIX)/lib/retroforge/xenia-edge/libretroforge-xenia-keys.so
