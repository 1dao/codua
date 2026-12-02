#include "theme.h"

#include <string.h>

/* Codua's presets use the same colors as the original native chat window. */
static const codua_theme themes[] = {
    {
        .name = "classic",
        .background = {253, 253, 253, 255},
        .sidebar = {248, 246, 246, 255},
        .heading = {32, 52, 55, 255},
        .field = {253, 253, 253, 255},
        .title = {228, 234, 233, 255}, .tab_rule = {224, 228, 228, 255},
        .mode_badge = {231, 233, 233, 255}, .secondary = {96, 113, 115, 255},
        .send = {32, 52, 55, 255}, .send_text = {253, 253, 253, 255},
        .widgets = {
            .button = {{214, 223, 222, 255}, {231, 233, 233, 255}, {224, 228, 228, 255}, {32, 52, 55, 255}, 14},
            .tree = {{0}, {239, 240, 240, 255}, {233, 232, 232, 255}, {71, 72, 74, 255}, {120, 135, 135, 255}, 31, 16, 14},
            .control = {.outline = {208, 216, 215, 255}},
        },
    },
    {
        .name = "light",
        .background = {236, 241, 248, 255},
        .sidebar = {249, 251, 254, 255},
        .heading = {22, 35, 55, 255},
        .field = {255, 255, 255, 255},
        .title = {220, 230, 243, 255}, .tab_rule = {207, 220, 236, 255},
        .mode_badge = {229, 238, 250, 255}, .secondary = {65, 86, 113, 255},
        .send = {40, 90, 177, 255}, .send_text = {255, 255, 255, 255},
        .widgets = {
            .button = {{203, 217, 235, 255}, {229, 238, 250, 255}, {207, 220, 236, 255}, {22, 35, 55, 255}, 14},
            .tree = {{0}, {229, 238, 250, 255}, {201, 221, 248, 255}, {30, 45, 68, 255}, {75, 105, 147, 255}, 31, 16, 14},
            .control = {.outline = {151, 168, 189, 255}},
        },
    },
    {
        .name = "dark",
        .background = {17, 25, 37, 255},
        .sidebar = {25, 36, 53, 255},
        .heading = {245, 248, 253, 255},
        .field = {34, 49, 72, 255},
        .title = {25, 36, 53, 255}, .tab_rule = {47, 65, 87, 255},
        .mode_badge = {46, 65, 91, 255}, .secondary = {162, 181, 207, 255},
        .send = {40, 90, 177, 255}, .send_text = {245, 248, 253, 255},
        .widgets = {
            .button = {{34, 49, 72, 255}, {46, 65, 91, 255}, {47, 65, 87, 255}, {245, 248, 253, 255}, 14},
            .tree = {{0}, {35, 47, 65, 255}, {44, 75, 115, 255}, {221, 231, 245, 255}, {141, 167, 202, 255}, 31, 16, 14},
            .control = {.outline = {66, 84, 109, 255}},
        },
    },
};

const codua_theme *codua_theme_find(const char *name)
{
    for (size_t i = 0; i < sizeof(themes) / sizeof(*themes); ++i) {
        if (strcmp(themes[i].name, name) == 0) return &themes[i];
    }
    return NULL;
}
