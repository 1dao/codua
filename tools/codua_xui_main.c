#include "xpoll.h"
#include "3rd/minilua.h"
#include "../xui/xlua/lua_xui_markdown.h"

#ifdef CODUA_LAYOUT_UI
#ifdef _WIN32
#include "win32.h"
#else
#include <mach-o/dyld.h>
#include <unistd.h>
#endif
int luaopen_codua_native_view(lua_State *lua);
int codua_layout_preview(int argc, char **argv);
#else
int luaopen_xui_native_chat(lua_State *lua);
#endif

static void open_codua_libraries(lua_State *lua)
{
    luaL_openlibs(lua);
    luaL_getsubtable(lua, LUA_REGISTRYINDEX, LUA_PRELOAD_TABLE);
    lua_pushcfunction(lua, xui_lua_open_markdown);
    lua_setfield(lua, -2, "xui_markdown");
#ifdef CODUA_LAYOUT_UI
    lua_pushcfunction(lua, luaopen_codua_native_view);
    lua_setfield(lua, -2, "codua_native_view");
#else
    lua_pushcfunction(lua, luaopen_xui_native_chat);
    lua_setfield(lua, -2, "xui_native_chat");
#endif
    lua_pop(lua, 1);
}

/* Use xnet's main-thread lifecycle and preload xui in that state only. */
#undef luaL_openlibs
#define luaL_openlibs(lua) open_codua_libraries(lua)
#define main run_xnet
#include "xlua/xnet_main.c"
#undef main
#undef luaL_openlibs
#undef calloc
#undef free

int main(int argc, char **argv)
{
#ifdef __APPLE__
    char executable[PATH_MAX], resolved[PATH_MAX];
    uint32_t length = sizeof(executable);
    if (_NSGetExecutablePath(executable, &length) || !realpath(executable, resolved)) return 1;
    char *slash = strrchr(resolved, '/');
    if (!slash) return 1;
    *slash = 0;
    if (chdir(resolved) || chdir("..")) return 1;
#endif
    if (argc > 1 && strcmp(argv[1], "--script") == 0) {
        if (argc < 3) {
            fprintf(stderr, "Usage: %s --script <main.lua> [KEY=value ...]\n", argv[0]);
            return 2;
        }
        argv[1] = argv[0];
        return run_xnet(argc - 1, argv + 1);
    }

    if (argc > 1 && strcmp(argv[1], "--lua-ui") == 0) {
        fputs("Run bin/xnet.exe scripts/xagent/xui.lua to load the Lua UI.\n", stderr);
        return 2;
    }

#ifdef CODUA_LAYOUT_UI
    char theme[24] = {0};
    for (int i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--self-test") == 0) {
#ifdef _WIN32
            xui_win32_enable_thread_message_pump();
#endif
            return codua_layout_preview(argc, argv);
        }
        if (strncmp(argv[i], "--theme=", 8) == 0) {
            const char *name = argv[i] + 8;
            if (strcmp(name, "classic") && strcmp(name, "light") && strcmp(name, "dark")) {
                fputs("Unknown Codua theme (expected classic, light or dark)\n", stderr);
                return 2;
            }
            snprintf(theme, sizeof(theme), "XUI_THEME=%s", name);
        }
    }
#endif
    char entry[] = "scripts/xagent/xui.lua";
    char **args = calloc((size_t)argc + 2, sizeof(*args));
    if (!args) return 1;
    int count = 0;
    args[count++] = argv[0];
    args[count++] = entry;
    for (int i = 1; i < argc; ++i) {
#ifdef CODUA_LAYOUT_UI
        if (strncmp(argv[i], "--theme=", 8) == 0) continue;
#endif
        args[count++] = argv[i];
    }
#ifdef CODUA_LAYOUT_UI
    if (*theme) args[count++] = theme;
#ifdef _WIN32
    xui_win32_enable_thread_message_pump();
#endif
#endif
    const int result = run_xnet(count, args);
    free(args);
    return result;
}
