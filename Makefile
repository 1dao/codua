ifeq ($(OS),Windows_NT)
.DEFAULT_GOAL := xui_dll
SHELL := cmd.exe
.SHELLFLAGS := /D /C
endif

.PHONY: xnet gui
xnet:
ifeq ($(OS),Windows_NT)
	call .\build.bat
else
	$(if $(wildcard core/3rd/libdeflate/libdeflate.h),,$(error Run git submodule update --init --recursive first))
	$(MAKE) -C core BUILD_MODE=release WITH_XPROC=1 xnet
	install -d bin
	install -m 755 core/bin/xnet bin/xnet
endif

gui: xnet

ifeq ($(OS),Windows_NT)
.PHONY: xui xui_dll codua native_ui
xui_dll: xnet
	$(if $(wildcard xui/Makefile),,$(error Run git submodule update --init --recursive first))
	$(MAKE) -C xui CC=gcc BUILD_MODE=release OBJ_DIR=obj/codua_dll BIN_DIR=bin/codua_dll XNET_ROOT=../core LUA_IMPORT_LIB=../core/bin/xnet_lua.lib lua
	copy /Y "xui\bin\codua_dll\lua\xui.dll" "tools\xui.dll" >nul

xui:
	$(if $(wildcard core/3rd/libdeflate/libdeflate.h),,$(error Run git submodule update --init --recursive first))
	$(if $(wildcard xui/Makefile),,$(error Run git submodule update --init --recursive first))
	$(MAKE) -C xui CC=gcc BUILD_MODE=release OBJ_DIR=obj/codua_mingw BIN_DIR=bin/codua_mingw XNET_ROOT=../core embed
	$(MAKE) -C core -f Makefile -f ../tools/codua_xui.mk SHELL=sh.exe "RM=rm -rf" "MV=mv -f" CC=gcc BUILD_MODE=release LUA_BACKEND=minilua WITH_XPROC=1 OBJ_DIR=obj/codua_xui BIN_DIR=bin/codua_xui TARGET_LIB=obj/codua_xui/libxnet.a codua_xui

native_ui: codua

codua:
	$(if $(wildcard core/3rd/libdeflate/libdeflate.h),,$(error Run git submodule update --init --recursive first))
	$(if $(wildcard xui/Makefile),,$(error Run git submodule update --init --recursive first))
	$(MAKE) -C xui CC=gcc BUILD_MODE=release OBJ_DIR=obj/codua_mingw BIN_DIR=bin/codua_mingw window
	$(MAKE) -C core -f Makefile -f ../tools/codua_xui.mk SHELL=sh.exe "RM=rm -rf" "MV=mv -f" CC=gcc BUILD_MODE=release LUA_BACKEND=minilua WITH_XPROC=1 OBJ_DIR=obj/codua_xui BIN_DIR=bin/codua_xui TARGET_LIB=obj/codua_xui/libxnet.a codua
endif
