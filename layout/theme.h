#ifndef CODUA_LAYOUT_THEME_H
#define CODUA_LAYOUT_THEME_H

#include "xui.h"

typedef struct {
    const char *name;
    xui_color background, sidebar, heading, field, image_viewer;
    xui_color title, tab_rule, mode_badge, secondary, send, send_text;
    xui_theme widgets;
} codua_theme;

const codua_theme *codua_theme_find(const char *name);

#endif
