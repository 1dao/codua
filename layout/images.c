#include "images.h"
#include "image_win32.h"
#include "3rd/minilua.h"
#include "xlua/lua_xui.h"

static xui_window *bound_window(lua_State *lua)
{
    xui_window **window = lua_touserdata(lua, lua_upvalueindex(1));
    return *window;
}

bool codua_attach_image_paste(xui_window *window)
{
    return xui_window_win32_enable_image_paste(window, xui_window_find(window, "editor"));
}

int codua_take_image_paste(lua_State *lua)
{
    xui_window *window = bound_window(lua);
    const int results = _xui_lua_take_image_paste(lua, window, xui_window_find(window, "editor"));
    if (results == 2) {
        lua_pop(lua, 1);
        lua_pushliteral(lua, "无法读取剪贴板图片。");
    }
    return results;
}

int codua_image_texture(lua_State *lua)
{
    const int results = _xui_lua_image_texture(lua, lua_upvalueindex(1), 1);
    if (results == 3) return results;
    lua_pop(lua, results);
    return 0;
}

int codua_read_dropped_image(lua_State *lua)
{
    return _xui_lua_read_image_file(lua);
}
