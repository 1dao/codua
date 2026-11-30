ifeq ($(OS),Windows_NT)
SHELL := cmd.exe
.SHELLFLAGS := /D /C
endif

.PHONY: xnet
xnet:
ifeq ($(OS),Windows_NT)
	call .\build.bat
else
	$(if $(wildcard core/3rd/libdeflate/libdeflate.h),,$(error Run git submodule update --init --recursive first))
	$(MAKE) -C core BUILD_MODE=release WITH_XPROC=1 xnet
	install -d bin
	install -m 755 core/bin/xnet bin/xnet
endif
