// versailles_win_settings.h - What the Settings window hears without a new description of its pages.

#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// How loud it is now, from 0 to 100, for the level bar of the page that is open. From any thread, and many times a second:
/// without a window it does nothing.
void versailles_win_settings_level(int32_t percent);

/// 1 when Windows reports an active screen reader (SPI_GETSCREENREADER), 0 otherwise.
int32_t versailles_win_screen_reader_active(void);

/// 1 when the pointer is over the Settings window or the person moved keyboard focus onto one of its buttons.
int32_t versailles_win_settings_held_by_person(void);

/// The keys drawn on the shortcut page, each down with its own press or click. Swift has the rule (`WindowsDrawnKeys`); the window tells what
/// happened and draws the answer: one bit for each key that is down, in order.
enum {
    VERSAILLES_WIN_DRAWN_KEYS_SHOW = 0,    // these are drawn now, and none is down. names: apart by a tab
    VERSAILLES_WIN_DRAWN_KEYS_KEY = 1,     // key: VK_*, with left and right apart
    VERSAILLES_WIN_DRAWN_KEYS_POINTER = 2, // key: which of those drawn
    VERSAILLES_WIN_DRAWN_KEYS_LATER = 3    // the time it asked to be told of
};
/// now: in seconds. next_release: when to tell again (LATER), 0 for never. On the window's thread.
typedef uint32_t (*versailles_win_drawn_keys_callback)(int32_t what, const char* names_utf8, int32_t key, int32_t is_down, double now, double* next_release);
void versailles_win_settings_set_drawn_keys(versailles_win_drawn_keys_callback callback);

/// Shows the native `IFileSaveDialog` and returns a malloc'd UTF-8 file path (release with `versailles_win_free`), or NULL when
/// cancelled or failed.
char* versailles_win_save_file(const char* default_name, const char* filter_name, const char* filter_spec, const char* default_ext);

#ifdef __cplusplus
}
#endif
