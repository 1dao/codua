#ifndef CODUA_LAYOUT_THEME_H
#define CODUA_LAYOUT_THEME_H

#include "xui.h"

typedef struct {
    const char *name;
    xui_color background, sidebar, divider, heading, field;
    xui_theme widgets;
} codua_theme;

const codua_theme *codua_theme_find(const char *name);

#endif
