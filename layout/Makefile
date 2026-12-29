ifneq ($(filter codua-macos,$(MAKECMDGOALS)),)
# Reuse the runtime sources and flags from core/Makefile with Codua's main.
CODUA_SRC := $(XNET_LUA_SRC) $(XNET_DEBUG_SRC) $(XNET_UTIL_SRC) $(XNET_HTTPS_SRC) $(XNET_CRYPTO_SRC) $(RPMALLOC_SRC) \
	../tools/codua_xui_main.c ../layout/main.c ../layout/theme.c ../layout/appkit.m
CODUA_OBJ := $(addprefix ../build/mac/,$(patsubst ../%,app/%,$(addsuffix .o,$(CODUA_SRC))))
CODUA_FLAGS := $(CFLAGS) $(XNET_CFLAGS) $(XNET_DEFS) -I../xui -I3rd -DCODUA_LAYOUT_UI -DXUI_LUA_STATIC
CODUA_XUI := ../xui/bin/libxui_embed.a

.PHONY: codua-macos
codua-macos: ../bin/codua

../bin/codua: $(CODUA_OBJ) $(TARGET_LIB) $(XNET_LUA_LIB) $(CODUA_XUI)
	$(CC) -o $@.new $^ $(SYS_LDFLAGS) $(XNET_EXTRA_LDFLAGS) -framework AppKit -framework MetalKit \
		-framework Metal -framework CoreText -framework CoreGraphics -framework ImageIO -framework QuartzCore
	mv $@.new $@

../build/mac/app/%.o: ../% ../layout/Makefile $(CONFIG_STAMP)
	@mkdir -p $(@D)
	$(CC) $(CODUA_FLAGS) $(if $(filter %.m,$<),-fobjc-arc) -c $< -o $@

../build/mac/%.o: % ../layout/Makefile $(CONFIG_STAMP)
	@mkdir -p $(@D)
	$(CC) $(CODUA_FLAGS) -c $< -o $@

-include $(CODUA_OBJ:.o=.d)
else
.DEFAULT_GOAL := all

.PHONY: all codua
all: codua

codua:
	$(MAKE) -C .. codua
endif
