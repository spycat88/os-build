// retroforge-xenia-keys — LD_PRELOAD library for Xenia Edge (Xbox 360), so text can be typed into
// its ImGui boxes (the gamertag of a new profile, ...) on Linux.
//
// Xenia's GTK window (src/xenia/ui/window_gtk.cc, GTKWindow::HandleKeyboard, has207/xenia-edge at
// 20261214.6) builds ONE KeyEvent from event->hardware_keycode, the untranslated X keycode ("TODO:
// event->hardware_keycode to VirtualKey translation"), and hands it to OnKeyDown and, when the
// keyval is a character, to OnKeyChar. ImGui takes the character from that virtual key
// (ImGuiDrawer::OnKeyChar: AddInputCharacter(virtual_key)), so typing 'q' (X keycode 24) gave
// control code 24, which ImGui drops, and 'z' (52) gave '4'; Backspace, Enter and the arrows were
// keycodes 22, 36 and 113..116 instead of VK_BACK, VK_RETURN and VK_LEFT..VK_DOWN. A physical
// keyboard and OpenGamepadUI's (InputPlumber's virtual keyboard) alike. Upstream fix proposed:
// a KeyEvent of its own for OnKeyChar, carrying the character, as WM_CHAR gives it on Windows.
//
// Until then this library wraps every handler connected to a widget's "event" signal
// (g_signal_connect_data; Xenia connects its window's that way) and rewrites key events before the
// handler sees them:
//   - every press and release goes on with hardware_keycode = the key's Windows virtual key (from
//     the evdev code, X keycode - 8; 0 for a key with none) and no character (keyval
//     GDK_KEY_VoidSymbol), so OnKeyDown / OnKeyUp see real virtual keys and OnKeyChar is not called;
//   - a press whose keyval is a printable character (U+0020..U+FFFF, not DEL) then goes on once more
//     with hardware_keycode = that character, keyval kept, and its release right after: that is the
//     one OnKeyChar, with the character ImGui wants. Its OnKeyDown/OnKeyUp pair carries the
//     character as a virtual key; for # $ % & ' ( and . that is End, Home, the arrows and Delete,
//     which ImGui also acts on (a gamertag has none of them).
// Anything that is not a key event passes through untouched, as does every other signal.
//
// GTK 3's GdkEventKey layout is part of its stable ABI; it is declared here so the library needs no
// GTK headers to build. It imports only dlsym (GLIBC_2.34), like retroforge-gptk-interpose.

#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef unsigned long gulong;
typedef int gboolean;
typedef void *gpointer;
typedef void (*GCallback)(void);
typedef void (*GClosureNotify)(gpointer data, void *closure);
typedef gboolean (*EventHandler)(void *widget, void *event, gpointer user_data);

enum { GDK_KEY_PRESS = 8, GDK_KEY_RELEASE = 9 };
#define GDK_KEY_VoidSymbol 0xffffffu

typedef struct {  // GdkEventKey (GTK 3)
    int type;
    void *window;
    int8_t send_event;
    uint32_t time;
    unsigned int state;
    unsigned int keyval;
    int length;
    char *string;
    uint16_t hardware_keycode;
    uint8_t group;
    unsigned int is_modifier : 1;
} KeyEvent;

typedef struct {
    EventHandler handler;
    gpointer data;
    GClosureNotify destroy;
} Wrapped;

// Windows virtual keys by evdev code (linux/input-event-codes.h); 0 = none.
static const uint8_t vk_of_evdev[128] = {
    [1] = 0x1B,                                                   // Esc
    [2] = '1', [3] = '2', [4] = '3', [5] = '4', [6] = '5', [7] = '6', [8] = '7', [9] = '8',
    [10] = '9', [11] = '0', [12] = 0xBD, [13] = 0xBB, [14] = 0x08, [15] = 0x09,
    [16] = 'Q', [17] = 'W', [18] = 'E', [19] = 'R', [20] = 'T', [21] = 'Y', [22] = 'U', [23] = 'I',
    [24] = 'O', [25] = 'P', [26] = 0xDB, [27] = 0xDD, [28] = 0x0D, [29] = 0xA2,
    [30] = 'A', [31] = 'S', [32] = 'D', [33] = 'F', [34] = 'G', [35] = 'H', [36] = 'J', [37] = 'K',
    [38] = 'L', [39] = 0xBA, [40] = 0xDE, [41] = 0xC0, [42] = 0xA0, [43] = 0xDC,
    [44] = 'Z', [45] = 'X', [46] = 'C', [47] = 'V', [48] = 'B', [49] = 'N', [50] = 'M',
    [51] = 0xBC, [52] = 0xBE, [53] = 0xBF, [54] = 0xA1, [55] = 0x6A, [56] = 0xA4, [57] = 0x20,
    [58] = 0x14, [59] = 0x70, [60] = 0x71, [61] = 0x72, [62] = 0x73, [63] = 0x74, [64] = 0x75,
    [65] = 0x76, [66] = 0x77, [67] = 0x78, [68] = 0x79, [87] = 0x7A, [88] = 0x7B,
    [96] = 0x0D, [97] = 0xA3, [100] = 0xA5, [102] = 0x24, [103] = 0x26, [104] = 0x21, [105] = 0x25,
    [106] = 0x27, [107] = 0x23, [108] = 0x28, [109] = 0x22, [110] = 0x2D, [111] = 0x2E,
    [125] = 0x5B, [126] = 0x5C,
};

static uint16_t vk_of_x_keycode(uint16_t keycode)
{
    return keycode >= 8 && keycode - 8 < 128 ? vk_of_evdev[keycode - 8] : 0;
}

static uint32_t char_of(unsigned int keyval)
{
    static uint32_t (*to_unicode)(unsigned int);
    if (!to_unicode)
        to_unicode = (uint32_t (*)(unsigned int))dlsym(RTLD_DEFAULT, "gdk_keyval_to_unicode");
    uint32_t c = to_unicode ? to_unicode(keyval) : 0;
    return c >= 0x20 && c != 0x7F && c < 0x10000 ? c : 0;
}

static gboolean on_event(void *widget, void *event, gpointer user_data)
{
    Wrapped *w = user_data;
    KeyEvent *key = event;
    if (!event || (key->type != GDK_KEY_PRESS && key->type != GDK_KEY_RELEASE))
        return w->handler(widget, event, w->data);

    // The whole GdkEvent union is larger than GdkEventKey: copy only what a key handler reads.
    KeyEvent plain = *key;
    plain.hardware_keycode = vk_of_x_keycode(key->hardware_keycode);
    plain.keyval = GDK_KEY_VoidSymbol;
    gboolean handled = w->handler(widget, &plain, w->data);

    uint32_t c = key->type == GDK_KEY_PRESS ? char_of(key->keyval) : 0;
    if (c) {
        KeyEvent typed = *key;
        typed.hardware_keycode = (uint16_t)c;
        handled |= w->handler(widget, &typed, w->data);
        typed.type = GDK_KEY_RELEASE;
        typed.keyval = GDK_KEY_VoidSymbol;
        w->handler(widget, &typed, w->data);
    }
    return handled;
}

static void free_wrapped(gpointer data, void *closure)
{
    Wrapped *w = data;
    if (w->destroy)
        w->destroy(w->data, closure);
    free(w);
}

gulong g_signal_connect_data(gpointer instance, const char *signal, GCallback handler, gpointer data,
                             GClosureNotify destroy, int flags)
{
    static gulong (*real)(gpointer, const char *, GCallback, gpointer, GClosureNotify, int);
    if (!real)
        real = (gulong (*)(gpointer, const char *, GCallback, gpointer, GClosureNotify, int))
            dlsym(RTLD_NEXT, "g_signal_connect_data");
    if (!real)
        return 0;
    // G_CONNECT_SWAPPED (2) puts data first: not a handler this can wrap.
    if (!signal || strcmp(signal, "event") != 0 || !handler || (flags & 2))
        return real(instance, signal, handler, data, destroy, flags);
    Wrapped *w = malloc(sizeof *w);
    if (!w)
        return real(instance, signal, handler, data, destroy, flags);
    w->handler = (EventHandler)handler;
    w->data = data;
    w->destroy = destroy;
    return real(instance, signal, (GCallback)on_event, w, free_wrapped, flags);
}
