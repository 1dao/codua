# Codua 的两种 xui 界面

在 Windows 上，从 Codua 根目录运行以下命令。构建需要 MinGW-w64、GNU Make 和 MSYS2 的 `sh`、`cmp`、`cp`、`rm`、`mv`。先初始化 `core` 子模块，并将 xui 源码检出到 `xui/`。

```powershell
mingw32-make -j8 xui
.\bin\codua_xui.exe
.\bin\codua_xui.exe --lua-ui
```

- 默认启动 C 界面。Win32 聊天窗口、控件和布局位于 `xui/examples/`。构建将 xui 静态链接到 `bin/codua_xui.exe`，并将聊天布局复制到 `bin/chat.layout.json`。
- `--lua-ui` 启动由 `scripts/xagent/ui/xui_lua_view.lua` 定义的聊天界面。Lua 决定布局、控件和事件。底层窗口与绘制由 `require('xui')` 提供，接口也可用于自己的脚本。

两个界面共用 `scripts/xagent/xui.lua` 的模型、会话和工具调用。Lua 界面提供历史会话、模型切换、多行输入、流式回复与停止。C 界面另外包含工作区操作、设置和 API 请求记录。

原有的 `scripts/xagent/gui.lua` 使用独立的 xnet 运行时。Windows 下可用 `mingw32-make gui` 构建，再运行 `.\bin\xnet.exe scripts/xagent/gui.lua`。`gui` 目标复用 `xnet` 目标。

从 Codua 根目录运行自定义 Lua UI 和离线自测。

```powershell
.\bin\codua_xui.exe --script xui/examples/window.lua
.\bin\codua_xui.exe --script scripts/xagent/test_xui.lua LOG_FILE=0
.\bin\codua_xui.exe --script scripts/xagent/test_xui_lua.lua LOG_FILE=0
```
