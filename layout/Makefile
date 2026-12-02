CC := gcc
WINDRES ?= windres
.DEFAULT_GOAL := all
.DELETE_ON_ERROR:
SHELL := cmd.exe
.SHELLFLAGS := /D /C

XUI := ../xui/bin/codua_mingw/libxui_window.a
APP := ../bin/codua_native_ui.exe
RESOURCE := ../bin/codua_native_ui.res.o
LIBS := -ld3d11 -ldxgi -ld2d1 -ldwrite -luser32 -lshell32 -lgdi32 -lcomctl32 -ldwmapi -lole32 -luuid

.PHONY: all
all: $(APP)

$(APP): main.c theme.c theme.h ../xui/xui.h ../xui/layout.h ../xui/ui.h $(RESOURCE) $(XUI) Makefile
	$(CC) $(CPPFLAGS) $(CFLAGS) -std=c11 -O2 -Wall -Wextra -I../xui $(LDFLAGS) -static -o $@ main.c theme.c $(RESOURCE) $(XUI) $(LIBS)

$(RESOURCE): ../tools/codua_xui.rc ../tools/codua_xui.xml | ../bin
	$(WINDRES) --include-dir ../tools --input $< --output $@ --output-format coff

../bin:
	if not exist "..\bin" mkdir "..\bin"
