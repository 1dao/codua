@echo off
setlocal EnableExtensions DisableDelayedExpansion
pushd "%~dp0" || exit /b 1

set "TARGET=%~1"
if not defined TARGET set "TARGET=xnet"
if /i "%TARGET%"=="gui" set "TARGET=xui_dll"
if /i "%TARGET%"=="native_ui" set "TARGET=codua"
if /i "%TARGET%"=="help" goto help
for %%T in (xnet xui_dll xui codua all) do if /i "%TARGET%"=="%%T" goto build
echo Error: Unknown build target "%TARGET%". 1>&2
goto failed

:build
if not exist "core\3rd\libdeflate\libdeflate.h" (
    echo Error: Run git submodule update --init --recursive from the Codua root first. 1>&2
    goto failed
)
if /i not "%TARGET%"=="xnet" if not exist "xui\xui.c" (
    echo Error: Run git submodule update --init --recursive from the Codua root first. 1>&2
    goto failed
)

if /i not "%VSCMD_ARG_TGT_ARCH%"=="x64" (
    call :load_msvc || goto failed
)
if not exist "bin\." mkdir "bin" || goto failed

for %%T in (xnet xui_dll all) do if /i "%TARGET%"=="%%T" (
    call :build_xnet || goto failed
)
if /i not "%TARGET%"=="xnet" (
    call "tools\build-native-ui.bat" "%TARGET%" || goto failed
)
popd
exit /b 0

:load_msvc
set "VSWHERE=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe"
if not exist "%VSWHERE%" set "VSWHERE=%ProgramFiles%\Microsoft Visual Studio\Installer\vswhere.exe"
if not exist "%VSWHERE%" (
    echo Error: Install Visual Studio or Build Tools with Desktop development with C++. 1>&2
    exit /b 1
)
set "VCVARS="
for /f "usebackq delims=" %%V in (`"%VSWHERE%" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -find VC\Auxiliary\Build\vcvarsall.bat`) do set "VCVARS=%%V"
if not defined VCVARS (
    echo Error: Visual Studio x64 C++ tools were not found. 1>&2
    exit /b 1
)
call "%VCVARS%" x64
exit /b %errorlevel%

:build_xnet
setlocal
rem Export Lua for DLLs. Use a different name from the library core cleans up.
set "_CL_=%_CL_% /DLUA_BUILD_AS_DLL /DLUA_CORE="
set "_LINK_=%_LINK_% /IMPLIB:bin\xnet_lua.lib"
pushd "core" || exit /b 1
call build.bat release xnet xproc
set "BUILD_EXIT=%errorlevel%"
popd
if not "%BUILD_EXIT%"=="0" exit /b %BUILD_EXIT%
"core\bin\xnet.exe" "tools/check_native.lua" || exit /b 1
copy /y "core\bin\xnet.exe" "bin\xnet.exe" >nul || exit /b 1
echo Built "%CD%\bin\xnet.exe"
exit /b 0

:help
echo Usage: build.bat [xnet^|gui^|xui_dll^|xui^|codua^|native_ui^|all]
echo Default: xnet
popd
exit /b 0

:failed
popd
exit /b 1
