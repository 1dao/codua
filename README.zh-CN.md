# Codua 中文使用指南

[English](README.md)

Codua 是基于 Lua 和 xnet 的桌面编码助手，支持流式对话、工作区文件操作和历史会话，也可以在终端运行单轮任务。

| 界面 | 实现 | 分支 | 入口 |
| --- | --- | --- | --- |
| GUI | raygui 和 raylib | `main` | `scripts/xagent/gui.lua` |
| Codua | 自研 xui。Windows 原生 C 界面使用 JSON 布局，也提供 Lua 界面 | `main` | `bin/codua.exe` 或 `scripts/xagent/xui.lua` |
| WebView | HTML/JavaScript 界面，Windows 使用 WebView2，macOS 使用 WKWebView | `ui_webview` | `scripts/xagent/webview.lua` |

## Agent 特色

- **按符号读代码**。内置 CodeExplore 用 `xscan` 建立项目索引，可以按函数、类或文件名查找定义、带行号的源码和调用关系。支持 Lua、C/C++、Python、JavaScript/TypeScript、Go、Java、C# 和 Rust。
- **一轮内使用多种工具**。Agent 边输出回复，边读取和搜索文件、批量编辑、运行命令或抓取网页，再根据工具结果继续处理。raygui 界面提供询问模式，可逐次确认需要授权的操作。
- **长会话可以续接**。历史会话可重新打开。接近上下文上限时，Agent 会压缩发送给模型的旧内容，桌面端仍可查看原始对话记录。
- **遵循项目约定**。Agent 读取工作区的 `AGENTS.md`，可按需加载用户或项目 `.xagent/skills/` 下的技能，并检索已保存的项目经验。
- **通过 MCP 扩展工具**。从工作区的 `.mcp.json` 或用户的 `~/.xagent/mcp.json` 加载服务器，支持 stdio、HTTP 和 SSE，可调用服务器提供的工具并读取资源。
- **在同一个客户端配置多个模型**。可为模型分别设置接口地址、认证和代理，支持 Anthropic Messages、OpenAI Chat Completions 和 Responses。

### 自动角色

桌面会话输入 `/role` 查看角色列表，输入 `/role coding`、`/role general` 或 `/role 角色ID` 固定当前会话的角色。用 `/role auto` 恢复自动选择。命令本身不调用模型。命令行单次提问也可用 `/role coding 问题内容`。

自动模式先检查编程关键词、简短追问和已保存角色的关键词。未命中时，先单独发送问题识别角色 ID。仅当本地缺少该角色时，再根据 ID 单独生成提示词，生成时不发送原问题。两次辅助请求均不携带角色列表、项目上下文、工具或会话历史。生成的角色保存在用户目录 `~/.xagent/roles/role_<id>.json`，跨项目复用。可直接检查、编辑或删除这些文件。需要避免额外分类请求时，请固定角色。

编程角色使用完整的项目上下文和已配置工具。翻译、写作、校对等纯文本角色不加载工具。其他角色可使用已启用的网页搜索、网页读取和用户问答工具，通用助手还保留匹配的用户偏好和 MemoryWrite。非编程请求省略项目指令、环境信息、项目经验、MCP 指令、技能列表和历史工具调用及结果，保留对话正文和用户附件。需要读写文件时可切换到 `/role coding`。角色文件不能授予额外权限。

## 获取源码

从仓库根目录执行后续的构建和运行命令。资源、脚本和本地配置均依赖当前工作目录。

```sh
git clone --recurse-submodules https://github.com/1dao/codua.git
cd codua
```

已有检出可用 `git submodule update --init --recursive` 初始化 `core`（xnet2lua）、`xui` 及其依赖。

## 模型配置

发送消息前，在桌面界面的模型设置中配置服务，或在当前检出的根目录创建 `xagent.local.cfg`。以下示例使用 OpenAI 兼容的 Chat Completions 接口，替换为服务商提供的地址、模型和令牌。

```ini
XAGENT_API_FORMAT=openai
XAGENT_BASE_URL=https://api.example.com/v1
XAGENT_MODEL=your-model-id
XAGENT_AUTH_TOKEN=your-api-token
```

`XAGENT_API_FORMAT` 也支持 `anthropic`（Messages）和 `responses`（Responses）。请将真实令牌保存在本地，提交前确认 `xagent.local.cfg` 已被 Git 忽略。

直连 `https://api.openai.com/v1` 的 Responses 配置可设置 `XAGENT_RESPONSES_STORE=true`，让后续请求只发送新增的会话内容。此开关会启用 OpenAI 服务端响应存储。Codua 在内存中保留响应 ID，服务端无法续接时会重新发送当前上下文。

ChatGPT 订阅模型使用 WebSocket 续接，并沿用模型的代理设置。连接保持时，工具结果和后续消息可复用响应 ID，省掉之前的图片。需要回退到 HTTP 流式请求时，同一会话会先使用 HTTP 60 秒，再尝试 WebSocket。

## Windows

### xnet 和 raygui GUI

安装带 C++ 桌面开发组件和 Windows SDK 的 Visual Studio 或 Build Tools。GUI 构建会生成 `bin/xnet.exe` 和提供 Markdown 解析的 `tools/xui.dll`。

```powershell
.\build.bat gui
```

仓库提供 `tools/raygui.dll`。它依赖同架构的 Lua 5.5 DLL。如果系统的 DLL 搜索路径中没有 `lua55.dll`，可从 [xlua_raygui](https://github.com/1dao/xlua_raygui) 取用并放到 `bin/`。

```powershell
git clone https://github.com/1dao/xlua_raygui.git ../xlua_raygui
Copy-Item ../xlua_raygui/lua55.dll bin/lua55.dll
.\codua.bat
```

`codua.bat` 启动 raygui 界面，也可直接运行 `.\bin\xnet.exe scripts/xagent/gui.lua`。

### Codua（xui）

使用上面安装的 Visual Studio C++ 工具链。构建脚本会自动加载 MSVC x64 环境。生成的程序和 DLL 使用 Visual C++ x64 运行库。

```powershell
.\build.bat codua
.\bin\codua.exe
```

`codua` 目标将 xui 和 xnet 静态链接到 `bin/codua.exe`，并将 [布局源码](layout/codua.layout.json) 复制为 `bin/codua.layout.json`。可先修改 `bin/` 下的布局并重启预览，确认后将修改保存到 `layout/` 下的源码。

要运行 xui 的 Lua 界面，使用下列命令同时构建导出 Lua API 的 xnet 和 `tools/xui.dll`。

```powershell
.\build.bat xui_dll
.\bin\xnet.exe scripts/xagent/xui.lua
```

运行 `.\build.bat xui` 构建 `bin/codua_xui.exe`。运行 `.\build.bat all` 构建全部 Windows 目标。

### 终端运行

```powershell
.\bin\xnet.exe scripts/xagent/main.lua "PROMPT=介绍这个仓库的目录结构"
```

## macOS

### xnet

先安装 Xcode Command Line Tools（`xcode-select --install`）。然后使用 Apple Clang 和 make 构建本机架构的 `bin/xnet`。Apple Silicon 和 Intel Mac 都应在对应的本机架构环境中构建运行时及 Lua 模块。

```sh
make xnet
```

根目录的构建目标会启用 `xproc`，运行时也包含 `xscan`。在构建完成后即可运行终端入口。

```sh
./bin/xnet scripts/xagent/main.lua "PROMPT=介绍这个仓库的目录结构"
```

### raygui GUI

在 Codua 的同级目录准备 raylib、raygui、xlua_raygui 和与 xnet 匹配的 Lua 5.5 头文件。构建后的 `tools/raygui.so` 由 `gui.lua` 加载。

```sh
git clone https://github.com/raysan5/raylib.git ../raylib
git clone https://github.com/raysan5/raygui.git ../raygui
git clone https://github.com/1dao/xlua_raygui.git ../xlua_raygui
git clone --branch v5.5.0 --depth 1 https://github.com/lua/lua.git ../lua-5.5

make -C ../raylib/src PLATFORM=PLATFORM_DESKTOP RAYLIB_LIBTYPE=STATIC
make -C ../xlua_raygui LUA_INCLUDE_DIR="$(cd ../lua-5.5 && pwd)"
cp ../xlua_raygui/raygui.so tools/raygui.so
make gui
./bin/xnet scripts/xagent/gui.lua
```

### Codua（xui）

macOS 使用 xui 的 AppKit 和 Metal 后端，通过 Lua 入口运行。子模块会生成 `xui/bin/lua/xui.so`。

```sh
make -C xui XNET_ROOT=../core lua
./bin/xnet scripts/xagent/xui.lua
```

当前根目录的 `codua` 原生 C 构建目标仅支持 Windows。更多 xui 构建和离线自测命令见 [xui 界面说明](tools/codua_xui.md)。

## WebView（`ui_webview` 分支）

建议在 Codua 主目录旁单独检出该分支。下列命令从 `main` 的 Codua 根目录开始执行。WebView 宿主依赖 [webview 0.12.0](https://github.com/webview/webview/tree/0.12.0)，分支里的 CMake 默认从同级 `webview/` 查找源码。

```sh
git clone --branch ui_webview --single-branch https://github.com/1dao/codua.git ../codua-webview
git clone --branch 0.12.0 --depth 1 https://github.com/webview/webview.git ../webview
cd ../codua-webview
```

### Windows

使用 CMake 3.16 或更新版本、Ninja 和 MinGW-w64（`gcc`、`g++`）。运行需要 Microsoft Edge WebView2 Runtime。建议使用较短的检出路径，避免构建时下载的 SDK 文件路径超过 Windows 工具链的长度限制。

```powershell
cmake -S tools/webview -B tmp/webview -G Ninja -DCMAKE_C_COMPILER=gcc -DCMAKE_CXX_COMPILER=g++ -DCMAKE_BUILD_TYPE=Release
cmake --build tmp/webview
.\bin\xnet.exe scripts/xagent/webview.lua
```

这个分支已包含 Windows 的 `bin/xnet.exe`。Lua 入口会启动构建出的 `tmp/webview/codua-webview.exe`。

### macOS

使用 Xcode Command Line Tools 和 CMake 3.16 或更新版本。先在同级的 `main` 检出中执行 `make xnet`，以下以该目录名为 `codua` 为例。WebView 宿主使用系统自带的 WKWebView。

```sh
cmake -S tools/webview -B tmp/webview -DCMAKE_BUILD_TYPE=Release
cmake --build tmp/webview
../codua/bin/xnet scripts/xagent/webview.lua
```

Lua 入口从当前分支的 `tmp/webview/` 启动生成的宿主，并读取当前目录中的模型配置和前端资源。

## 离线检查

在 `main` 根目录用对应平台的 xnet 运行 HTTP/SSE 回环测试，无需 API 凭证。

```powershell
.\bin\xnet.exe tests/lua/test_loopback.lua
```

```sh
./bin/xnet tests/lua/test_loopback.lua
```

## 本机跨项目记忆

会话首次发起请求时，Codua 将当前仓库和已初始化的直接子模块的路径及 Git origin 标识登记到用户目录下的 `~/.xagent/memory/catalog.json`。提到仓库名或 Git 地址时，匹配的本地路径会随请求发给模型。登记不授予跨目录读写权限。设置环境变量 `CODUA_CATALOG=0` 可关闭这份目录的读写和检索。

用 `MemorySearch` 搜索仓库和经验，用 `MemoryRead` 按键读取完整全局经验。明确要求跨项目保存时，`MemoryWrite` 使用 `scope=global`、`type=reference` 和稳定的 `key`，同键更新。可要求 `MemoryForget` 删除指定经验。设置 `CODUA_SHARE_LESSONS=1` 后，系统会提示模型在完成技术任务前提炼已验证的经验。默认关闭，不复制会话记录。
