#include "theme.h"

#include <stdio.h>
#include <string.h>

static const char layout[] =
    "{\"type\":\"panel\",\"id\":\"root\",\"left\":0,\"top\":0,\"right\":0,\"bottom\":0,\"children\":["
    "{\"type\":\"panel\",\"id\":\"sidebar\",\"children\":["
        "{\"type\":\"label\",\"id\":\"history_title\",\"left\":16,\"top\":16,\"right\":12,\"height\":30,\"text\":\"会话\"},"
        "{\"type\":\"tree\",\"id\":\"history\",\"left\":16,\"top\":58,\"right\":12,\"bottom\":16,\"radius\":7}]},"
    "{\"type\":\"panel\",\"id\":\"divider\"},"
    "{\"type\":\"panel\",\"id\":\"conversation\",\"children\":["
        "{\"type\":\"label\",\"id\":\"title\",\"left\":16,\"top\":16,\"right\":16,\"height\":30,\"text\":\"新对话\"},"
        "{\"type\":\"tree\",\"id\":\"transcript\",\"left\":16,\"top\":58,\"right\":16,\"bottom\":106},"
        "{\"type\":\"panel\",\"id\":\"composer_frame\",\"left\":16,\"right\":16,\"bottom\":16,\"height\":74,\"radius\":17,\"children\":["
            "{\"type\":\"panel\",\"id\":\"composer_fill\",\"left\":1,\"right\":1,\"top\":1,\"bottom\":1,\"radius\":16,\"children\":["
                "{\"type\":\"slot\",\"id\":\"composer\",\"left\":8,\"right\":8,\"top\":8,\"bottom\":8}]}]}]}]}";

static bool load_view(xui_window *window, char *error, size_t capacity)
{
    const xui_window_splitter splitter = {
        .axis = XUI_SPLIT_X, .size = 8, .first_min = 148, .second_min = 340,
    };
    if (!xui_window_load_layout(window, layout, sizeof(layout) - 1, error, capacity)) return false;

    const xui_widget_id composer = xui_window_find_slot(window, "composer");
    return xui_window_attach_splitter(window, xui_window_find(window, "divider"),
        xui_window_find(window, "sidebar"), xui_window_find(window, "conversation"), &splitter, 212) &&
        xui_window_attach_edit(window, composer, "", XUI_EDIT_MULTILINE) &&
        xui_window_focus(window, composer);
}

static bool apply_theme(xui_window *window, const codua_theme *theme)
{
    return xui_window_set_theme(window, &theme->widgets) &&
        xui_window_set_edit_colors(window, xui_window_find_slot(window, "composer"), theme->field, theme->heading) &&
        xui_window_set_color(window, XUI_ROOT, theme->background) &&
        xui_window_set_color(window, xui_window_find(window, "sidebar"), theme->sidebar) &&
        xui_window_set_color(window, xui_window_find(window, "divider"), theme->divider) &&
        xui_window_set_color(window, xui_window_find(window, "composer_frame"), theme->divider) &&
        xui_window_set_color(window, xui_window_find(window, "composer_fill"), theme->field) &&
        xui_window_set_color(window, xui_window_find(window, "history_title"), theme->heading) &&
        xui_window_set_color(window, xui_window_find(window, "title"), theme->heading);
}

static bool check_view(xui_window *window, const codua_theme *theme)
{
    xui_theme actual_theme;
    if (!xui_window_get_theme(window, &actual_theme) ||
        memcmp(&actual_theme.tree.text, &theme->widgets.tree.text, sizeof(xui_color)) != 0) return false;

    const xui_widget_id composer = xui_window_find_slot(window, "composer");
    const char draft[] = "Codua 原生界面\n多行输入";
    if (!xui_window_set_edit_text(window, composer, draft)) return false;

    char *actual = xui_window_get_edit_text(window, composer);
    const bool matches = actual && strcmp(actual, draft) == 0;
    xui_window_free_text(actual);
    return matches;
}

int main(int argc, char **argv)
{
    bool self_test = false;
    const char *theme_name = "classic";
    for (int i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--self-test") == 0) {
            self_test = true;
        } else if (strncmp(argv[i], "--theme=", 8) == 0) {
            theme_name = argv[i] + 8;
        } else {
            fprintf(stderr, "Usage: codua_native_ui [--theme=classic|light|dark] [--self-test]\n");
            return 2;
        }
    }
    const codua_theme *theme = codua_theme_find(theme_name);
    if (!theme) {
        fprintf(stderr, "Unknown theme '%s' (expected classic, light or dark)\n", theme_name);
        return 2;
    }
    char error[256] = {0};
    xui_window *window = xui_window_open(940, 650, "Codua");
    bool ok = window && load_view(window, error, sizeof(error)) && apply_theme(window, theme);
    if (ok && self_test) {
        ok = xui_window_step(window, 0, error, sizeof(error)) && check_view(window, theme);
        if (ok) puts("PASS Codua native UI");
    }
    while (ok && !self_test && !xui_window_closed(window)) {
        ok = xui_window_step(window, 16, error, sizeof(error));
        xui_window_event event;
        while (ok && xui_window_poll_event(window, &event)) {
            if (event.kind == XUI_WINDOW_CLOSE) break;
        }
    }
    if (!ok) fprintf(stderr, "%s\n", *error ? error : "Could not run the Codua native UI");
    xui_window_destroy(window);
    return ok ? 0 : 1;
}
