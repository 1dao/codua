#include "theme.h"
#include "image.h"

#include <math.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>
#ifdef _WIN32
#include <windows.h>
#endif
#include "3rd/minilua.h"
#include "xlua/lua_xui.h"
#include "../tools/codua_resources.h"

static bool load_layout_file(xui_window *window, char *error, size_t capacity)
{
    xui_path_char path[32768];
    if (!codua_layout_path(path, ARRAYSIZE(path))) {
        snprintf(error, capacity, "Could not locate codua.layout.json beside the executable");
        return false;
    }
    if (!xui_window_load_layout_file(window, path, error, capacity)) return false;

#ifdef _WIN32
    const HICON icon = LoadIconW(GetModuleHandleW(NULL), MAKEINTRESOURCEW(CODUA_APP_ICON));
    if (icon) xui_window_set_icon(window, icon);
#endif
    // User layouts saved before the borderless option still draw the composer frame.
    if (!xui_window_set_edit_borderless(window, xui_window_find_slot(window, "editor"), true)) {
        snprintf(error, capacity, "Could not style the composer");
        return false;
    }
    return true;
}

static bool apply_theme(xui_window *window, const codua_theme *theme, char *error, size_t capacity)
{
    const xui_color hover = theme->mode_badge;
    const xui_color pressed = theme->widgets.tree.selected;
    const xui_color text = theme->heading;
    xui_button_style add = theme->widgets.button;
    add.text_size = 12;
    const xui_layout_style styles[] = {
        {.name = "title", .kind = XUI_STYLE_COLOR, .value = {.color = theme->title}},
        {.name = "sidebar", .kind = XUI_STYLE_COLOR, .value = {.color = theme->sidebar}},
        {.name = "rule", .kind = XUI_STYLE_COLOR, .value = {.color = theme->tab_rule}},
        {.name = "composer", .kind = XUI_STYLE_COLOR, .value = {.color = theme->field},
            .has_radius = true, .radius = 17, .frame_width = 1, .frame_color = theme->widgets.control.outline},
        {.name = "field", .kind = XUI_STYLE_COLOR, .value = {.color = theme->field}},
        {.name = "image_viewer", .kind = XUI_STYLE_COLOR, .value = {.color = theme->image_viewer}},
        {.name = "badge", .kind = XUI_STYLE_COLOR, .value = {.color = theme->mode_badge}},
        {.name = "heading", .kind = XUI_STYLE_COLOR, .value = {.color = theme->heading}},
        {.name = "secondary", .kind = XUI_STYLE_COLOR, .value = {.color = theme->secondary}},
        {.name = "composer_hint", .kind = XUI_STYLE_COLOR, .value = {.color = theme->secondary},
            .label_text_size = 13},
        {.name = "starter", .kind = XUI_STYLE_BUTTON, .value = {.button = {theme->widgets.tree.hover, hover, pressed, text, 14}}},
        {.name = "send", .kind = XUI_STYLE_BUTTON, .value = {.button = {theme->send, theme->send, theme->send, theme->send_text, 14}}},
        {.name = "title_icon", .kind = XUI_STYLE_BUTTON, .value = {.button = {theme->title, hover, pressed, text, 14}},
            .has_radius = true, .radius = 6},
        {.name = "conversation_icon", .kind = XUI_STYLE_BUTTON, .value = {.button = {theme->background, hover, pressed, text, 14}}},
        {.name = "close", .kind = XUI_STYLE_BUTTON, .value = {.button = {theme->title, {234, 158, 160, 255}, {223, 127, 130, 255}, text, 14}}},
        {.name = "sidebar_button", .kind = XUI_STYLE_BUTTON, .value = {.button = {theme->sidebar, hover, pressed, text, 14}}},
        {.name = "sidebar_icon", .kind = XUI_STYLE_BUTTON,
            .value = {.button = {theme->sidebar, hover, pressed, theme->secondary, 20}}},
        {.name = "attach", .kind = XUI_STYLE_BUTTON, .value = {.button = {theme->field, hover, pressed, text, 14}}},
        {.name = "image_hit", .kind = XUI_STYLE_BUTTON, .value = {.button = {{0}, {255, 255, 255, 24}, {0, 0, 0, 32}, {0}, 14}}},
        {.name = "add", .kind = XUI_STYLE_BUTTON, .value = {.button = add}},
        {.name = "field", .kind = XUI_STYLE_EDIT, .value = {.edit = {theme->field, text}}},
        {.name = "sidebar", .kind = XUI_STYLE_EDIT, .value = {.edit = {theme->sidebar, text}}},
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

#ifdef _WIN32
static bool check_toolbar_resize(xui_window *window, xui_widget_id composer)
{
    const xui_widget_id toolbar = xui_window_find(window, "composer_toolbar");
    const xui_widget_id status = xui_window_find(window, "composer_status");
    const xui_widget_id models = xui_window_find(window, "models");
    const xui_widget_id send = xui_window_find(window, "send");
    const HWND edit = xui_window_native_control(window, composer);
    const HWND host = xui_window_native_handle(window);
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

    return model_bounds.width == 122 && send_bounds.width == 32 &&
        fabsf(send_bounds.x - model_bounds.x - model_bounds.width - 8) < 0.01f &&
        fabsf(send_bounds.x + send_bounds.width - bar.x - bar.width) < 0.01f &&
        native_edit.right - native_edit.left == lround(editor_bounds.width * scale) &&
        native_edit.bottom - native_edit.top == lround(editor_bounds.height * scale);
}

static bool check_native_colors(xui_window *window, const codua_theme *theme)
{
    const HWND host = xui_window_native_handle(window);
    const char *edits[] = {"editor", "search", "rename", "model_name", "inspector_detail"};
    const char *selects[] = {"models", "model_auth", "model_protocol"};
    HDC dc = CreateCompatibleDC(NULL);
    if (!dc) return false;
    bool ok = true;
    for (size_t i = 0; ok && i < ARRAYSIZE(edits); ++i) {
        HWND edit = xui_window_native_control(window, xui_window_find(window, edits[i]));
        xui_color fill = strcmp(edits[i], "inspector_detail") == 0 ? theme->sidebar : theme->field;
        ok = edit && SendMessageW(host, WM_CTLCOLOREDIT, (WPARAM)dc, (LPARAM)edit) &&
            GetBkColor(dc) == RGB(fill.r, fill.g, fill.b) &&
            GetTextColor(dc) == RGB(theme->heading.r, theme->heading.g, theme->heading.b);
        if (!ok) fprintf(stderr, "Unexpected edit colors: %s\n", edits[i]);
    }
    // The rounded field leaves the top-left pixel in the shared popup background.
    HBITMAP pixel = CreateBitmap(1, 1, 1, 32, NULL);
    HGDIOBJ previous = pixel ? SelectObject(dc, pixel) : NULL;
    ok = ok && previous;
    const xui_color root = theme->background;
    for (size_t i = 0; ok && i < ARRAYSIZE(selects); ++i) {
        HWND combo = xui_window_native_control(window, xui_window_find(window, selects[i]));
        SetPixel(dc, 0, 0, RGB(255, 0, 255));
        if (combo) SendMessageW(combo, WM_PRINTCLIENT, (WPARAM)dc, PRF_CLIENT);
        ok = combo && GetPixel(dc, 0, 0) == RGB(root.r, root.g, root.b);
        if (!ok) fprintf(stderr, "Unexpected select background: %s\n", selects[i]);
    }
    if (previous) SelectObject(dc, previous);
    if (pixel) DeleteObject(pixel);
    DeleteDC(dc);
    return ok;
}
#else
bool codua_check_appkit_colors(xui_window *window, const codua_theme *theme);
bool codua_check_appkit_resize(xui_window *window, xui_widget_id composer);
#define check_native_colors codua_check_appkit_colors
#define check_toolbar_resize codua_check_appkit_resize
#endif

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
    const codua_theme *defaults = codua_theme_find(theme_name);
    if (!defaults) {
        fprintf(stderr, "Unknown theme '%s' (expected classic, light or dark)\n", theme_name);
        return 2;
    }
    char error[256] = {0};
    xui_window *window = xui_window_open(940, 650, "Codua");
    bool ok = window && load_layout_file(window, error, sizeof(error));
    const codua_theme theme = ok ? codua_theme_load(defaults) : *defaults;
    ok = ok && apply_theme(window, &theme, error, sizeof(error));
    if (ok && self_test) {
#ifdef _WIN32
        // Like input-method helper windows, this window is outside the host tree.
        HWND helper = CreateWindowExW(0, L"STATIC", L"", 0, 0, 0, 0, 0, HWND_MESSAGE, NULL, NULL, NULL);
        ok = helper && PostMessageW(helper, WM_CLOSE, 0, 0) &&
            xui_window_step(window, 0, error, sizeof(error));
        if (helper && IsWindow(helper)) {
            DestroyWindow(helper);
            snprintf(error, sizeof(error), "Native message pump skipped a helper window");
            ok = false;
        }
#else
        ok = xui_window_step(window, 0, error, sizeof(error));
#endif
        const char *names[] = {"classic", "light", "dark"};
        const xui_widget_id form = xui_window_find(window, "model_editor");
        ok = ok && xui_window_set_visible(window, form, true);
        for (size_t i = 0; ok && i < ARRAYSIZE(names); ++i) {
            const codua_theme *next = codua_theme_find(names[i]);
            ok = apply_theme(window, next, error, sizeof(error)) && check_native_colors(window, next);
        }
        ok = ok && apply_theme(window, &theme, error, sizeof(error)) &&
            check_native_colors(window, &theme) && xui_window_set_visible(window, form, false) &&
            check_view(window, &theme);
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
    codua_theme *current = lua_touserdata(lua, lua_upvalueindex(2));
    char error[192] = {0};
    bool ok = false;
    if (!xui_window_closed(*handle)) {
        if (lua_isnoneornil(lua, 1)) {
            ok = codua_theme_edit(*handle, current, apply_theme, error, sizeof(error));
        } else {
            const codua_theme *defaults = codua_theme_find(luaL_checkstring(lua, 1));
            if (!defaults) return luaL_argerror(lua, 1, "expected classic, light, or dark");
            const codua_theme theme = codua_theme_load(defaults);
            ok = apply_theme(*handle, &theme, error, sizeof(error));
            if (ok) {
                *current = theme;
                if (lua_toboolean(lua, 2) && !codua_theme_save_choice(defaults))
                    snprintf(error, sizeof(error), "主题已切换，但无法保存到布局文件。");
            }
        }
    }
    lua_pushboolean(lua, ok);
    if (*error) {
        lua_pushstring(lua, error);
        return 2;
    }
    return 1;
}

static int take_editor_image(lua_State *lua)
{
    xui_window *window = *(xui_window **)lua_touserdata(lua, lua_upvalueindex(1));
    int count = _xui_lua_take_image_paste(lua, window, xui_window_find(window, "editor"));
    if (count == 2) {
        lua_pop(lua, 1);
        lua_pushliteral(lua, "无法读取剪贴板图片。");
    }
    return count;
}

static int image_texture(lua_State *lua)
{
    int count = _xui_lua_image_texture(lua, lua_upvalueindex(1), 1);
    return count == 3 ? count : 0;
}

static int open_layout_window(lua_State *lua)
{
    const char *theme_name = luaL_optstring(lua, 1, "classic");
    const codua_theme *defaults = codua_theme_find(theme_name);
    if (!defaults) return luaL_argerror(lua, 1, "expected classic, light, or dark");
    if (lua_toboolean(lua, 2)) defaults = codua_theme_preferred(defaults);
    xui_window **handle = xui_lua_window_handle(lua);
    char error[256] = {0};
    *handle = xui_window_open(940, 650, "Codua");
    const bool loaded = *handle && load_layout_file(*handle, error, sizeof(error));
    const codua_theme theme = loaded ? codua_theme_load(defaults) : *defaults;
    if (!loaded || !apply_theme(*handle, &theme, error, sizeof(error)) ||
        !xui_window_enable_image_paste(*handle, xui_window_find(*handle, "editor"))) {
        xui_window_destroy(*handle);
        *handle = NULL;
        lua_pushnil(lua);
        lua_pushstring(lua, *error ? error : "Could not initialize the Codua native UI");
        return 2;
    }
    lua_pushvalue(lua, -1);
    codua_theme *current = lua_newuserdatauv(lua, sizeof(*current), 0);
    *current = theme;
    lua_pushcclosure(lua, set_layout_theme, 2);
    lua_pushvalue(lua, -2);
    lua_pushcclosure(lua, take_editor_image, 1);
    lua_pushvalue(lua, -3);
    lua_pushcclosure(lua, image_texture, 1);
    lua_pushcfunction(lua, _xui_lua_read_image_file);
    lua_pushstring(lua, theme.name);
    return 6;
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
