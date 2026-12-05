#include "theme.h"
#include "utils.h"
#include "win32.h"

#include <stdio.h>
#include <string.h>
#include <wchar.h>

static const codua_theme themes[] = {
    {
        .name = "classic",
        .background = {253, 253, 253, 255},
        .sidebar = {248, 246, 246, 255},
        .heading = {32, 52, 55, 255},
        .field = {253, 253, 253, 255},
        .image_viewer = {32, 33, 36, 255},
        .title = {228, 234, 233, 255}, .tab_rule = {224, 228, 228, 255},
        .mode_badge = {231, 233, 233, 255}, .secondary = {96, 113, 115, 255},
        .send = {32, 52, 55, 255}, .send_text = {253, 253, 253, 255},
        .widgets = {
            .button = {{214, 223, 222, 255}, {231, 233, 233, 255}, {224, 228, 228, 255}, {32, 52, 55, 255}, 14},
            .tree = {{0}, {239, 240, 240, 255}, {233, 232, 232, 255}, {71, 72, 74, 255}, {120, 135, 135, 255}, 31, 16, 14, {0}},
            .control = {.outline = {208, 216, 215, 255}},
        },
    },
    {
        .name = "light",
        .background = {236, 241, 248, 255},
        .sidebar = {249, 251, 254, 255},
        .heading = {22, 35, 55, 255},
        .field = {255, 255, 255, 255},
        .image_viewer = {32, 33, 36, 255},
        .title = {220, 230, 243, 255}, .tab_rule = {207, 220, 236, 255},
        .mode_badge = {229, 238, 250, 255}, .secondary = {65, 86, 113, 255},
        .send = {40, 90, 177, 255}, .send_text = {255, 255, 255, 255},
        .widgets = {
            .button = {{203, 217, 235, 255}, {229, 238, 250, 255}, {207, 220, 236, 255}, {22, 35, 55, 255}, 14},
            .tree = {{0}, {229, 238, 250, 255}, {201, 221, 248, 255}, {30, 45, 68, 255}, {75, 105, 147, 255}, 31, 16, 14, {0}},
            .control = {.outline = {151, 168, 189, 255}},
        },
    },
    {
        .name = "dark",
        .background = {46, 36, 41, 255},
        .sidebar = {54, 44, 50, 255},
        .heading = {244, 237, 239, 255},
        .field = {63, 52, 60, 255},
        .image_viewer = {35, 28, 33, 255},
        .title = {51, 41, 47, 255}, .tab_rule = {78, 62, 72, 255},
        .mode_badge = {79, 64, 74, 255}, .secondary = {201, 184, 194, 255},
        .send = {128, 95, 121, 255}, .send_text = {250, 243, 248, 255},
        .widgets = {
            .button = {{68, 55, 64, 255}, {79, 64, 74, 255}, {94, 74, 88, 255}, {244, 237, 239, 255}, 14},
            .tree = {{0}, {67, 54, 62, 255}, {86, 65, 81, 255}, {232, 220, 228, 255}, {177, 150, 168, 255}, 31, 16, 14, {0}},
            .control = {.outline = {104, 82, 96, 255}},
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

static const char palette_key[] = "Software\\Codua\\Palettes";

/* Keep this order for saved palettes. UINT32_MAX means to use the built-in color. */
static const struct {
    const wchar_t *label;
    size_t offset;
} palette_fields[] = {
    {L"聊天背景", offsetof(codua_theme, background)},
    {L"侧栏背景", offsetof(codua_theme, sidebar)},
    {L"输入框背景", offsetof(codua_theme, field)},
    {L"边框", offsetof(codua_theme, widgets.control.outline)},
    {L"标题栏背景", offsetof(codua_theme, title)},
    {L"主要文字", offsetof(codua_theme, heading)},
    {L"发送按钮", offsetof(codua_theme, send)},
    {L"发送按钮文字", offsetof(codua_theme, send_text)},
    {L"消息气泡与选中背景", offsetof(codua_theme, widgets.tree.selected)},
    {L"聊天与列表文字", offsetof(codua_theme, widgets.tree.text)},
};

typedef struct {
    uint32_t rgb[ARRAYSIZE(palette_fields)];
} codua_palette;

static xui_color palette_color(uint32_t rgb)
{
    return (xui_color){(uint8_t)(rgb >> 16), (uint8_t)(rgb >> 8), (uint8_t)rgb, 255};
}

static codua_palette load_palette(const char *name)
{
    codua_palette palette;
    DWORD size = sizeof(palette.rgb);
    if (RegGetValueA(HKEY_CURRENT_USER, palette_key, name, RRF_RT_REG_BINARY, NULL,
            palette.rgb, &size) != ERROR_SUCCESS || size != sizeof(palette.rgb)) {
        for (size_t i = 0; i < ARRAYSIZE(palette_fields); ++i) palette.rgb[i] = UINT32_MAX;
    }
    return palette;
}

static codua_theme with_palette(const codua_theme *defaults, const codua_palette *palette)
{
    codua_theme theme = *defaults;
    for (size_t i = 0; i < ARRAYSIZE(palette_fields); ++i) {
        const uint32_t rgb = palette->rgb[i];
        if (rgb > 0xffffff) continue;
        const xui_color color = palette_color(rgb);
        memcpy((char *)&theme + palette_fields[i].offset, &color, sizeof(color));
    }
    theme.widgets.button.text = theme.heading;
    return theme;
}

codua_theme codua_theme_load(const codua_theme *defaults)
{
    const codua_palette palette = load_palette(defaults->name);
    return with_palette(defaults, &palette);
}

typedef struct {
    xui_window *window;
    const codua_theme *defaults;
    codua_apply_theme_fn apply;
    char *error;
    size_t capacity;
    xui_color selection;
    codua_palette saved, selected, default_colors;
    xui_win32_form_field fields[ARRAYSIZE(palette_fields)];
    xui_color swatches[ARRAYSIZE(palette_fields)];
} palette_dialog;

static bool read_color(HWND edit, uint32_t *rgb)
{
    wchar_t value[9];
    const int length = GetWindowTextW(edit, value, ARRAYSIZE(value));
    *rgb = UINT32_MAX;
    if (!length) return true;
    if (length != 7 || value[0] != L'#') return false;
    char digits[6];
    for (size_t i = 0; i < sizeof(digits); ++i) {
        if (value[i + 1] > 127) return false;
        digits[i] = (char)value[i + 1];
    }
    return xui_parse_hex(digits, sizeof(digits), rgb);
}

static bool show_palette(palette_dialog *state, const codua_palette *palette)
{
    codua_theme theme = with_palette(state->defaults, palette);
    theme.widgets.tree.text_selection = state->selection;
    return state->apply(state->window, &theme, state->error, state->capacity);
}

static bool preview_palette(void *context, HWND dialog, bool saving)
{
    palette_dialog *state = context;
    codua_palette palette;
    for (size_t i = 0; i < ARRAYSIZE(palette_fields); ++i) {
        const HWND edit = state->fields[i].control;
        uint32_t rgb;
        if (!read_color(edit, &rgb)) {
            MessageBoxW(dialog, L"请输入 #RRGGBB 格式的颜色，或留空使用默认值。", L"配色",
                MB_OK | MB_ICONWARNING);
            SetFocus(edit);
            SendMessageW(edit, EM_SETSEL, 0, -1);
            return false;
        }
        palette.rgb[i] = rgb == state->default_colors.rgb[i] ? UINT32_MAX : rgb;
    }
    for (size_t i = 0; i < ARRAYSIZE(palette_fields); ++i) {
        const uint32_t rgb = palette.rgb[i] == UINT32_MAX ? state->default_colors.rgb[i] : palette.rgb[i];
        state->swatches[i] = palette_color(rgb);
        InvalidateRect(state->fields[i].swatch_control, NULL, FALSE);
    }
    if (saving && memcmp(palette.rgb, state->saved.rgb, sizeof(palette.rgb)) != 0) {
        if (!show_palette(state, &palette)) {
            show_palette(state, &state->saved);
            EndDialog(dialog, -1);
            return false;
        }
        if (RegSetKeyValueA(HKEY_CURRENT_USER, palette_key, state->defaults->name, REG_BINARY,
                palette.rgb, sizeof(palette.rgb)) != ERROR_SUCCESS) {
            if (!show_palette(state, &state->saved)) {
                EndDialog(dialog, -1);
                return false;
            }
            MessageBoxW(dialog, L"无法保存个人配色。", L"配色", MB_OK | MB_ICONERROR);
            return false;
        }
    }
    state->selected = palette;
    return true;
}

static void palette_accessory(void *context, WORD button)
{
    palette_dialog *state = context;
    if (button == IDRETRY) {
        for (size_t i = 0; i < ARRAYSIZE(palette_fields); ++i) {
            wchar_t value[8];
            swprintf(value, ARRAYSIZE(value), L"#%06lX", (unsigned long)state->default_colors.rgb[i]);
            SetWindowTextW(state->fields[i].control, value);
        }
    }
    preview_palette(state, GetParent(state->fields[0].control), false);
}

bool codua_theme_edit(xui_window *window, codua_theme *theme, codua_apply_theme_fn apply,
                      char *error, size_t capacity)
{
    const codua_theme *defaults = codua_theme_find(theme->name);
    const HWND owner = GetParent(xui_window_win32_edit(window, xui_window_find(window, "editor")));
    xui_theme current;
    if (!defaults || !owner || !xui_window_get_theme(window, &current)) return false;
    palette_dialog state = {.window = window, .defaults = defaults, .apply = apply,
        .error = error, .capacity = capacity, .selection = current.tree.text_selection};
    wchar_t initial[ARRAYSIZE(palette_fields)][8];
    for (size_t i = 0; i < ARRAYSIZE(palette_fields); ++i) {
        xui_color base, effective;
        memcpy(&base, (const char *)defaults + palette_fields[i].offset, sizeof(base));
        memcpy(&effective, (const char *)theme + palette_fields[i].offset, sizeof(effective));
        const uint32_t rgb = ((uint32_t)base.r << 16) | ((uint32_t)base.g << 8) | base.b;
        const uint32_t value = ((uint32_t)effective.r << 16) | ((uint32_t)effective.g << 8) | effective.b;
        state.default_colors.rgb[i] = rgb;
        state.saved.rgb[i] = value == rgb ? UINT32_MAX : value;
        state.swatches[i] = effective;
        swprintf(initial[i], ARRAYSIZE(initial[i]), L"#%06lX", (unsigned long)value);
        state.fields[i] = (xui_win32_form_field){.label = palette_fields[i].label,
            .value = initial[i], .style = ES_AUTOHSCROLL, .height = 27, .swatch = &state.swatches[i]};
    }
    const xui_win32_form_style style = {theme->sidebar, theme->heading, theme->heading,
        theme->widgets.control.outline, theme->widgets.tree.hover, theme->widgets.tree.selected,
        theme->widgets.tree.indicator, {theme->field, theme->field, theme->widgets.control.outline}};
    const xui_win32_form form = {.title = L"编辑当前配色（留空使用默认）", .fields = state.fields,
        .field_count = ARRAYSIZE(palette_fields), .accept = L"保存", .cancel = L"取消",
        .alternate = L"恢复默认配色", .apply = L"预览（回车）", .context = &state,
        .preview = preview_palette, .accessory = palette_accessory, .preview_on_enter = true};
    const INT_PTR result = xui_win32_form_show(owner, &form, &style);
    if (result == IDOK) {
        *theme = with_palette(defaults, &state.selected);
        return true;
    }
    return result == IDCANCEL;
}
