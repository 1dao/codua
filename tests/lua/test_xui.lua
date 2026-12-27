-- Run on Windows with bin/codua_xui.exe --script tests/lua/test_xui.lua.
package.path = 'scripts/?.lua;' .. package.path

local utils = require('xutils')
local fs = dofile('scripts/core/share/xfs.lua')
local spec = dofile('tests/lua/spec_helper.lua')
local saved_path, fixture_dir, selected_workspace, model_turn, app, fixture_mcp
local markdown_reply = '## 模拟流式片段\nA **中😀**\n\n~~~lua\n\tlocal 中文 =  1\n\n  return 中文'

local function start_mcp_fixture()
    local http = dofile('scripts/core/share/xhttp_codec.lua')
    local pending = {}
    local handler = {}
    function handler.on_connect(conn)
        conn:set_framing({type = 'raw', max_packet = 8192})
        pending[conn] = ''
    end
    function handler.on_packet(conn, data)
        local buffer = (pending[conn] or '') .. data
        local request, _, err = http.parse_request(buffer)
        if err == 'incomplete' then pending[conn] = buffer; return #data end
        pending[conn] = nil
        if request then
            local rpc = utils.json_unpack(request.body)
            local result = rpc.method == 'initialize' and {
                protocolVersion = '2025-06-18', capabilities = {tools = {}}, instructions = 'fixture MCP instructions',
            } or {tools = {{name = 'inspect', description = 'Inspect the fixture',
                inputSchema = {type = 'object'}}}}
            local body = rpc.id and utils.json_pack({jsonrpc = '2.0', id = rpc.id, result = result}) or ''
            request.keep_alive = false
            http.send_response(conn, request, {status = rpc.id and 200 or 202, body = body,
                headers = {['Content-Type'] = 'application/json'}})
        end
        conn:close('fixture response')
        return #data
    end
    function handler.on_close(conn) pending[conn] = nil end
    for _ = 1, 20 do
        local port = math.random(18000, 30000)
        fixture_mcp = xnet.listen('127.0.0.1', port, handler)
        if fixture_mcp then return 'http://127.0.0.1:' .. port .. '/mcp' end
    end
    error('could not listen for the MCP fixture')
end

local function init()
    assert(fs.is_windows, 'The native chat integration test requires Windows')

    fixture_dir = 'tmp/xui_spec_' .. utils.hex_encode(assert(xnet.random_bytes(8)))
    assert(utils.mkdir_p(fixture_dir))
    saved_path = fixture_dir .. '/fixture.json'
    local message = {role = 'user', content = '之前的会话内容'}
    assert(fs.write_file(saved_path, assert(utils.json_pack({
        id = 'fixture', cwd = fixture_dir, title = '离线会话', messages = {message}, transcript = {message}, archived = true,
    }))))
    local session = require('xagent.session.session')
    local delete = session.delete
    local delete_attempts = 0
    session.delete = function(path)
        local loaded = assert(session.load(path))
        spec.equal(loaded.id, 'fixture')
        spec.equal(#loaded.transcript, 3)
        spec.equal(loaded.transcript[3].content, markdown_reply)
        local item = session.list(fixture_dir)[1]
        spec.equal(item.title, '重命名后的离线会话')
        spec.equal(item.pinned, true)
        spec.equal(item.archived, true)
        delete_attempts = delete_attempts + 1
        if delete_attempts == 1 then return nil, 'simulated delete failure' end
        return delete(path)
    end
    require('xagent.mcp.config').user_file = function() return fixture_dir .. '/settings/mcp.json' end
    utils.cwd = function() return fixture_dir end

    local config = require('xagent.config')
    config.models_file = function() return fixture_dir .. '/settings/models.json' end
    config.load_profiles = function()
        local profiles = {{name = '默认', model = 'first', api_key = 'offline'},
            {name = '离线模型', model = 'second', api_key = 'offline'}}
        for i, profile in ipairs(config.load_user_models()) do
            profile.source, profile.json_index = 'json', i
            profiles[#profiles + 1] = profile
        end
        return profiles
    end
    dofile('tests/lua/xui_offline.lua')
    require('xagent.core.loop').run = function(opts)
        spec.equal(opts.cfg.model, 'second')
        local tools = {}
        for _, tool in ipairs(opts.tools) do tools[tool.name] = true end
        spec.equal(tools.Read, true)
        spec.equal(tools.mcp__fixture_project__inspect, true)
        assert(opts.system:find('fixture MCP instructions', 1, true))
        if opts.messages[1].content == '新增会话测试' then
            spec.equal(#opts.messages, 1)
            local cwd = opts.ctx.cwd:gsub('\\', '/')
            spec.equal(cwd:sub(-#selected_workspace), selected_workspace)
            local result = {role = 'assistant', content = '新对话回复'}
            opts.messages[#opts.messages + 1] = result
            opts.on_event({type = 'assistant', message = result})
            return {usage = {}, stop_reason = 'end_turn'}
        end
        spec.equal(opts.messages[1].content, message.content)
        spec.equal(opts.messages[#opts.messages].content, '继续聊天测试')
        local api_log = require('xagent.llm.api_log')
        local failed = api_log.begin({session_id = opts.session.id, method = 'POST', url = 'http://127.0.0.1/test', model = 'fixture'})
        api_log.fail(failed, {status = 429, error = 'fixture retry'})
        local request = api_log.begin({session_id = opts.session.id, method = 'POST', url = 'http://127.0.0.1/test', model = 'fixture',
            headers = {Authorization = 'fixture-authorization'}, body = '{"prompt":"中文"}'})
        api_log.set_status(request, 200)
        api_log.append_raw(request, 'data: ' .. string.rep('x', 4000000))
        opts.on_event({type = 'text', text = '将被重试的片段'})
        opts.on_event({type = 'truncated_retry'})
        opts.on_event({type = 'text', text = '将被重试的片段'})
        opts.on_event({type = 'stream_retry', attempt = 1})
        opts.on_event({type = 'text', text = markdown_reply})
        model_turn = {thread = coroutine.running(), stopped = opts.should_stop}
        coroutine.yield()
        local tail = {role = 'assistant', content = '停止后到达的消息'}
        api_log.finish(request, {message = tail, stop_reason = 'end_turn',
            usage = {input_tokens = 1, cache_read_input_tokens = 3, output_tokens = 2}})
        opts.messages[#opts.messages + 1] = tail
        opts.on_event({type = 'assistant', message = tail})
        return {usage = {}, stop_reason = 'end_turn'}
    end

    local get_config = utils.get_config
    utils.get_config = function(key, ...)
        if key == 'XUI_HISTORY_DIR' then return fixture_dir end
        if key == 'XUI_SELF_TEST' then return 'chat' end
        if key == 'XUI_FRONTEND' then return 'native' end
        return get_config(key, ...)
    end

    local function setup_mcp_fixture()
        local url = start_mcp_fixture()
        local mcp_config = assert(utils.json_pack({
            mcpServers = {fixture_project = {type = 'http', url = url}},
        }))
        assert(fs.write_file(fixture_dir .. '/.mcp.json', mcp_config))
        selected_workspace = fixture_dir .. '/选择 工作区'
        assert(utils.mkdir_p(selected_workspace))
        assert(fs.write_file(selected_workspace .. '/.mcp.json', mcp_config))
    end

    local function verify_persistence()
        spec.describe('standalone xui', function()
            spec.it('deletes the old file and saves the replacement under a new ID', function()
                spec.equal(delete_attempts, 2)
                spec.equal(fs.read_file(saved_path), nil)
                local items = session.list(fixture_dir)
                spec.equal(#items, 1)
                assert(items[1].id ~= 'fixture')
                local loaded = assert(session.load(items[1].path))
                spec.equal(loaded.cwd:gsub('\\', '/'):sub(-#selected_workspace), selected_workspace)
                spec.equal(loaded.transcript[1].content, '新增会话测试')
                spec.equal(loaded.transcript[2].content, '新对话回复')
                spec.equal(#config.load_user_models(), 0)
            end)
        end)
        return spec.finish() == 0
    end

    local native = require('xui_native_chat')
    assert(not package.preload.xui and type(package.preload.xui_native_chat) == 'function' and
        type(native.open_chat) == 'function' and not native.open,
        'The native test requires the built-in C chat module')
    local open_chat = native.open_chat
    native.open_chat = function(data, layout, settings, mode)
        setup_mcp_fixture()
        local chat = assert(open_chat(data, layout, settings, mode))
        local first_step = true
        return setmetatable({
            step = function()
                -- The fixture sends scripted actions back to back. Let MCP
                -- handshakes finish just as the settings UI requires.
                local catalog = settings('tools')
                if catalog:match('^ok%zconnecting%z') then return true end
                if first_step then
                    first_step = false
                    spec.contains(catalog, 'fixture_project')
                    spec.contains(catalog, 'mcp__fixture_project__inspect')
                end
                return chat:step()
            end,
            test_passed = function() return chat:test_passed() and verify_persistence() end,
        }, {__index = function(_, key)
            return function(_, ...) return chat[key](chat, ...) end
        end})
    end

    app = dofile('scripts/xagent/xui.lua')
    app.__init()
end

local router = dofile('scripts/core/share/xrouter.lua')
return {
    __tick_ms = 50,
    __thread_handle = router.handle,
    __init = function()
        local ok, err = xpcall(init, debug.traceback)
        if not ok then print(err); xthread.stop(1) end
    end,
    __update = function()
        if not app then return end
        app.__update()
        if model_turn and model_turn.stopped() then
            local thread = model_turn.thread
            model_turn = nil
            local ok, err = coroutine.resume(thread)
            if not ok then print(err); xthread.stop(1) end
        end
    end,
    __uninit = function()
        if fixture_mcp then fixture_mcp:close('test done') end
        if app then app.__uninit() end
        if fixture_dir then
            os.remove(fixture_dir .. '/.mcp.json')
            os.remove(fixture_dir .. '/settings/mcp.json')
            for _, item in ipairs(require('xagent.session.session').list(fixture_dir)) do os.remove(item.path) end
        end
        if saved_path then os.remove(saved_path) end
        if fixture_dir then
            os.remove(fixture_dir .. '/settings/models.json')
            if selected_workspace then
                os.remove(selected_workspace .. '/.mcp.json')
                os.remove(selected_workspace)
            end
            os.remove(fixture_dir .. '/settings')
            os.remove(fixture_dir)
        end
    end,
}
