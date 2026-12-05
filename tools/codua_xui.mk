# Included after the pinned core Makefile and evaluated from the core directory.
CODUA_XUI := ../bin/codua_xui.exe
CODUA_XUI_BUILD := $(BIN_DIR)/codua_xui_build.exe
CODUA_XUI_RESOURCE := $(BIN_DIR)/codua_xui.res.o
XUI_LIB_DIR := ../xui/bin/codua_mingw
XUI_LIBS := $(addprefix $(XUI_LIB_DIR)/libxui,_embed.a _win32.a _d3d11.a _layout.a .a)
XUI_SYSTEM_LIBS := -ld3d11 -ldxgi -ld2d1 -ldwrite -luser32 -lshell32 -lgdi32 \
    -lcomctl32 -lole32 -luuid -ldwmapi -ladvapi32 -lwinhttp
CODUA_RUNNER := ../tools/codua_xui_main.c
CODUA_RUNTIME_SOURCES := $(XNET_LUA_SRC) $(XNET_DEBUG_SRC) $(XNET_UTIL_SRC) $(XNET_HTTPS_SRC) $(XNET_CRYPTO_SRC) $(RPMALLOC_SRC)
CODUA_LAYOUT_APP := ../bin/codua.exe
CODUA_LAYOUT_BUILD := $(BIN_DIR)/codua_build.exe
CODUA_LAYOUT_SOURCES := ../layout/main.c ../layout/theme.c ../layout/images.c ../xui/xlua/lua_xui.c ../xui/xlua/lua_xui_markdown.c
CODUA_WINDOW_LIB := $(XUI_LIB_DIR)/libxui_window.a

.PHONY: codua_xui codua
codua_xui: $(CODUA_XUI) ../bin/chat.layout.json
codua: $(CODUA_LAYOUT_APP) ../bin/codua.layout.json

$(CODUA_XUI): $(CODUA_RUNNER) xlua/xnet_main.c 3rd/minilua.h $(CODUA_RUNTIME_SOURCES) $(TARGET_LIB) $(CONFIG_STAMP) \
    $(XUI_LIBS) $(CODUA_XUI_RESOURCE) ../tools/codua_xui.mk | ../bin
	$(CC) $(filter-out -MMD -MP,$(CFLAGS)) $(XNET_CFLAGS) $(XNET_DEFS) -static -o $(CODUA_XUI_BUILD) \
	    $(CODUA_RUNNER) $(CODUA_RUNTIME_SOURCES) $(TARGET_LIB) $(CODUA_XUI_RESOURCE) \
	    $(XUI_LIBS) $(SYS_LDFLAGS) $(XUI_SYSTEM_LIBS)
	$(MV) $(CODUA_XUI_BUILD) $@

$(CODUA_LAYOUT_APP): $(CODUA_RUNNER) xlua/xnet_main.c 3rd/minilua.h $(CODUA_RUNTIME_SOURCES) $(TARGET_LIB) $(CONFIG_STAMP) \
    $(CODUA_LAYOUT_SOURCES) ../layout/theme.h ../layout/images.h ../tools/codua_resources.h ../xui/xlua/lua_xui.h $(CODUA_WINDOW_LIB) $(CODUA_XUI_RESOURCE) ../tools/codua_xui.mk | ../bin
	$(CC) $(filter-out -MMD -MP,$(CFLAGS)) $(XNET_CFLAGS) $(XNET_DEFS) -DCODUA_LAYOUT_UI -DXUI_LUA_STATIC \
	    -I3rd -I../xui -static -o $(CODUA_LAYOUT_BUILD) $(CODUA_RUNNER) $(CODUA_LAYOUT_SOURCES) \
	    $(CODUA_RUNTIME_SOURCES) $(TARGET_LIB) $(CODUA_XUI_RESOURCE) $(CODUA_WINDOW_LIB) $(SYS_LDFLAGS) $(XUI_SYSTEM_LIBS) -lwindowscodecs
	$(MV) $(CODUA_LAYOUT_BUILD) $@

../bin/codua.layout.json: ../layout/codua.layout.json | ../bin
	cp $< $@

$(CODUA_XUI_RESOURCE): ../tools/codua_xui.rc ../tools/codua_xui.xml ../tools/codua_resources.h ../tools/codua.ico | $(BIN_DIR)
	$(WINDRES) --include-dir ../tools --input $< --output $@ --output-format coff

../bin/chat.layout.json: $(XUI_LIB_DIR)/chat.layout.json | ../bin
	cp $< $@

../bin:
	$(MKDIR) $@
