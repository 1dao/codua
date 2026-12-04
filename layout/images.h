#ifndef CODUA_IMAGES_H
#define CODUA_IMAGES_H

#include "xui.h"

typedef struct lua_State lua_State;

bool codua_attach_image_paste(xui_window *window);
int codua_take_image_paste(lua_State *lua);
int codua_image_texture(lua_State *lua);
int codua_read_dropped_image(lua_State *lua);

#endif
