ifeq ($(OS),Windows_NT)
.DEFAULT_GOAL := xui_dll
SHELL := cmd.exe
.SHELLFLAGS := /D /C

.PHONY: all xnet gui xui xui_dll codua native_ui
all xnet gui xui xui_dll codua native_ui:
	call .\build.bat $@
else
.PHONY: xnet gui
xnet:
	$(if $(wildcard core/3rd/libdeflate/libdeflate.h),,$(error Run git submodule update --init --recursive first))
	$(MAKE) -C core BUILD_MODE=release WITH_XPROC=1 xnet
	install -d bin
	install -m 755 core/bin/xnet bin/xnet

gui: xnet
ifeq ($(shell uname -s),Darwin)
	$(MAKE) -C xui XNET_ROOT=../core lua
	install -m 755 xui/bin/lua/xui.so tools/xui.so

.DEFAULT_GOAL := codua
.PHONY: codua
codua:
	$(if $(wildcard core/3rd/libdeflate/libdeflate.h),,$(error Run git submodule update --init --recursive first))
	$(MAKE) -C xui BUILD_MODE=release XNET_ROOT=../core embed
	install -d bin
	$(MAKE) -C core -f Makefile -f ../layout/Makefile BUILD_MODE=release WITH_XPROC=1 codua-macos
	test -f bin/codua.layout.json || cp layout/codua.layout.json bin/codua.layout.json
endif
endif
