/* MSVC requires the DLL export to be present on the first Lua entry declaration. */
typedef struct lua_State lua_State;
__declspec(dllexport) int luaopen_xui(lua_State *lua);
#include "../xui/xlua/lua_xui.c"
