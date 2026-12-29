#ifndef CODUA_LAYOUT_THEME_H
#define CODUA_LAYOUT_THEME_H

#include "xui.h"
#ifdef __APPLE__
#define ARRAYSIZE(a) (sizeof(a) / sizeof((a)[0]))
#endif

typedef struct {
    const char *name;
    xui_color background, sidebar, heading, field, image_viewer;
    xui_color title, tab_rule, mode_badge, secondary, send, send_text;
    xui_theme widgets;
} codua_theme;

const codua_theme *codua_theme_find(const char *name);
bool codua_layout_path(xui_path_char *path, size_t capacity);
codua_theme codua_theme_load(const codua_theme *defaults);
const codua_theme *codua_theme_preferred(const codua_theme *fallback);
bool codua_theme_save_choice(const codua_theme *theme);

typedef bool (*codua_apply_theme_fn)(xui_window *, const codua_theme *, char *, size_t);
bool codua_theme_edit(xui_window *window, codua_theme *theme, codua_apply_theme_fn apply,
                      char *error, size_t capacity);

#endif
