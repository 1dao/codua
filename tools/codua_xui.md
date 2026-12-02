# Codua 的两种 xui 界面

在 Windows 上，从 Codua 根目录运行。先初始化 `core` 和 `xui` 子模块。下文的 `make` 也可以用 `mingw32-make`。

```powershell
git submodule update --init --recursive

make
.\bin\xnet.exe scripts/xagent/xui.lua

make xui
.\bin\codua_xui.exe
```

- 默认 `make` 生成 `tools/xui.dll` 和导出 Lua API 的 `bin/xnet.exe`。`scripts/xagent/xui.lua` 通过 `require('xui')` 加载 DLL，界面的布局、控件和事件由 `scripts/xagent/ui/xui_lua_view.lua` 定义。DLL 和运行时应一起构建。此目标需要 MSVC x64 和 MinGW-w64。
- `make xui` 将 `xui/examples/` 中的原生 C 聊天界面静态链接到 `bin/codua_xui.exe`，以 `xui_native_chat` 模块提供聊天接口，并将布局复制到 `bin/chat.layout.json`。此目标需要 MinGW-w64 和 MSYS2 的 `sh`、`cmp`、`cp`、`rm`、`mv`。

两个界面共用 `scripts/xagent/xui.lua` 的模型、会话和工具调用。Lua 界面提供历史会话、模型切换、多行输入、流式回复与停止。C 界面另外包含工作区操作、设置和 API 请求记录。

原有的 `scripts/xagent/gui.lua` 使用独立的 xnet 运行时。Windows 下可用 `mingw32-make gui` 构建，再运行 `.\bin\xnet.exe scripts/xagent/gui.lua`。`gui` 目标复用 `xnet` 目标。

从 Codua 根目录运行自定义 Lua UI 和离线自测。

```powershell
$env:XUI_LUA_MODULE_DIR = 'tools'
.\bin\xnet.exe xui/examples/window.lua
.\bin\codua_xui.exe --script tests/lua/test_xui.lua LOG_FILE=0
.\bin\xnet.exe tests/lua/test_xui_lua.lua LOG_FILE=0
```
