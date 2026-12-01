#include "xpoll.h"
#include "3rd/minilua.h"

int luaopen_xui_native_chat(lua_State *lua);

static void open_codua_libraries(lua_State *lua)
{
    luaL_openlibs(lua);
    luaL_getsubtable(lua, LUA_REGISTRYINDEX, LUA_PRELOAD_TABLE);
    lua_pushcfunction(lua, luaopen_xui_native_chat);
    lua_setfield(lua, -2, "xui_native_chat");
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
    if (argc > 1 && strcmp(argv[1], "--script") == 0) {
        if (argc < 3) {
            fputs("Usage: codua_xui --script <main.lua> [KEY=value ...]\n", stderr);
            return 2;
        }
        argv[1] = argv[0];
        return run_xnet(argc - 1, argv + 1);
    }

    if (argc > 1 && strcmp(argv[1], "--lua-ui") == 0) {
        fputs("Run bin/xnet.exe scripts/xagent/xui.lua to load the Lua UI.\n", stderr);
        return 2;
    }

    char entry[] = "scripts/xagent/xui.lua";
    char **args = calloc((size_t)argc + 2, sizeof(*args));
    if (!args) return 1;
    int count = 0;
    args[count++] = argv[0];
    args[count++] = entry;
    for (int i = 1; i < argc; ++i) args[count++] = argv[i];
    const int result = run_xnet(count, args);
    free(args);
    return result;
}
