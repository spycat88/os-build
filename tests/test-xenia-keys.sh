#!/usr/bin/env bash
# Offline test for apps/retroforge-xenia-keys, the LD_PRELOAD library Xenia Edge runs with.
#
#   tests/test-xenia-keys.sh
#
# WHY THIS EXISTS. Xenia's GTK window (window_gtk.cc, HandleKeyboard) hands its key handlers the
# raw X keycode as the virtual key, and ImGui takes the typed character from that virtual key, so
# nothing could be typed into Xenia's boxes (a new profile's gamertag). The library wraps every
# "event" signal handler and rewrites key events before Xenia's handler sees them. Each rule below
# is one of the things Xenia's handler then has to receive:
#
#   - a press and its release carry the key's Windows virtual key and no character (keyval
#     GDK_KEY_VoidSymbol), so HandleKeyboard calls only OnKeyDown / OnKeyUp for them;
#   - a printable key's press is followed by a press carrying the character as its keycode (keyval
#     kept: HandleKeyboard's OnKeyChar) and that press's release; Shift's character comes from the
#     keyval, so 'A' and 'a' differ;
#   - Backspace, Enter and the arrows become VK_BACK, VK_RETURN, VK_LEFT.. with no character;
#   - a non-key event and another signal's handler go through untouched.
#
# HOW: a fake GObject/GDK library (g_signal_connect_data records the handler, gdk_keyval_to_unicode
# knows ASCII) is linked into a small program that connects a recording handler and fires events,
# with the library preloaded in front of the fake. Needs a C compiler; skipped without one.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/apps/retroforge-xenia-keys/src/retroforge-xenia-keys.c"
[ -f "$SRC" ] || { echo "missing input: $SRC" >&2; exit 1; }

PASS=0; FAIL=0; CASE="xenia keys"
ok()  { PASS=$((PASS+1)); printf '  ok   %s -- %s\n' "$CASE" "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL %s -- %s\n' "$CASE" "$1"; }

if ! command -v cc >/dev/null; then
  printf '  skip %s -- no C compiler\n' "$CASE"
  echo; echo "$PASS passed, $FAIL failed"; exit 0
fi

T="$(mktemp -d)" && [ -d "$T" ] || { echo "mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT

cat > "$T/fake.c" <<'EOF'
#include <stdint.h>
#include <string.h>
typedef void (*cb_t)(void);
static cb_t handlers[8]; static void *datas[8]; static const char *signals[8]; static int n;
unsigned long g_signal_connect_data(void *instance, const char *signal, cb_t handler, void *data,
                                    void *destroy, int flags)
{
    (void)instance; (void)destroy; (void)flags;
    handlers[n] = handler; datas[n] = data; signals[n] = signal;
    return (unsigned long)++n;
}
uint32_t gdk_keyval_to_unicode(unsigned int keyval)
{
    if (keyval >= 0x20 && keyval < 0x7f) return keyval;
    if (keyval == 0xff08) return 0x08;  // BackSpace, as GDK answers
    if (keyval == 0xff0d) return 0x0d;  // Return
    return 0;
}
int fire(int i, void *widget, void *event)
{
    return ((int (*)(void *, void *, void *))handlers[i])(widget, event, datas[i]);
}
const char *signal_of(int i) { return signals[i]; }
void *data_of(int i) { return datas[i]; }
EOF

cat > "$T/prog.c" <<'EOF'
#include <stdint.h>
#include <stdio.h>
#include <string.h>
typedef void (*cb_t)(void);
unsigned long g_signal_connect_data(void *, const char *, cb_t, void *, void *, int);
int fire(int i, void *widget, void *event);
void *data_of(int i);
typedef struct {
    int type; void *window; int8_t send_event; uint32_t time; unsigned int state;
    unsigned int keyval; int length; char *string; uint16_t hardware_keycode; uint8_t group;
    unsigned int is_modifier : 1;
} KeyEvent;
static int mine;
static int handler(void *widget, void *event, void *data)
{
    KeyEvent *k = event;
    if (data != &mine || widget != (void *)0x1) { printf("bad data\n"); return 0; }
    if (k->type == 8 || k->type == 9)
        printf("%s vk=%#x keyval=%#x\n", k->type == 8 ? "press" : "release", k->hardware_keycode, k->keyval);
    else
        printf("other type=%d\n", k->type);
    return 1;
}
static void key(int type, uint16_t keycode, unsigned int keyval)
{
    KeyEvent k; memset(&k, 0, sizeof k);
    k.type = type; k.window = (void *)0x2; k.hardware_keycode = keycode; k.keyval = keyval;
    fire(0, (void *)0x1, &k);
}
int main(int argc, char **argv)
{
    (void)argc;
    g_signal_connect_data((void *)0x1, argv[1], (cb_t)handler, &mine, 0, 0);
    printf("data %s\n", data_of(0) == &mine ? "same" : "wrapped");
    key(8, 30 + 8, 'a'); key(9, 30 + 8, 'a');          // a
    key(8, 30 + 8, 'A');                                 // Shift+a
    key(8, 14 + 8, 0xff08); key(9, 14 + 8, 0xff08);      // BackSpace
    key(8, 28 + 8, 0xff0d);                              // Return
    key(8, 105 + 8, 0xff51);                             // Left
    key(8, 57 + 8, ' ');                                 // space
    key(8, 2 + 8, '!');                                  // Shift+1
    KeyEvent other; memset(&other, 0, sizeof other); other.type = 4;  // a button press
    fire(0, (void *)0x1, &other);
    return 0;
}
EOF

if ! cc -O2 -fPIC -shared -o "$T/libfake.so" "$T/fake.c" \
  || ! cc -O2 -fPIC -shared -std=c11 -Wall -Wextra -Werror -o "$T/libkeys.so" "$SRC" -ldl \
  || ! cc -O2 -o "$T/prog" "$T/prog.c" -L"$T" -lfake -Wl,-rpath,"$T"; then
  bad "the library or the test program does not build"
  echo; echo "$PASS passed, $FAIL failed"; exit 1
fi
ok "builds with -Wall -Wextra -Werror"

out="$(LD_PRELOAD="$T/libkeys.so" "$T/prog" event 2>&1)"
want="data wrapped
press vk=0x41 keyval=0xffffff
press vk=0x61 keyval=0x61
release vk=0x61 keyval=0xffffff
release vk=0x41 keyval=0xffffff
press vk=0x41 keyval=0xffffff
press vk=0x41 keyval=0x41
release vk=0x41 keyval=0xffffff
press vk=0x8 keyval=0xffffff
release vk=0x8 keyval=0xffffff
press vk=0xd keyval=0xffffff
press vk=0x25 keyval=0xffffff
press vk=0x20 keyval=0xffffff
press vk=0x20 keyval=0x20
release vk=0x20 keyval=0xffffff
press vk=0x31 keyval=0xffffff
press vk=0x21 keyval=0x21
release vk=0x21 keyval=0xffffff
other type=4"
if [ "$out" = "$want" ]; then
  ok "key events reach the handler as virtual keys, then the typed character (a, A, space, !); Backspace, Enter, Left carry no character; other events untouched"
else
  bad "the handler saw: $(printf '%s' "$out" | tr '\n' '|')"
fi

out="$(LD_PRELOAD="$T/libkeys.so" "$T/prog" draw 2>&1 | head -2)"
[ "$out" = "data same
press vk=0x26 keyval=0x61" ] && ok "another signal's handler is connected as it is (keys untouched)" \
  || bad "another signal: $(printf '%s' "$out" | tr '\n' '|')"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
