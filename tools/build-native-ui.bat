@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "TARGET=%~1"
set "OBJ=tmp\build-msvc"
set "CFLAGS=/nologo /TC /W3 /O2 /MD /DNDEBUG /utf-8 /std:c11 /experimental:c11atomics /DWIN32_LEAN_AND_MEAN /DWINVER=0x0A00 /D_WIN32_WINNT=0x0A00 /D_CRT_SECURE_NO_WARNINGS"
set "XUI_LIBS=d3d11.lib dxgi.lib d2d1.lib dwrite.lib user32.lib shell32.lib gdi32.lib comctl32.lib ole32.lib uuid.lib dwmapi.lib advapi32.lib winhttp.lib"

if not exist "%OBJ%\." mkdir "%OBJ%" || exit /b 1
call :build_xui || exit /b 1
for %%T in (xui_dll all) do if /i "%TARGET%"=="%%T" (
    call :build_dll || exit /b 1
)
if /i "%TARGET%"=="xui_dll" exit /b 0

call :build_runtime || exit /b 1
rc /nologo /i tools /fo "%OBJ%\codua.res" tools\codua_xui.rc || exit /b 1
for %%T in (codua all) do if /i "%TARGET%"=="%%T" (
    call :build_codua || exit /b 1
)
for %%T in (xui all) do if /i "%TARGET%"=="%%T" (
    call :build_chat || exit /b 1
)
exit /b 0

:build_dll
cl %CFLAGS% /Icore\3rd /Ixui /c tools\codua_lua_xui.c /Fo"%OBJ%\lua_xui_dll.obj" || exit /b 1
cl %CFLAGS% /Icore\3rd /c xui\xlua\lua_xui_markdown.c /Fo"%OBJ%\lua_xui_markdown_dll.obj" || exit /b 1
rc /nologo /d XUI_MANIFEST_ID=2 /i xui\examples /fo "%OBJ%\xui_dll.res" xui\examples\win32_manifest.rc || exit /b 1
link /nologo /DLL /MANIFEST:NO /OUT:"%OBJ%\xui.dll" "%OBJ%\lua_xui_dll.obj" "%OBJ%\lua_xui_markdown_dll.obj" "%OBJ%\xui_dll.res" "%XUI_LIB%" core\bin\xnet_lua.lib %XUI_LIBS% windowscodecs.lib || exit /b 1
copy /y "%OBJ%\xui.dll" "tools\xui.dll" >nul || exit /b 1
echo Built "%CD%\tools\xui.dll"
exit /b 0

:build_xui
set "XUI_OBJ=%OBJ%\xui"
set "XUI_LIB=%XUI_OBJ%\xui_window.lib"
call :prepare_objects "%XUI_OBJ%" || exit /b 1
cl %CFLAGS% /Ixui /MP /c /Fo"%XUI_OBJ%\\" ^
    xui\ui.c xui\ui_tree.c xui\utils.c xui\markdown.c xui\layout.c xui\json.c ^
    xui\win32_input.c xui\win32.c xui\d3d11_renderer.c xui\d3d11_sdk.c ^
    xui\xui.c xui\xui_host_win32.c xui\image_win32.c || exit /b 1
lib /nologo /OUT:"%XUI_LIB%" "%XUI_OBJ%\*.obj" || exit /b 1
exit /b 0

:build_runtime
rem Mirror core/build.bat release xnet xproc, except the entry point.
rem codua_xui_main.c includes xnet_main.c and preloads the selected UI module.
set "XNET_FLAGS=/DLUA_EMBEDDED /DXNET_WITH_HTTP=1 /DXNET_WITH_HTTPS=1 /DXNET_WITH_UDP=0 /DXNET_WITH_XDEBUG=0 /DXNET_WITH_XPROC=1 /DENABLE_OVERRIDE=0 /DXMACRO_USE_RPMALLOC=1"
set "XNET_INCS=/Icore /Icore\3rd /Icore\3rd\libdeflate /Icore\3rd\mbedtls3\include"
set "XNET_WARNINGS=/wd4005 /wd4100 /wd4206 /wd4244 /wd4267 /wd4334 /wd4706 /wd4996"
set "XNET_LIBS=ws2_32.lib bcrypt.lib advapi32.lib"
set "RUNTIME_OBJ=%OBJ%\runtime"
call :prepare_objects "%RUNTIME_OBJ%" || exit /b 1
call :prepare_objects "%RUNTIME_OBJ%\mbedtls" || exit /b 1
call :prepare_objects "%RUNTIME_OBJ%\libdeflate" || exit /b 1

cl %CFLAGS% %XNET_WARNINGS% %XNET_FLAGS% %XNET_INCS% /MP /c /Fo"%RUNTIME_OBJ%\\" ^
    core\xthread.c core\xpoll.c core\xsock.c core\xchannel.c core\xargs.c core\xtimer.c ^
    core\xdaemon.c core\xlog.c core\xshared.c core\xrecord.c core\xproc.c core\xframe_aead.c ^
    core\3rd\rpmalloc\rpmalloc.c core\3rd\yyjson.c ^
    core\xlua\lua_xthread.c core\xlua\lua_xnet.c core\xlua\lua_xnet_tls.c core\xlua\lua_cmsgpack.c ^
    core\xlua\lua_xutils.c core\xlua\lua_xtimer.c core\xlua\lua_xcompress.c core\xlua\lua_xshared.c ^
    core\xlua\lua_xrecord.c core\xlua\lua_xscan.c core\xlua\lua_xwatch.c core\xlua\lua_xproc.c || exit /b 1
cl %CFLAGS% %XNET_WARNINGS% %XNET_FLAGS% %XNET_INCS% /MP /c core\3rd\mbedtls3\library\*.c /Fo"%RUNTIME_OBJ%\mbedtls\\" || exit /b 1
cl %CFLAGS% %XNET_WARNINGS% %XNET_FLAGS% %XNET_INCS% /MP /c core\3rd\libdeflate\lib\*.c core\3rd\libdeflate\lib\x86\cpu_features.c /Fo"%RUNTIME_OBJ%\libdeflate\\" || exit /b 1
exit /b 0

:build_codua
set "APP_OBJ=%OBJ%\codua"
call :prepare_objects "%APP_OBJ%" || exit /b 1
cl %CFLAGS% %XNET_WARNINGS% %XNET_FLAGS% %XNET_INCS% /Ixui /DCODUA_LAYOUT_UI /DXUI_LUA_STATIC /c /Fo"%APP_OBJ%\\" ^
    tools\codua_xui_main.c layout\main.c layout\theme.c layout\images.c tools\codua_lua_xui.c xui\xlua\lua_xui_markdown.c || exit /b 1
link /nologo /MANIFEST:NO /OUT:"%OBJ%\codua.exe" "%APP_OBJ%\*.obj" ^
    "%RUNTIME_OBJ%\*.obj" "%RUNTIME_OBJ%\mbedtls\*.obj" "%RUNTIME_OBJ%\libdeflate\*.obj" ^
    "%OBJ%\codua.res" "%XUI_LIB%" %XNET_LIBS% %XUI_LIBS% windowscodecs.lib || exit /b 1
"%OBJ%\codua.exe" --script tools/check_native.lua || exit /b 1
copy /y "%OBJ%\codua.exe" "bin\codua.exe" >nul || exit /b 1
xcopy /d /y "layout\codua.layout.json" "bin\" >nul || exit /b 1
echo Built "%CD%\bin\codua.exe"
exit /b 0

:build_chat
set "APP_OBJ=%OBJ%\chat"
call :prepare_objects "%APP_OBJ%" || exit /b 1
cl %CFLAGS% %XNET_WARNINGS% %XNET_FLAGS% %XNET_INCS% /DXUI_LUA_STATIC /c tools\codua_xui_main.c /Fo"%APP_OBJ%\codua_xui_main.obj" || exit /b 1
cl %CFLAGS% /Ixui /Icore\3rd /DXUI_LUA_STATIC /c /Fo"%APP_OBJ%\\" ^
    xui\xlua\lua_xui_markdown.c xui\examples\lua_chat.c xui\examples\win32_tests.c xui\examples\win32_host.c ^
    xui\examples\win32_controls.c xui\examples\win32_inspector.c xui\examples\win32_settings.c ^
    xui\examples\win32_workspace.c xui\examples\workspace_directory.c xui\examples\chat_view.c xui\examples\chat_session.c ^
    xui\examples\chat_protocol.c xui\examples\chat_history.c || exit /b 1
link /nologo /MANIFEST:NO /SUBSYSTEM:CONSOLE /OUT:"%OBJ%\codua_xui.exe" "%APP_OBJ%\*.obj" ^
    "%RUNTIME_OBJ%\*.obj" "%RUNTIME_OBJ%\mbedtls\*.obj" "%RUNTIME_OBJ%\libdeflate\*.obj" ^
    "%OBJ%\codua.res" "%XUI_LIB%" %XNET_LIBS% %XUI_LIBS% || exit /b 1
"%OBJ%\codua_xui.exe" --script tools/check_native.lua || exit /b 1
copy /y "%OBJ%\codua_xui.exe" "bin\codua_xui.exe" >nul || exit /b 1
xcopy /d /y "xui\examples\chat.layout.json" "bin\" >nul || exit /b 1
echo Built "%CD%\bin\codua_xui.exe"
exit /b 0

:prepare_objects
if not exist "%~1\." mkdir "%~1" || exit /b 1
rem Remove old objects so wildcard links only use this build's sources.
if exist "%~1\*.obj" del /q "%~1\*.obj" || exit /b 1
if exist "%~1\*.obj" exit /b 1
exit /b 0
