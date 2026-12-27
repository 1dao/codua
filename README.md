# Codua

[简体中文](README.zh-CN.md)

Codua is a desktop coding assistant built on Lua and xnet. It streams responses, works with files in your workspace, and lets you resume past sessions. You can also run a single-turn task from the terminal.

| Interface | Implementation | Branch | Entry point |
| --- | --- | --- | --- |
| GUI | raygui and raylib | `main` | `scripts/xagent/gui.lua` |
| Codua | Codua's own xui toolkit, with a native C interface on Windows that uses a JSON layout and a Lua interface | `main` | `bin/codua.exe` or `scripts/xagent/xui.lua` |
| WebView | HTML and JavaScript, using WebView2 on Windows and WKWebView on macOS | `ui_webview` | `scripts/xagent/webview.lua` |

## Agent features

- **Explore code by symbol.** The built-in CodeExplore uses `xscan` to index the project. Search by function, class, or filename to find definitions, source with line numbers, and call relationships. It supports Lua, C/C++, Python, JavaScript/TypeScript, Go, Java, C#, and Rust.
- **Use multiple tools in one turn.** While streaming a reply, the agent can read and search files, make batch edits, run commands, or fetch web pages, then continue based on the results. The raygui interface has an ask mode that prompts for approval for each operation that requires it.
- **Resume long sessions.** Reopen past sessions from history. As the conversation approaches the context limit, the agent compacts older messages sent to the model. The original transcript remains available in the desktop interface.
- **Follow project conventions.** The agent reads the workspace's `AGENTS.md`, loads skills from the user or project `.xagent/skills/` directory as needed, and can look up saved project notes.
- **Extend the toolset with MCP.** Codua loads servers from the workspace's `.mcp.json` or the user's `~/.xagent/mcp.json`. It supports stdio, HTTP, and SSE and can call server tools and read resources.
- **Configure multiple models in one client.** Set the endpoint, authentication, and proxy per model. Codua supports Anthropic Messages, OpenAI Chat Completions, and OpenAI Responses.

### Automatic roles

In either desktop UI, use `/role` to list roles, `/role coding`, `/role general` or `/role <id>` to pin a role for the session, and `/role auto` to resume automatic selection. These commands run locally. For a single CLI question, prefix it with `/role coding` or another role ID.

Auto mode checks coding terms, short follow-ups and saved keywords locally. On a local miss, a separate request identifies the role from the question. Only a missing role requires another request to generate a reusable prompt from the role ID alone. Neither request includes the role catalog, project context, history or tools. Inspect, edit or remove generated profiles under `~/.xagent/roles/role_<id>.json`. Profiles apply across projects. Pin a role to skip classification requests.

Coding uses the full configured workspace and tools. Translation and writing roles use no tools. Other roles can use web search, web fetch and clarification when available. General also retains matching user preferences and MemoryWrite. Non-coding turns omit project instructions, environment, learned lessons, MCP instructions, skill listings and prior tool exchanges. Conversation text and attachments remain available. Use `/role coding` for file access. Role files cannot grant permissions.

## Get the source

Run the build and launch commands from the repository root. Assets, scripts, and local configuration are resolved relative to the working directory.

```sh
git clone --recurse-submodules https://github.com/1dao/codua.git
cd codua
```

In an existing checkout, run `git submodule update --init --recursive` to initialize `core` (xnet2lua), `xui`, and their dependencies.

## Configure a model

Before sending a message, configure your provider in the desktop model settings or create `xagent.local.cfg` in the checkout root. This example uses an OpenAI-compatible Chat Completions endpoint. Replace the URL, model ID, and token with the values from your provider.

```ini
XAGENT_API_FORMAT=openai
XAGENT_BASE_URL=https://api.example.com/v1
XAGENT_MODEL=your-model-id
XAGENT_AUTH_TOKEN=your-api-token
```

`XAGENT_API_FORMAT` also accepts `anthropic` (Messages) and `responses` (Responses). Keep real tokens local and verify that Git ignores `xagent.local.cfg` before committing.

For a Responses profile using `https://api.openai.com/v1`, set `XAGENT_RESPONSES_STORE=true` to send only new conversation items after the first request. This opts in to OpenAI response storage. Codua keeps the response ID in memory and can replay the current context when the server can no longer resume it.

ChatGPT subscription profiles use WebSocket continuation with the selected model proxy. While the connection is open, tool results and follow-up messages can reuse the response ID and omit earlier images. If recovery needs HTTP streaming, the same chat uses HTTP for 60 seconds before trying WebSocket again.

## Windows

### xnet and the raygui GUI

Install Visual Studio or Build Tools with the Desktop development with C++ workload and the Windows SDK. The GUI build produces `bin/xnet.exe` and `tools/xui.dll`, which supplies the Markdown parser.

```powershell
.\build.bat gui
```

The repository includes `tools/raygui.dll`, which requires a Lua 5.5 DLL of the same architecture. If `lua55.dll` is missing from the DLL search path, copy it into `bin/` from [xlua_raygui](https://github.com/1dao/xlua_raygui).

```powershell
git clone https://github.com/1dao/xlua_raygui.git ../xlua_raygui
Copy-Item ../xlua_raygui/lua55.dll bin/lua55.dll
.\codua.bat
```

`codua.bat` launches the raygui interface. You can also run `.\bin\xnet.exe scripts/xagent/gui.lua` directly.

### Codua (xui)

Use the Visual Studio C++ toolchain installed above. The build script loads the MSVC x64 environment automatically. The resulting executables and DLLs use the Visual C++ x64 runtime.

```powershell
.\build.bat codua
.\bin\codua.exe
```

The `codua` target statically links xui and xnet into `bin/codua.exe` and copies the [layout source](layout/codua.layout.json) to `bin/codua.layout.json`. To preview a change, edit the copy in `bin/` and restart Codua. Once you are happy with it, save the change to the source file in `layout/`.

To run the xui Lua interface, build xnet with its Lua API exported along with `tools/xui.dll`.

```powershell
.\build.bat xui_dll
.\bin\xnet.exe scripts/xagent/xui.lua
```

Run `.\build.bat xui` to build `bin/codua_xui.exe`, or `.\build.bat all` to build all Windows targets.

### Run from the terminal

```powershell
.\bin\xnet.exe scripts/xagent/main.lua "PROMPT=Explain this repository's directory structure"
```

## macOS

### xnet

Install the Xcode Command Line Tools with `xcode-select --install`. Use Apple Clang and make to build `bin/xnet` for your Mac's architecture. Build the runtime and Lua modules in a native environment on both Apple Silicon and Intel Macs.

```sh
make xnet
```

The root build target enables `xproc`, and the runtime also includes `xscan`. After the build completes, you can run Codua from the terminal.

```sh
./bin/xnet scripts/xagent/main.lua "PROMPT=Explain this repository's directory structure"
```

### raygui GUI

Check out raylib, raygui, xlua_raygui, and the Lua 5.5 headers that match xnet in directories alongside Codua. The `gui.lua` entry point loads the resulting `tools/raygui.so`.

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

### Codua (xui)

On macOS, the Lua entry point uses xui's AppKit and Metal backend. The submodule builds `xui/bin/lua/xui.so`.

```sh
make -C xui XNET_ROOT=../core lua
./bin/xnet scripts/xagent/xui.lua
```

The root `codua` target for the native C application is available on Windows. For more xui build and offline test commands, see the [xui interface guide](tools/codua_xui.md).

## WebView (`ui_webview` branch)

Use a separate checkout alongside the main Codua directory. Run the following commands from the root of the `main` checkout. The WebView host depends on [webview 0.12.0](https://github.com/webview/webview/tree/0.12.0), and CMake looks for its source in the sibling `webview/` directory by default.

```sh
git clone --branch ui_webview --single-branch https://github.com/1dao/codua.git ../codua-webview
git clone --branch 0.12.0 --depth 1 https://github.com/webview/webview.git ../webview
cd ../codua-webview
```

### Windows

Use CMake 3.16 or later, Ninja, and MinGW-w64 (`gcc` and `g++`). Running the host requires the Microsoft Edge WebView2 Runtime. Use a short checkout path so that SDK files downloaded during the build stay within the Windows toolchain's path length limit.

```powershell
cmake -S tools/webview -B tmp/webview -G Ninja -DCMAKE_C_COMPILER=gcc -DCMAKE_CXX_COMPILER=g++ -DCMAKE_BUILD_TYPE=Release
cmake --build tmp/webview
.\bin\xnet.exe scripts/xagent/webview.lua
```

This branch includes `bin/xnet.exe` for Windows. The Lua entry point launches the built host at `tmp/webview/codua-webview.exe`.

### macOS

Use the Xcode Command Line Tools and CMake 3.16 or later. First run `make xnet` in the sibling `main` checkout. The example below assumes that directory is named `codua`. The WebView host uses the system's WKWebView.

```sh
cmake -S tools/webview -B tmp/webview -DCMAKE_BUILD_TYPE=Release
cmake --build tmp/webview
../codua/bin/xnet scripts/xagent/webview.lua
```

The Lua entry point launches the built host from this checkout's `tmp/webview/` and loads the model configuration and frontend assets from the current directory.

## Offline checks

From the root of the `main` checkout, run the HTTP/SSE loopback test with the xnet executable for your platform. The test runs without API credentials.

```powershell
.\bin\xnet.exe tests/lua/test_loopback.lua
```

```sh
./bin/xnet tests/lua/test_loopback.lua
```

## Local cross-project memory

On the first request of a session, Codua records the workspace and initialized direct submodules in `~/.xagent/memory/catalog.json` using local paths and Git origin identifiers. Matching paths may be sent to the model when a repository name or URL is mentioned. Matches grant no filesystem permissions. Set `CODUA_CATALOG=0` to disable catalog reads and writes.

Use `MemorySearch` for repositories and lessons and `MemoryRead` for a full global reference. Explicitly shared references use `MemoryWrite` with `scope=global`, `type=reference` and a stable `key`. Reusing a key updates it. Use `MemoryForget` to delete a reference by key. Set `CODUA_SHARE_LESSONS=1` to prompt the model to save verified technical findings before finishing a task. This is off by default. The catalog does not copy transcripts.
