-- Run with bin/xnet.exe tests/lua/test_xui_lua.lua.
package.path = 'scripts/?.lua;' .. package.path

local utils = require('xutils')
package.cpath = 'tools/?.dll;xui/bin/lua/?.so;' .. package.cpath
local xui = require('xui')
assert(not package.preload.xui and type(xui.open) == 'function' and not xui.open_chat,
    'The Lua test requires the shared xui window module')
local app, fixture, native, transcript, rows, scroll_mode
local pending = {}
local selected_text, menu_pick, clipboard
local menu_calls = 0
local picked_file
local phase, preserved, previous_limit = 'reference_cancel'
local begin_ms = xtimer.now_ms()
local prompt = '第一行\n第二行 🙂'
local draft_prefix, draft_suffix = '首行\n甲', '乙 后文'
local reference_name = '带 空格🙂.txt'
local renamed = '离线会话改名 🙂'
local first = '中途 **中😀**\n\n~~~lua\nlocal answer = "中文"\n~~~\n\n' .. ('初段输出\n'):rep(48)
local more = ('追加输出\n'):rep(18)
local complete = first .. more .. ('离线回复\n'):rep(12)
local dir = 'tmp/xui_lua_' .. utils.hex_encode(assert(xnet.random_bytes(8)))

local function find_row(predicate)
    for _, row in ipairs(rows or {}) do
        if predicate(row) then return row end
    end
end

local function click(action)
    pending[#pending + 1] = {type = 'click', action = action}
end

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
            return {
                {name = '默认模型', model = 'default-fixture', api_key = 'fixture'},
                {name = '离线模型 🙂', model = 'offline', api_key = 'fixture'},
            }
        end
        require('xagent.mcp.bootstrap').bootstrap = function() return {} end
        dofile('tests/lua/xui_offline.lua')
        local workspace = require('xagent.ui.workspace_directory')
        workspace.load_last = utils.cwd
        workspace.save_last = function() return true end
        require('xagent.core.loop').run = function(opts)
            assert(opts.cfg.model == 'offline')
            assert(not native:find('model'):is_enabled())
            assert(not native:find('reference'):is_enabled())
            assert(opts.messages[#opts.messages].content == prompt)
            fixture = coroutine.running()
            opts.on_event({type = 'compact_start'})
            coroutine.yield()
            opts.on_event({type = 'compact', did_compact = true})
            coroutine.yield()
            opts.on_event({type = 'text', text = first})
            coroutine.yield()
            opts.on_event({type = 'text', text = more})
            coroutine.yield()
            local response = {role = 'assistant', content = complete}
            opts.messages[#opts.messages + 1] = response
            opts.on_event({type = 'assistant', message = response})
            opts.on_event({type = 'tool_result', id = 'docs', result = {content =
                'Fetched https://example.test/docs (HTTP 200, 42 bytes)\n\n# 快速开始\n[文档](https://example.test/docs)'
                .. '\n\n| 标题 | 文件 ID |\n| --- | --- |\n| 测试 | abc |'}})
            opts.on_event({type = 'tool_result', id = 'source', result = {content =
                'example.lua (lines 1-3 of 3)\n1\t--[[ 中文\n2\t\n3\t]]'}})
            return {stop_reason = 'end_turn', usage = {}}
        end
        local open = xui.open
        xui.open = function(...)
            native = assert(open(...))
            return setmetatable({
                poll_event = function()
                    return table.remove(pending, 1) or native:poll_event()
                end,
                popup_menu = function(_, items)
                    assert(#items == 1 and items[1] == '复制选中文字')
                    menu_calls = menu_calls + 1
                    return menu_pick
                end,
                open_file = function(_, options)
                    assert(options.directory == utils.cwd())
                    -- Model a picker that resets the selection when it changes focus.
                    assert(native:find('composer'):set_edit_selection(0))
                    return picked_file
                end,
                set_clipboard = function(_, value)
                    clipboard = value
                    return true
                end,
                find = function(_, id)
                    local widget = assert(native:find(id))
                    if id ~= 'transcript' then return widget end
                    transcript = widget
                    return {
                        set_focus_enabled = function(_, enabled) return widget:set_focus_enabled(enabled) end,
                        bounds = function() return widget:bounds() end,
                        get_selected_text = function() return selected_text end,
                        set_rich_nodes = function(_, nodes, mode)
                            local ok, err = widget:set_rich_nodes(nodes, mode)
                            if ok then rows, scroll_mode = nodes, mode end
                            return ok, err
                        end,
                    }
                end,
            }, {__index = function(_, key)
                return function(_, ...) return native[key](native, ...) end
            end})
        end
        app = dofile('scripts/xagent/xui.lua')
        app.__init()
        assert(native:find('composer'):has_focus())
        local sidebar = assert(native:find('sidebar'))
        local editor = assert(native:find('composer'))
        local _, _, sidebar_width = sidebar:bounds()
        local editor_x = editor:bounds()
        assert(native:set_splitter_position('history_divider', 0))
        local _, _, minimum_sidebar = sidebar:bounds()
        assert(minimum_sidebar == 148)
        assert(native:set_splitter_position('history_divider', 2000))
        local _, _, minimum_conversation = native:find('conversation'):bounds()
        assert(math.abs(minimum_conversation - 340) < 0.01)
        assert(native:set_splitter_position('history_divider', sidebar_width + 64))
        local _, _, resized_width = sidebar:bounds()
        assert(resized_width == sidebar_width + 64 and editor:bounds() == editor_x + 64)
        assert(editor:has_focus())
        assert(editor:set_text(draft_prefix .. '🙂' .. draft_suffix))
        assert(editor:set_edit_selection(#draft_prefix, #draft_prefix + #'🙂'))
        local model = assert(native:find('model'))
        assert(not native:find('history_actions'):is_enabled())
        assert(model:is_enabled() and model:get_value() == 1)
        click('reference')
    end,
    __update = function()
        app.__update()
        if not native then return end
        if phase == 'reference_cancel' then
            local editor = assert(native:find('composer'))
            local start, finish = editor:get_edit_selection()
            assert(start == #draft_prefix and finish == #draft_prefix + #'🙂')
            assert(editor:get_text() == draft_prefix .. '🙂' .. draft_suffix and editor:has_focus())
            picked_file = utils.cwd():gsub('[/\\]+$', '') .. '/docs/' .. reference_name
            click('reference')
            phase = 'reference_inserted'
        elseif phase == 'reference_inserted' then
            local editor = assert(native:find('composer'))
            local inserted = draft_prefix .. ' @"docs/' .. reference_name .. '" '
            local start, finish = editor:get_edit_selection()
            assert(editor:get_text() == inserted .. draft_suffix and start == #inserted and finish == start)
            assert(editor:has_focus() and editor:set_text(prompt))
            pending = {{type = 'shortcut', action = 'send_prompt', id = 'composer'}}
            click('send')
            phase = 'stopped_before_dispatch'
        elseif phase == 'stopped_before_dispatch' then
            assert(not fixture and native:find('composer'):get_text() == prompt)
            local model = assert(native:find('model'))
            assert(model:set_value(2) and model:get_value() == 2)
            pending = {
                {type = 'change', id = 'model', value = 2},
                {type = 'shortcut', action = 'send_prompt', id = 'composer'},
                {type = 'change', id = 'model', value = 1},
            }
            assert(model:set_value(1))
            phase = 'compact_one'
        elseif phase == 'compact_one' and native:find('status'):get_text() == '正在压缩上下文.' then
            phase = 'compact_two'
        elseif phase == 'compact_two' and native:find('status'):get_text() == '正在压缩上下文..' then
            phase = 'compact_three'
        elseif phase == 'compact_three' and native:find('status'):get_text() == '正在压缩上下文...' then
            phase = 'compact_repeat'
        elseif phase == 'compact_repeat' and native:find('status'):get_text() == '正在压缩上下文.' then
            assert(coroutine.resume(fixture))
            phase = 'compact_done'
        elseif phase == 'compact_done' then
            assert(native:find('status'):get_text() == '正在思考…')
            assert(coroutine.resume(fixture))
            phase = 'initial'
        elseif phase == 'initial' and fixture and find_row(function(row) return row.kind == 'code' end) then
            local code = assert(find_row(function(row) return row.kind == 'code' end))
            assert(code.language == 'lua' and code.label == 'local answer = "中文"')
            assert(code.background == '#EEF3F2' and code.caption == '#126F64')
            assert(code.colors[1][1] == 0 and code.colors[1][2] == 5 and code.colors[1][3] == '#7E37A3')
            local last = code.colors[#code.colors]
            assert(code.label:sub(last[1] + 1, last[2]) == '"中文"' and last[3] == '#2A743D')
            local bold = assert(find_row(function(row) return row.bold ~= nil end))
            local span = bold.bold[1]
            assert(bold.label:sub(span[1] + 1, span[2]) == '中😀')
            assert(find_row(function(row) return row.bubble and row.label == prompt end))
            assert(native:find('model'):get_value() == 2)
            local position, limit = transcript:scroll_position()
            assert(position == limit and limit > 60)
            assert(transcript:scroll_to(48))
            preserved, previous_limit = transcript:scroll_position()
            phase = 'scrolled'
            assert(coroutine.resume(fixture))
        elseif phase == 'scrolled' and find_row(function(row) return row.label == '追加输出' end) then
            local position, limit = transcript:scroll_position()
            assert(scroll_mode == 'follow' and position == preserved and limit > previous_limit)
            assert(transcript:scroll_to(limit))
            previous_limit = limit
            phase = 'final'
            assert(coroutine.resume(fixture))
        elseif phase == 'final' and find_row(function(row) return row.label == '离线回复' end) then
            local position, limit = transcript:scroll_position()
            assert(position == limit and limit > previous_limit)
            assert(native:get_edit_text('composer') == '')
            local model = assert(native:find('model'))
            assert(model:is_enabled() and model:get_value() == 2)
            assert(native:find('reference'):is_enabled())
            local list = require('xagent.session.session').list(dir)
            assert(#list == 1)
            assert(require('xagent.session.session').load(list[1].path).transcript[2].content == complete)
            assert(find_row(function(row) return row.kind == 'heading' and row.label == '快速开始' end))
            local link = assert(find_row(function(row) return row.label == '文档' end))
            assert(link.colors[1][3] == '#007A84')
            local table_header = assert(find_row(function(row) return row.label == '标题\t文件 ID' end))
            assert(table_header.table_columns == 2 and table_header.background == '#EFF7F4')
            assert(find_row(function(row) return row.label == '测试\tabc' and row.table_columns == 2 end))
            assert(find_row(function(row)
                return row.kind == 'code' and row.label == '1       --[[ 中文\n2       \n3       ]]'
            end))
            assert(native:find('history_actions'):is_enabled())
            assert(native:find('history'):get_selection())
            click('rename')
            phase = 'rename'
        elseif phase == 'rename' then
            local edit = assert(native:find('history_edit'))
            assert(edit:has_focus() and #edit:get_text() > 0)
            assert(edit:set_text('  '))
            click('history_confirm')
            phase = 'blank_rename'
        elseif phase == 'blank_rename' then
            local edit = assert(native:find('history_edit'))
            assert(edit:has_focus() and edit:set_text(renamed))
            pending[#pending + 1] = {type = 'submit', id = 'history_edit', text = renamed}
            phase = 'renamed'
        elseif phase == 'renamed' then
            local _, name = native:find('history'):get_selection()
            local items = require('xagent.session.session').list(dir)
            assert(name == renamed and items[1].title == renamed)
            click('pin')
            phase = 'pinned'
        elseif phase == 'pinned' then
            local _, name = native:find('history'):get_selection()
            assert(name == '★ ' .. renamed and require('xagent.session.session').list(dir)[1].pinned)
            click('pin')
            phase = 'unpinned'
        elseif phase == 'unpinned' then
            assert(not require('xagent.session.session').list(dir)[1].pinned)
            click('delete')
            pending[#pending + 1] = {type = 'shortcut', action = 'history_cancel'}
            phase = 'delete_cancelled'
        elseif phase == 'delete_cancelled' then
            assert(#require('xagent.session.session').list(dir) == 1)
            assert(native:find('history_actions'):is_enabled())
            click('delete')
            click('history_confirm')
            phase = 'deleted'
        elseif phase == 'deleted' then
            assert(#require('xagent.session.session').list(dir) == 0)
            assert(native:find('history'):get_selection() == nil)
            assert(not native:find('history_actions'):is_enabled())
            local x, y = transcript:bounds()
            pending[#pending + 1] = {type = 'context_menu', x = x + 2, y = y + 2}
            phase = 'no_selection'
        elseif phase == 'no_selection' then
            assert(menu_calls == 0 and clipboard == nil)
            selected_text = '复制中文 🙂\n第二行'
            local x, y = transcript:bounds()
            pending[#pending + 1] = {type = 'context_menu', x = x - 2, y = y + 2}
            pending[#pending + 1] = {type = 'context_menu', x = x + 2, y = y + 2}
            phase = 'menu_dismissed'
        elseif phase == 'menu_dismissed' then
            assert(menu_calls == 1 and clipboard == nil)
            local x, y = transcript:bounds()
            menu_pick = 1
            pending[#pending + 1] = {type = 'context_menu', x = x + 2, y = y + 2}
            phase = 'copied'
        elseif phase == 'copied' then
            assert(menu_calls == 2 and clipboard == selected_text)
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
