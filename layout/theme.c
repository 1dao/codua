#include "theme.h"
#include <stdio.h>
#include "json.h"
#include "utils.h"
#ifdef _WIN32
#include "win32.h"
typedef HANDLE palette_lock;
#else
#include <sys/file.h>
#include <unistd.h>
typedef FILE *palette_lock;
#endif

#include <stdlib.h>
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

/* Legacy registry palettes use this order. UINT32_MAX means to use the built-in color. */
static const struct {
    const char *key;
    const wchar_t *label;
    size_t offset;
} palette_fields[] = {
    {"background", L"聊天背景", offsetof(codua_theme, background)},
    {"sidebar", L"侧栏背景", offsetof(codua_theme, sidebar)},
    {"field", L"输入框背景", offsetof(codua_theme, field)},
    {"outline", L"边框", offsetof(codua_theme, widgets.control.outline)},
    {"title", L"标题栏背景", offsetof(codua_theme, title)},
    {"heading", L"主要文字", offsetof(codua_theme, heading)},
    {"send", L"发送按钮", offsetof(codua_theme, send)},
    {"send_text", L"发送按钮文字", offsetof(codua_theme, send_text)},
    {"selected", L"消息气泡与选中背景", offsetof(codua_theme, widgets.tree.selected)},
    {"chat_text", L"聊天与列表文字", offsetof(codua_theme, widgets.tree.text)},
};

typedef struct {
    uint32_t rgb[ARRAYSIZE(palette_fields)];
} codua_palette;

static xui_color palette_color(uint32_t rgb)
{
    return (xui_color){(uint8_t)(rgb >> 16), (uint8_t)(rgb >> 8), (uint8_t)rgb, 255};
}

bool codua_layout_path(xui_path_char *path, size_t capacity)
{
#ifdef _WIN32
    static const wchar_t filename[] = L"codua.layout.json";
    const DWORD len = GetModuleFileNameW(NULL, path, (DWORD)capacity);
    wchar_t *name = len && len < capacity ? wcsrchr(path, L'\\') : NULL;
    if (!name || (size_t)(name + 1 - path) + ARRAYSIZE(filename) > capacity) return false;
    memcpy(name + 1, filename, sizeof(filename));
#else
    static const char filename[] = "bin/codua.layout.json";
    if (capacity < sizeof(filename)) return false;
    memcpy(path, filename, sizeof(filename));
#endif
    return true;
}

static json_doc *read_layout(const xui_path_char *path)
{
    char *text;
    size_t len;
    if (xui_read_file(path, XUI_LAYOUT_MAX_BYTES, &text, &len) != XUI_FILE_OK) return NULL;
    json_doc *document = json_read(text, len, NULL);
    free(text);
    return document;
}

static json_val json_string(const char *text)
{
    return (json_val){.type = JSON_STRING, .as.string = {text, strlen(text)}};
}

/* Only new members need separate storage. Existing members belong to the document. */
static bool set_member(json_val *object, json_val *key, json_val *value, json_member **storage)
{
    json_member *members = object->as.object.members;
    size_t count = object->as.object.count;
    for (size_t i = 0; i < count; ++i) {
        if (json_equals_str(members[i].key, key->as.string.ptr)) {
            members[i].value = value;
            members[i].key->next = value;
            return true;
        }
    }
    *storage = malloc((count + 1) * sizeof(**storage));
    if (!*storage) return false;
    if (count) memcpy(*storage, members, count * sizeof(**storage));
    (*storage)[count] = (json_member){key, value};
    key->next = value;
    object->as.object.members = *storage;
    object->as.object.count = count + 1;
    return true;
}

typedef struct {
    json_val object, keys[ARRAYSIZE(palette_fields)], values[ARRAYSIZE(palette_fields)];
    json_member members[ARRAYSIZE(palette_fields)];
    char colors[ARRAYSIZE(palette_fields)][8];
} palette_json;

static void encode_palette(palette_json *out, const codua_palette *palette)
{
    size_t count = 0;
    for (size_t i = 0; i < ARRAYSIZE(palette_fields); ++i) {
        if (palette->rgb[i] > 0xffffff) continue;
        snprintf(out->colors[count], sizeof(out->colors[count]), "#%06lX", (unsigned long)palette->rgb[i]);
        out->keys[count] = json_string(palette_fields[i].key);
        out->values[count] = json_string(out->colors[count]);
        out->members[count] = (json_member){&out->keys[count], &out->values[count]};
        ++count;
    }
    out->object = (json_val){.type = JSON_OBJECT, .as.object = {out->members, count}};
}

static codua_palette decode_palette(json_val *object)
{
    codua_palette palette;
    for (size_t i = 0; i < ARRAYSIZE(palette_fields); ++i) {
        json_val *value = json_obj_get(object, palette_fields[i].key);
        const char *color = json_get_str(value);
        palette.rgb[i] = UINT32_MAX;
        if (color && json_get_len(value) == 7 && color[0] == '#') {
            uint32_t rgb;
            if (xui_parse_hex(color + 1, 6, &rgb)) palette.rgb[i] = rgb;
        }
    }
    return palette;
}

static bool write_theme_metadata(const xui_path_char *path, json_val *root, const char *name, json_val *value)
{
    if (!json_is_obj(root)) return false;
    json_val empty = {.type = JSON_OBJECT};
    json_val *metadata = json_obj_get(root, "metadata");
    if (metadata && !json_is_obj(metadata)) return false;
    if (!metadata) metadata = &empty;

    json_val metadata_key = json_string("metadata");
    json_val key = json_string(name);
    json_member *root_storage = NULL, *metadata_storage = NULL;
    bool ok = set_member(metadata, &key, value, &metadata_storage) &&
        (metadata != &empty || set_member(root, &metadata_key, metadata, &root_storage));
    size_t len;
    char *text = ok ? json_write_pretty(root, &len) : NULL;
    ok = text && len <= XUI_LAYOUT_MAX_BYTES && xui_write_file_atomic(path, text, len);
    free(text);
    free(metadata_storage);
    free(root_storage);
    return ok;
}

#ifdef _WIN32
static HANDLE lock_palette_file(void)
{
    HANDLE lock = CreateMutexW(NULL, FALSE, L"Local\\Codua.LayoutPalettes");
    if (lock) {
        DWORD status = WaitForSingleObject(lock, 3000);
        if (status == WAIT_OBJECT_0 || status == WAIT_ABANDONED) return lock;
        CloseHandle(lock);
    }
    return NULL;
}

static void unlock_palette_file(HANDLE lock)
{
    if (!lock) return;
    ReleaseMutex(lock);
    CloseHandle(lock);
}

#else
static palette_lock lock_palette_file(void)
{
    FILE *lock = fopen("bin/.codua.layout.lock", "a");
    if (lock && flock(fileno(lock), LOCK_EX | LOCK_NB)) {
        fclose(lock);
        return NULL;
    }
    return lock;
}

static void unlock_palette_file(palette_lock lock)
{
    if (lock) fclose(lock);
}
#endif

typedef struct {
    palette_json values[ARRAYSIZE(themes)];
    json_val keys[ARRAYSIZE(themes)];
    json_member members[ARRAYSIZE(themes)];
    json_val object;
} legacy_palettes;

static void read_legacy_palettes(legacy_palettes *legacy)
{
    size_t count = 0;
#ifdef _WIN32
    for (size_t i = 0; i < ARRAYSIZE(themes); ++i) {
        codua_palette palette;
        DWORD size = sizeof(palette.rgb);
        if (RegGetValueA(HKEY_CURRENT_USER, "Software\\Codua\\Palettes", themes[i].name,
                RRF_RT_REG_BINARY, NULL, palette.rgb, &size) != ERROR_SUCCESS ||
                size != sizeof(palette.rgb)) continue;
        encode_palette(&legacy->values[count], &palette);
        legacy->keys[count] = json_string(themes[i].name);
        legacy->members[count] = (json_member){&legacy->keys[count], &legacy->values[count].object};
        ++count;
    }
#endif
    legacy->object = (json_val){.type = JSON_OBJECT, .as.object = {legacy->members, count}};
}

static bool save_palette(const char *name, const codua_palette *palette)
{
    xui_path_char path[32768];
    if (!codua_layout_path(path, ARRAYSIZE(path))) return false;
    palette_lock lock = lock_palette_file();
    if (!lock) return false;
    json_doc *document = read_layout(path);
    json_val *root = json_doc_get_root(document);
    json_val *palettes = json_obj_get(json_obj_get(root, "metadata"), "codua_palettes");
    legacy_palettes legacy;
    if (!palettes) {
        read_legacy_palettes(&legacy);
        palettes = &legacy.object;
    }
    palette_json encoded;
    encode_palette(&encoded, palette);
    json_val key = json_string(name);
    json_member *storage = NULL;
    bool ok = json_is_obj(root) && json_is_obj(palettes) &&
        set_member(palettes, &key, &encoded.object, &storage) &&
        write_theme_metadata(path, root, "codua_palettes", palettes);
    free(storage);
    json_doc_free(document);
    unlock_palette_file(lock);
    return ok;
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
    xui_path_char path[32768];
    if (!codua_layout_path(path, ARRAYSIZE(path))) return *defaults;
    palette_lock lock = lock_palette_file();
    json_doc *document = read_layout(path);
    json_val *root = json_doc_get_root(document);
    json_val *palettes = json_obj_get(json_obj_get(root, "metadata"), "codua_palettes");
    legacy_palettes legacy;
    if (!palettes && json_is_obj(root)) {
        read_legacy_palettes(&legacy);
        palettes = &legacy.object;
        if (lock && json_obj_size(palettes)) write_theme_metadata(path, root, "codua_palettes", palettes);
    }
    const codua_palette palette = decode_palette(json_obj_get(palettes, defaults->name));
    json_doc_free(document);
    unlock_palette_file(lock);
    return with_palette(defaults, &palette);
}

const codua_theme *codua_theme_preferred(const codua_theme *fallback)
{
    xui_path_char path[32768];
    if (!codua_layout_path(path, ARRAYSIZE(path))) return fallback;
    json_doc *document = read_layout(path);
    json_val *metadata = json_obj_get(json_doc_get_root(document), "metadata");
    json_val *saved = json_obj_get(metadata, "codua_theme");
    const codua_theme *theme = NULL;
    for (size_t i = 0; i < ARRAYSIZE(themes); ++i) {
        if (json_equals_str(saved, themes[i].name)) {
            theme = &themes[i];
            break;
        }
    }
    json_doc_free(document);
    return theme ? theme : fallback;
}

bool codua_theme_save_choice(const codua_theme *theme)
{
    xui_path_char path[32768];
    if (!codua_layout_path(path, ARRAYSIZE(path))) return false;
    palette_lock lock = lock_palette_file();
    if (!lock) return false;
    json_doc *document = read_layout(path);
    json_val name = json_string(theme->name);
    const bool ok = write_theme_metadata(path, json_doc_get_root(document), "codua_theme", &name);
    json_doc_free(document);
    unlock_palette_file(lock);
    return ok;
}

#ifdef _WIN32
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
        if (!save_palette(state->defaults->name, &palette)) {
            if (!show_palette(state, &state->saved)) {
                EndDialog(dialog, -1);
                return false;
            }
            MessageBoxW(dialog, L"无法将配色保存到 codua.layout.json。", L"配色", MB_OK | MB_ICONERROR);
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
    const HWND owner = xui_window_native_handle(window);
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
        theme->widgets.tree.indicator, {theme->sidebar, theme->sidebar, theme->widgets.control.outline}};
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

#else
int codua_palette_dialog(const wchar_t **labels, uint32_t *colors, size_t count);
bool codua_theme_edit(xui_window *window, codua_theme *theme, codua_apply_theme_fn apply,
                      char *error, size_t capacity)
{
    const codua_theme *defaults = codua_theme_find(theme->name);
    const wchar_t *labels[ARRAYSIZE(palette_fields)];
    codua_palette palette;
    for (size_t i = 0; i < ARRAYSIZE(palette_fields); ++i) {
        labels[i] = palette_fields[i].label;
        const xui_color *c = (const xui_color *)((const char *)theme + palette_fields[i].offset);
        palette.rgb[i] = (c->r << 16) | (c->g << 8) | c->b;
    }
    int choice = codua_palette_dialog(labels, palette.rgb, ARRAYSIZE(labels));
    if (!choice) return true;
    if (choice == 2) memset(&palette, 0xff, sizeof(palette));
    codua_theme next = with_palette(defaults, &palette);
    if (!apply(window, &next, error, capacity)) return false;
    *theme = next;
    if (save_palette(theme->name, &palette)) return true;
    snprintf(error, capacity, "无法保存自定义配色。");
    return false;
}
#endif
