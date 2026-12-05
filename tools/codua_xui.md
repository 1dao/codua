# Codua 的 xui 界面

在 Windows 上，从 Codua 根目录运行。安装带 C++ 桌面开发组件和 Windows SDK 的 Visual Studio 或 Build Tools，再初始化 `core` 和 `xui` 子模块。

```powershell
git submodule update --init --recursive

.\build.bat xui_dll
.\bin\xnet.exe scripts/xagent/xui.lua

.\build.bat xui
.\bin\codua_xui.exe

.\build.bat codua
.\bin\codua.exe
```

- `xui_dll` 生成 `tools/xui.dll` 和导出 Lua API 的 `bin/xnet.exe`。`scripts/xagent/xui.lua` 通过 `require('xui')` 加载 DLL，界面的布局、控件和事件由 `scripts/xagent/ui/xui_lua_view.lua` 定义。
- `xui` 将 `xui/examples/` 中的原生 C 聊天界面静态链接到 `bin/codua_xui.exe`，以 `xui_native_chat` 模块提供聊天接口，并将布局复制到 `bin/chat.layout.json`。

两个界面共用 `scripts/xagent/xui.lua` 的模型、会话和工具调用。Lua 界面提供历史会话、模型切换、多行输入、流式回复与停止。C 界面另外包含工作区操作、设置和 API 请求记录。

`codua` 构建 `layout/` 下的 C 入口，静态链接 xui 和 xnet，并将 `layout/codua.layout.json` 复制到 `bin/`。运行时从可执行文件所在目录读取布局。可以编辑 `bin/codua.layout.json` 后直接重启预览。要保存到源码，编辑 `layout/codua.layout.json` 后再运行构建目标。新入口复用 Codua 的 Lua 会话和模型流程，支持发送、流式回复、停止、模型选择和打开历史会话。`--theme=classic|light|dark` 选择启动主题，`--self-test` 运行布局自测。

配色编辑器将每个主题的颜色覆盖保存到运行时布局文件的 `metadata.codua_palettes`。例如 `"classic": {"background": "#46A0FF"}`。省略颜色字段时使用内置默认值。旧版注册表配色在首次读取尚无 `codua_palettes` 的布局时导入。

原有的 `scripts/xagent/gui.lua` 使用独立的 xnet 运行时。用 `.\build.bat` 构建，再运行 `.\bin\xnet.exe scripts/xagent/gui.lua`。用 `.\build.bat all` 构建全部 Windows 目标。

从 Codua 根目录运行自定义 Lua UI 和离线自测。

使用 `XUI_TEXT_SELECTION_COLOR` 自定义聊天正文的选区底色。支持 `#RRGGBB` 和带透明度的 `#RRGGBBAA`。省略参数或将透明度设为 `00` 时，界面随主题自动选择颜色。

```powershell
.\bin\codua.exe 'XUI_TEXT_SELECTION_COLOR=#B9D8FF'
```

Windows 原生布局在顶部一行显示工具栏和窗口按钮。可拖动工作区状态与更多按钮之间的空白处，双击该区域可最大化或还原。
顶部 `⋮` 可浏览工作区、查看模型与 MCP 配置、查看 API 请求记录和切换当前窗口主题。工作区文件列表由 xwatch 自动刷新。历史会话中的 `⋮` 提供置顶、重命名和删除。

```powershell
$env:XUI_LUA_MODULE_DIR = 'tools'
.\bin\xnet.exe xui/examples/window.lua
.\bin\codua_xui.exe --script tests/lua/test_xui.lua LOG_FILE=0
.\bin\xnet.exe tests/lua/test_xui_lua.lua LOG_FILE=0
.\bin\codua.exe --script tests/lua/test_xui_native_layout.lua LOG_FILE=0
```
