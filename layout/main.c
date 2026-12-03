#include "theme.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
#include <windows.h>
#include "3rd/minilua.h"
#include "xlua/lua_xui.h"
#include "utils.h"
#include "win32.h"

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
    FILE *file = _wfopen(path, L"rb");
    if (!file) {
        snprintf(error, capacity, "Could not open codua.layout.json beside the executable");
        return false;
    }

    char *json = malloc(XUI_LAYOUT_MAX_BYTES + 1);
    const size_t length = json ? fread(json, 1, XUI_LAYOUT_MAX_BYTES + 1, file) : 0;
    const bool readable = json && !ferror(file) && length <= XUI_LAYOUT_MAX_BYTES;
    fclose(file);
    if (!readable) snprintf(error, capacity, "Could not read codua.layout.json within the 1 MiB layout limit");
    const bool loaded = readable && xui_window_load_layout(window, json, length, error, capacity);
    free(json);
    return loaded;
}

static bool load_view(xui_window *window, char *error, size_t capacity)
{
    if (!load_layout_file(window, error, capacity)) return false;

    const xui_widget_id sidebar = xui_window_find(window, "sidebar");
    const xui_widget_id divider = xui_window_find(window, "divider");
    const xui_widget_id conversation = xui_window_find(window, "conversation");
    const xui_widget_id editor = xui_window_find_slot(window, "editor");
    const xui_widget_id search = xui_window_find_slot(window, "search");
    xui_rect sidebar_bounds, divider_bounds;
    if (!xui_window_bounds(window, sidebar, &sidebar_bounds) ||
        !xui_window_bounds(window, divider, &divider_bounds)) {
        snprintf(error, capacity, "The Codua layout requires sidebar and divider panels");
        return false;
    }
    const xui_window_splitter splitter = {
        .axis = XUI_SPLIT_X, .size = divider_bounds.width, .first_min = 240, .second_min = 350,
    };
    const xui_edit_options prompt = {"问点什么，或描述一个任务…   @ 引用文件", XUI_EDIT_SCROLLBAR_AUTO};
    const xui_edit_options query = {.placeholder = "搜索会话或工作区"};
    const xui_window_title_bar title_bar = {
        .drag = xui_window_find(window, "title_drag"),
        .minimize = xui_window_find(window, "minimize"),
        .maximize = xui_window_find(window, "maximize"),
        .close = xui_window_find(window, "close"),
    };
    if (!xui_window_attach_splitter(window, divider, sidebar, conversation, &splitter, sidebar_bounds.width) ||
        !xui_window_attach_edit_with_options(window, editor, "", XUI_EDIT_MULTILINE, &prompt) ||
        !xui_window_attach_edit_with_options(window, search, "", XUI_EDIT_SINGLE_LINE, &query) ||
        !xui_window_set_visible(window, xui_window_find(window, "inspector"), false) ||
        !xui_window_set_visible(window, xui_window_find(window, "rename"), false) ||
        !xui_window_set_visible(window, xui_window_find(window, "rename_save"), false) ||
        !xui_window_set_visible(window, xui_window_find(window, "rename_cancel"), false) ||
        !xui_window_set_visible(window, xui_window_find(window, "conversation_header"), false) ||
        !xui_window_set_visible(window, xui_window_find(window, "transcript_frame"), false) ||
        !xui_window_set_title_bar(window, &title_bar)) {
        snprintf(error, capacity, "Could not initialize the Codua layout controls");
        return false;
    }
    return true;
}

static bool apply_theme(xui_window *window, const codua_theme *theme)
{
    const struct { const char *id; xui_color color; } colors[] = {
        {"title_bar", theme->title}, {"sidebar", theme->sidebar}, {"inspector", theme->sidebar},
        {"tab_rule", theme->tab_rule}, {"composer", theme->widgets.control.outline},
        {"composer_fill", theme->field}, {"composer_mode_badge", theme->mode_badge},
        {"caption", theme->heading}, {"heading", theme->heading}, {"welcome_title", theme->heading},
        {"welcome_hint", theme->secondary}, {"composer_hint", theme->secondary}, {"composer_mode", theme->heading},
        {"activity", theme->secondary}, {"readiness", theme->secondary},
        {"inspector_title", theme->heading}, {"inspector_description", theme->secondary},
    };
    for (size_t i = 0; i < sizeof(colors) / sizeof(*colors); ++i) {
        if (!xui_window_set_color(window, xui_window_find(window, colors[i].id), colors[i].color)) return false;
    }
    const xui_button_style starter = {theme->widgets.tree.hover, theme->mode_badge,
        theme->widgets.tree.selected, theme->heading, 14};
    const xui_button_style send = {theme->send, theme->send, theme->send, theme->send_text, 14};
    const char *const actions[] = {"start_project", "start_feature", "start_debug", "chat_tab"};
    for (size_t i = 0; i < sizeof(actions) / sizeof(*actions); ++i) {
        if (!xui_window_set_button_style(window, xui_window_find(window, actions[i]), &starter)) return false;
    }
    const xui_button_style title_icon = {theme->title, theme->mode_badge,
        theme->widgets.tree.selected, theme->heading, 14};
    const xui_button_style conversation_icon = {theme->background, theme->mode_badge,
        theme->widgets.tree.selected, theme->heading, 14};
    const xui_button_style close_button = {theme->title, {234, 158, 160, 255},
        {223, 127, 130, 255}, theme->heading, 14};
    const xui_button_style sidebar_button = {theme->sidebar, theme->mode_badge,
        theme->widgets.tree.selected, theme->heading, 14};
    const xui_button_style attach_button = {theme->field, theme->mode_badge,
        theme->widgets.tree.selected, theme->heading, 14};
    xui_button_style add_button = theme->widgets.button;
    add_button.text_size = 12;
    return xui_window_set_button_style(window, xui_window_find(window, "send"), &send) &&
        xui_window_set_button_style(window, xui_window_find(window, "show_sidebar"), &title_icon) &&
        xui_window_set_button_style(window, xui_window_find(window, "main_menu"), &title_icon) &&
        xui_window_set_button_style(window, xui_window_find(window, "actions"), &conversation_icon) &&
        xui_window_set_button_style(window, xui_window_find(window, "minimize"), &title_icon) &&
        xui_window_set_button_style(window, xui_window_find(window, "maximize"), &title_icon) &&
        xui_window_set_button_style(window, xui_window_find(window, "close"), &close_button) &&
        xui_window_set_button_style(window, xui_window_find(window, "collapse_sidebar"), &sidebar_button) &&
        xui_window_set_button_style(window, xui_window_find(window, "attach"), &attach_button) &&
        xui_window_set_button_style(window, xui_window_find(window, "inspector_add"), &add_button) &&
        xui_window_set_theme(window, &theme->widgets) &&
        xui_window_set_color(window, XUI_ROOT, theme->background) &&
        xui_window_set_edit_colors(window, xui_window_find_slot(window, "editor"), theme->field, theme->heading) &&
        xui_window_set_edit_colors(window, xui_window_find_slot(window, "search"), theme->field, theme->heading) &&
        xui_window_set_edit_colors(window, xui_window_find_slot(window, "inspector_detail"), theme->sidebar, theme->heading) &&
        xui_window_set_edit_colors(window, xui_window_find_slot(window, "rename"), theme->field, theme->heading);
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
    return matches;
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
    bool ok = window && load_view(window, error, sizeof(error)) && apply_theme(window, theme);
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
    lua_pushboolean(lua, !xui_window_closed(*handle) && apply_theme(*handle, theme));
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
    if (!*handle || !load_view(*handle, error, sizeof(error)) || !apply_theme(*handle, theme)) {
        xui_window_destroy(*handle);
        *handle = NULL;
        lua_pushnil(lua);
        lua_pushstring(lua, *error ? error : "Could not initialize the Codua native UI");
        return 2;
    }
    lua_pushvalue(lua, -1);
    lua_pushcclosure(lua, set_layout_theme, 1);
    return 2;
}

typedef struct {
    lua_State *lua;
    xui_win32_form_field *fields;
    size_t count;
    const wchar_t *title;
} settings_form_context;

static bool save_settings_form(void *opaque, HWND dialog, bool saving)
{
    if (!saving) return true;
    const settings_form_context *context = opaque;
    lua_State *lua = context->lua;
    lua_pushvalue(lua, 5);
    lua_createtable(lua, (int)context->count, 0);
    for (size_t i = 0; i < context->count; ++i) {
        wchar_t *wide = xui_win32_form_read_value(&context->fields[i]);
        char *value = wide ? xui_utf16_to_utf8_alloc(wide, wcslen(wide)) : NULL;
        free(wide);
        if (!value) {
            lua_pop(lua, 2);
            MessageBoxW(dialog, L"无法读取配置。", context->title, MB_OK | MB_ICONWARNING);
            return false;
        }
        lua_pushstring(lua, value);
        free(value);
        lua_rawseti(lua, -2, (lua_Integer)i + 1);
    }
    const bool saved = lua_pcall(lua, 1, 1, 0) == LUA_OK && lua_isnil(lua, -1);
    if (!saved) {
        const char *error = lua_tostring(lua, -1);
        wchar_t *wide = error ? xui_utf8_to_utf16_alloc(error, strlen(error)) : NULL;
        MessageBoxW(dialog, wide ? wide : L"无法保存配置。", context->title, MB_OK | MB_ICONWARNING);
        free(wide);
    }
    lua_pop(lua, 1);
    return saved;
}

static int show_settings_form(lua_State *lua, xui_win32_form *form, const wchar_t *confirm)
{
    const codua_theme *theme = codua_theme_find(luaL_checkstring(lua, 1));
    if (!theme) return luaL_argerror(lua, 1, "invalid theme");
    luaL_checktype(lua, 2, LUA_TTABLE);
    const char *operation = luaL_checkstring(lua, 3);
    luaL_checktype(lua, 5, LUA_TFUNCTION);
    for (size_t i = 0; i < form->field_count; ++i) {
        lua_rawgeti(lua, 2, (lua_Integer)i + 1);
        luaL_checktype(lua, -1, LUA_TSTRING);
        lua_pop(lua, 1);
    }
    bool ready = true;
    for (size_t i = 0; i < form->field_count; ++i) {
        lua_rawgeti(lua, 2, (lua_Integer)i + 1);
        size_t length;
        const char *value = lua_tolstring(lua, -1, &length);
        form->fields[i].value = xui_utf8_to_utf16_alloc(value, length);
        lua_pop(lua, 1);
        form->fields[i].height = 27;
        ready = ready && form->fields[i].value;
    }
    settings_form_context context = {lua, form->fields, form->field_count, form->title};
    form->preview = save_settings_form;
    form->context = &context;
    const xui_win32_form_style style = {
        theme->sidebar, theme->heading, theme->heading, theme->widgets.control.outline,
        theme->widgets.tree.hover, theme->widgets.tree.selected, theme->widgets.tree.indicator,
        {theme->sidebar, theme->field, theme->widgets.control.outline},
    };
    HWND owner = GetActiveWindow();
    const INT_PTR result = ready ? xui_win32_form_show(owner, form, &style) : -1;
    const bool confirmed = result == IDRETRY && confirm &&
        MessageBoxW(owner, confirm, form->title, MB_YESNO | MB_ICONQUESTION | MB_DEFBUTTON2) == IDYES;
    for (size_t i = 0; i < form->field_count; ++i) free((void *)form->fields[i].value);
    if (result == -1) {
        lua_pushnil(lua);
        lua_pushliteral(lua, "无法打开配置窗口。");
        return 2;
    }
    if (confirmed) lua_pushstring(lua, operation);
    else if (result == IDOK) lua_pushliteral(lua, "saved");
    else lua_pushnil(lua);
    return 1;
}

static int edit_model(lua_State *lua)
{
    const char *operation = luaL_checkstring(lua, 3);
    const bool has_token = lua_toboolean(lua, 4);
    const bool adding = strcmp(operation, "add") == 0;
    const bool remove = strcmp(operation, "delete") == 0;
    const bool restore = strcmp(operation, "restore") == 0;
    static const xui_win32_form_option protocols[] = {
        {L"自动识别", L""},
        {L"OpenAI (Chat Completions)", L"openai"},
        {L"OpenAI (Responses)", L"responses"},
        {L"Anthropic (Messages)", L"anthropic"},
    };
    xui_win32_form_field fields[] = {
        {.label = L"显示名称（可选）", .style = ES_AUTOHSCROLL},
        {.label = L"服务地址", .style = ES_AUTOHSCROLL},
        {.label = L"模型 ID", .style = ES_AUTOHSCROLL},
        {.label = L"协议", .options = protocols, .option_count = ARRAYSIZE(protocols)},
        {.label = has_token ? L"Token（留空保留现有凭据）" : L"Token（可选）",
            .style = ES_AUTOHSCROLL | ES_PASSWORD},
        {.label = L"代理（留空继承，direct 直连）", .style = ES_AUTOHSCROLL},
    };
    xui_win32_form form = {
        .title = adding ? L"新增模型" : L"编辑模型",
        .fields = fields, .field_count = ARRAYSIZE(fields), .accept = L"保存", .cancel = L"取消",
        .alternate = remove ? L"删除模型" : restore ? L"恢复配置" : NULL,
    };
    return show_settings_form(lua, &form, remove ? L"删除此模型配置？" : L"恢复配置文件中的模型设置？");
}

static int edit_mcp(lua_State *lua)
{
    const bool adding = strcmp(luaL_checkstring(lua, 3), "add") == 0;
    const bool has_secrets = lua_toboolean(lua, 4);
    static const xui_win32_form_option transports[] = {
        {L"HTTP", L"http"}, {L"SSE", L"sse"}, {L"stdio", L"stdio"},
    };
    xui_win32_form_field fields[] = {
        {.label = L"名称", .style = ES_AUTOHSCROLL},
        {.label = L"传输方式", .options = transports, .option_count = ARRAYSIZE(transports)},
        {.label = L"服务地址或命令", .style = ES_AUTOHSCROLL},
        {.label = L"命令参数 JSON", .style = ES_AUTOHSCROLL},
        {.label = has_secrets ? L"环境变量 / 请求头（留空保留）" : L"环境变量 / 请求头 JSON",
            .style = ES_AUTOHSCROLL | ES_PASSWORD},
    };
    xui_win32_form form = {
        .title = adding ? L"新增 MCP 服务器" : L"编辑 MCP 服务器",
        .fields = fields, .field_count = ARRAYSIZE(fields), .accept = L"保存并加载", .cancel = L"取消",
        .alternate = adding ? NULL : L"删除服务器",
    };
    return show_settings_form(lua, &form, L"删除此 MCP 服务器？");
}

int luaopen_codua_native_view(lua_State *lua)
{
    luaL_requiref(lua, "xui", luaopen_xui, 0);
    lua_pop(lua, 1);
    static const luaL_Reg methods[] = {
        {"open", open_layout_window}, {"edit_model", edit_model}, {"edit_mcp", edit_mcp}, {NULL, NULL},
    };
    luaL_newlib(lua, methods);
    return 1;
}
