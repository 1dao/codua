-- Run with bin/xnet.exe scripts/xagent/test_xui_lua.lua.
package.path = 'scripts/?.lua;' .. package.path

local utils = require('xutils')
package.cpath = 'tools/?.dll;xui/bin/lua/?.so;' .. package.cpath
local xui = require('xui')
assert(not package.preload.xui and type(xui.open) == 'function' and not xui.open_chat,
    'The Lua test requires the shared xui window module')
local app, fixture, native, pending
local begin_ms = xtimer.now_ms()
local prompt = '第一行\n第二行 🙂'
local dir = 'tmp/xui_lua_' .. utils.hex_encode(assert(xnet.random_bytes(8)))

return {
    __tick_ms = 16,
    __thread_handle = dofile('scripts/core/share/xrouter.lua').handle,
    __init = function()
        local get_config = utils.get_config
        utils.get_config = function(name, ...)
            if name == 'XUI_FRONTEND' then return 'lua' end
            if name == 'XUI_HISTORY_DIR' then return dir end
            if name == 'XUI_SELF_TEST' then return '' end
            return get_config(name, ...)
        end
        require('xagent.config').load_profiles = function()
            return {{name = '离线模型', model = 'offline', api_key = 'fixture'}}
        end
        require('xagent.mcp.bootstrap').bootstrap = function() return {} end
        require('xagent.core.loop').run = function(opts)
            assert(opts.messages[#opts.messages].content == prompt)
            opts.on_event({type = 'text', text = '中途'})
            fixture = coroutine.running()
            coroutine.yield()
            local response = {role = 'assistant', content = '离线回复'}
            opts.messages[#opts.messages + 1] = response
            opts.on_event({type = 'assistant', message = response})
            return {stop_reason = 'end_turn', usage = {}}
        end
        local open = xui.open
        xui.open = function(...)
            native = assert(open(...))
            return setmetatable({
                poll_event = function()
                    local next_event = pending
                    pending = nil
                    return next_event or native:poll_event()
                end,
            }, {__index = function(_, key)
                return function(_, ...) return native[key](native, ...) end
            end})
        end
        app = dofile('scripts/xagent/xui.lua')
        app.__init()
        assert(native:set_edit_text('composer', prompt))
        assert(native:get_edit_text('composer') == prompt)
        pending = {type = 'click', action = 'send'}
    end,
    __update = function()
        app.__update()
        if not native then return end
        local content = assert(native:get_edit_text('transcript'))
        if fixture and content:find('中途', 1, true) then
            local turn = fixture
            fixture = nil
            assert(coroutine.resume(turn))
            content = assert(native:get_edit_text('transcript'))
            assert(content:find(prompt, 1, true))
            assert(content:find('离线回复', 1, true))
            assert(native:get_edit_text('composer') == '')
            local list = require('xagent.session.session').list(dir)
            assert(#list == 1)
            assert(require('xagent.session.session').load(list[1].path).transcript[2].content == '离线回复')
            print('XUI_LUA_OFFLINE_CHAT_PASS')
            xthread.stop(0)
        end
        assert(xtimer.now_ms() - begin_ms < 10000, 'Lua UI send timed out')
    end,
    __uninit = function()
        if app then app.__uninit() end
        for _, item in ipairs(require('xagent.session.session').list(dir)) do os.remove(item.path) end
        os.remove(dir)
    end,
}
