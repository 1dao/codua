#include "theme.h"
#include "images.h"
#include "win32.h"

#include <math.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>
#include <windows.h>
#include "3rd/minilua.h"
#include "xlua/lua_xui.h"

static bool load_layout_file(xui_window *window, char *error, size_t capacity)
{
    static const wchar_t filename[] = L"codua.layout.json";
    wchar_t path[32768];
    const DWORD path_length = GetModuleFileNameW(NULL, path, ARRAYSIZE(path));
    wchar_t *name = path_length && path_length < ARRAYSIZE(path) ? wcsrchr(path, L'\\') : NULL;
    if (!name || (size_t)(name + 1 - path) + ARRAYSIZE(filename) > ARRAYSIZE(path)) {
        snprintf(error, capacity, "Could not locate codua.layout.json beside the executable");
        return false;
    }
    memcpy(name + 1, filename, sizeof(filename));
    return xui_window_load_layout_file(window, path, error, capacity);
}

static bool apply_theme(xui_window *window, const codua_theme *theme, char *error, size_t capacity)
{
    const xui_color hover = theme->mode_badge;
    const xui_color pressed = theme->widgets.tree.selected;
    const xui_color text = theme->heading;
    xui_button_style add = theme->widgets.button;
    add.text_size = 12;
    const xui_layout_style styles[] = {
        {"title", XUI_STYLE_COLOR, {.color = theme->title}},
        {"sidebar", XUI_STYLE_COLOR, {.color = theme->sidebar}},
        {"rule", XUI_STYLE_COLOR, {.color = theme->tab_rule}},
        {"outline", XUI_STYLE_COLOR, {.color = theme->widgets.control.outline}},
        {"field", XUI_STYLE_COLOR, {.color = theme->field}},
        {"badge", XUI_STYLE_COLOR, {.color = theme->mode_badge}},
        {"heading", XUI_STYLE_COLOR, {.color = theme->heading}},
        {"secondary", XUI_STYLE_COLOR, {.color = theme->secondary}},
        {"starter", XUI_STYLE_BUTTON, {.button = {theme->widgets.tree.hover, hover, pressed, text, 14}}},
        {"send", XUI_STYLE_BUTTON, {.button = {theme->send, theme->send, theme->send, theme->send_text, 14}}},
        {"title_icon", XUI_STYLE_BUTTON, {.button = {theme->title, hover, pressed, text, 14}}},
        {"conversation_icon", XUI_STYLE_BUTTON, {.button = {theme->background, hover, pressed, text, 14}}},
        {"close", XUI_STYLE_BUTTON, {.button = {theme->title, {234, 158, 160, 255}, {223, 127, 130, 255}, text, 14}}},
        {"sidebar_button", XUI_STYLE_BUTTON, {.button = {theme->sidebar, hover, pressed, text, 14}}},
        {"attach", XUI_STYLE_BUTTON, {.button = {theme->field, hover, pressed, text, 14}}},
        {"image_hit", XUI_STYLE_BUTTON, {.button = {{0}, {255, 255, 255, 24}, {0, 0, 0, 32}, {0}, 14}}},
        {"add", XUI_STYLE_BUTTON, {.button = add}},
        {"field", XUI_STYLE_EDIT, {.edit = {theme->field, text}}},
        {"sidebar", XUI_STYLE_EDIT, {.edit = {theme->sidebar, text}}},
    };
    const xui_form_style form = {
        theme->sidebar, text, text, theme->widgets.control.outline,
        theme->widgets.tree.hover, pressed, theme->widgets.tree.indicator, theme->field,
    };
    return xui_window_apply_layout_styles(window, styles, ARRAYSIZE(styles), error, capacity) &&
        xui_window_set_theme(window, &theme->widgets) &&
        xui_window_set_form_style(window, &form) &&
        xui_window_set_color(window, XUI_ROOT, theme->background);
}

static bool check_toolbar_resize(xui_window *window, xui_widget_id composer)
{
    const xui_widget_id toolbar = xui_window_find(window, "composer_toolbar");
    const xui_widget_id status = xui_window_find(window, "composer_status");
    const xui_widget_id models = xui_window_find(window, "models");
    const xui_widget_id send = xui_window_find(window, "send");
    const HWND edit = xui_window_win32_edit(window, composer);
    const HWND host = GetParent(edit);
    float logical_width, logical_height;
    RECT frame, client, native_edit;
    if (!host || !GetWindowRect(host, &frame) || !GetClientRect(host, &client) ||
        !xui_window_size(window, &logical_width, &logical_height) || logical_width <= 0) return false;
    const double scale = (client.right - client.left) / (double)logical_width;
    xui_rect before, after, bar, model_bounds, send_bounds, editor_bounds;
    if (!xui_window_bounds(window, status, &before) ||
        !SetWindowPos(host, NULL, 0, 0, frame.right - frame.left - lround(335 * scale),
            frame.bottom - frame.top, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE) ||
        !xui_window_bounds(window, status, &after) || after.width <= 0 || after.width >= before.width ||
        !xui_window_bounds(window, toolbar, &bar) || !xui_window_bounds(window, models, &model_bounds) ||
        !xui_window_bounds(window, send, &send_bounds) || !xui_window_bounds(window, composer, &editor_bounds) ||
        !GetWindowRect(edit, &native_edit)) return false;

    return model_bounds.width == 102 && send_bounds.width == 32 &&
        fabsf(send_bounds.x - model_bounds.x - model_bounds.width - 8) < 0.01f &&
        fabsf(send_bounds.x + send_bounds.width - bar.x - bar.width) < 0.01f &&
        native_edit.right - native_edit.left == lround(editor_bounds.width * scale) &&
        native_edit.bottom - native_edit.top == lround(editor_bounds.height * scale);
}

static bool check_view(xui_window *window, const codua_theme *theme)
{
    xui_theme actual_theme;
    if (!xui_window_get_theme(window, &actual_theme) ||
        memcmp(&actual_theme.tree.text, &theme->widgets.tree.text, sizeof(xui_color)) != 0 ||
        memcmp(&actual_theme.control.outline, &theme->widgets.control.outline, sizeof(xui_color)) != 0) return false;

    xui_rect previous, resized, editor_bounds;
    const xui_widget_id conversation = xui_window_find(window, "conversation");
    const xui_widget_id divider = xui_window_find(window, "divider");
    const xui_widget_id composer = xui_window_find_slot(window, "editor");
    if (!xui_window_bounds(window, conversation, &previous) || previous.width <= 0 || previous.height <= 0 ||
        !xui_window_set_splitter_position(window, divider, 240) ||
        !xui_window_bounds(window, conversation, &resized) || resized.x <= 0 || resized.width <= 0 ||
        !xui_window_bounds(window, composer, &editor_bounds) || editor_bounds.width <= 0 || editor_bounds.height <= 0 ||
        xui_window_select_count(window, xui_window_find(window, "models")) < 1) return false;
    const char draft[] = "Codua 原生界面\n多行输入";
    if (!xui_window_set_edit_text(window, composer, draft)) return false;

    char *actual = xui_window_get_edit_text(window, composer);
    const bool matches = actual && strcmp(actual, draft) == 0;
    xui_window_free_text(actual);
    return matches && check_toolbar_resize(window, composer);
}

int codua_layout_preview(int argc, char **argv)
{
    bool self_test = false;
    const char *theme_name = "classic";
    for (int i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--self-test") == 0) {
            self_test = true;
        } else if (strncmp(argv[i], "--theme=", 8) == 0) {
            theme_name = argv[i] + 8;
        } else {
            fprintf(stderr, "Usage: codua [--theme=classic|light|dark] [--self-test]\n");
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
    bool ok = window && load_layout_file(window, error, sizeof(error)) && apply_theme(window, theme, error, sizeof(error));
    if (ok && self_test) {
        // Like input-method helper windows, this window is outside the host tree.
        HWND helper = CreateWindowExW(0, L"STATIC", L"", 0, 0, 0, 0, 0, HWND_MESSAGE, NULL, NULL, NULL);
        ok = helper && PostMessageW(helper, WM_CLOSE, 0, 0) &&
            xui_window_step(window, 0, error, sizeof(error));
        if (helper && IsWindow(helper)) {
            DestroyWindow(helper);
            snprintf(error, sizeof(error), "Native message pump skipped a helper window");
            ok = false;
        }
        ok = ok && check_view(window, theme);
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

static int set_layout_theme(lua_State *lua)
{
    xui_window **handle = lua_touserdata(lua, lua_upvalueindex(1));
    const codua_theme *theme = codua_theme_find(luaL_checkstring(lua, 1));
    if (!theme) return luaL_argerror(lua, 1, "expected classic, light, or dark");
    char error[192] = {0};
    lua_pushboolean(lua, !xui_window_closed(*handle) && apply_theme(*handle, theme, error, sizeof(error)));
    if (*error) {
        lua_pushstring(lua, error);
        return 2;
    }
    return 1;
}

static int open_layout_window(lua_State *lua)
{
    const char *theme_name = luaL_optstring(lua, 1, "classic");
    const codua_theme *theme = codua_theme_find(theme_name);
    if (!theme) return luaL_argerror(lua, 1, "expected classic, light, or dark");
    xui_window **handle = xui_lua_window_handle(lua);
    char error[256] = {0};
    *handle = xui_window_open(940, 650, "Codua");
    if (!*handle || !load_layout_file(*handle, error, sizeof(error)) ||
        !apply_theme(*handle, theme, error, sizeof(error)) || !codua_attach_image_paste(*handle)) {
        xui_window_destroy(*handle);
        *handle = NULL;
        lua_pushnil(lua);
        lua_pushstring(lua, *error ? error : "Could not initialize the Codua native UI");
        return 2;
    }
    lua_pushvalue(lua, -1);
    lua_pushcclosure(lua, set_layout_theme, 1);
    lua_pushvalue(lua, -2);
    lua_pushcclosure(lua, codua_take_image_paste, 1);
    lua_pushvalue(lua, -3);
    lua_pushcclosure(lua, codua_image_texture, 1);
    return 4;
}

int luaopen_codua_native_view(lua_State *lua)
{
    luaL_requiref(lua, "xui", luaopen_xui, 0);
    lua_pop(lua, 1);
    static const luaL_Reg methods[] = {
        {"open", open_layout_window}, {NULL, NULL},
    };
    luaL_newlib(lua, methods);
    return 1;
}
