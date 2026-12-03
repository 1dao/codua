@echo off
setlocal EnableExtensions DisableDelayedExpansion

if not exist "%~dp0core\3rd\libdeflate\libdeflate.h" (
    echo Error: Run git submodule update --init --recursive from the Codua root first. 1>&2
    exit /b 1
)

if /i "%~1"=="codua" goto build_codua

pushd "%~dp0core" || exit /b 1
rem Export the Lua API used by Windows modules loaded into this runtime.
rem Keep the import library under a separate name from the core build's cleanup.
set "_CL_=%_CL_% /DLUA_BUILD_AS_DLL /DLUA_CORE="
set "_LINK_=%_LINK_% /IMPLIB:bin\xnet_lua.lib"
call build.bat release xnet xproc
set "build_exit=%errorlevel%"
popd
if not "%build_exit%"=="0" exit /b %build_exit%

if not exist "%~dp0bin\." (
    mkdir "%~dp0bin" || exit /b 1
)
copy /Y "%~dp0core\bin\xnet.exe" "%~dp0bin\xnet.exe" >nul || exit /b 1
echo Built "%~dp0bin\xnet.exe"
exit /b 0


:build_codua
where mingw32-make.exe >nul 2>&1
if errorlevel 1 (
    echo Error: mingw32-make.exe must be available on PATH to build Codua. 1>&2
    exit /b 1
)
pushd "%~dp0" || exit /b 1
mingw32-make.exe codua
set "build_exit=%errorlevel%"
popd
if not "%build_exit%"=="0" exit /b %build_exit%
echo Built "%~dp0bin\codua.exe"
exit /b 0
