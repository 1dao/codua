package.path = 'scripts/?.lua;' .. package.path

local utils = require('xutils')
local native_view = require('codua_native_view')
local sessions = require('xagent.session.session')
local api_log = require('xagent.llm.api_log')
local fs = dofile('scripts/core/share/xfs.lua')
local dir = 'tmp/xui_native_layout_' .. utils.hex_encode(assert(xnet.random_bytes(8)))
local prompt = '原生界面\n离线测试 🙂'
local partial, final = '已显示的片段', '完整回复'
local app, window, turn, send, activity, button, models
local calls, phase, started = 0, 'sidebar_collapsed', xtimer.now_ms()
local sidebar_width
local menu_picks = {}
local watch_file = dir .. '/watch-fixture.txt'
local models_file = dir .. '/models.json'
local watch_id
local log_record

return {
    __tick_ms = 16,
    __thread_handle = dofile('scripts/core/share/xrouter.lua').handle,
    __init = function()
        local get_config = utils.get_config
        utils.get_config = function(name, ...)
            if name == 'XUI_FRONTEND' then return 'layout' end
            if name == 'XUI_HISTORY_DIR' then return dir end
            if name == 'XUI_SELF_TEST' then return '' end
            return get_config(name, ...)
        end
        local config = require('xagent.config')
        config.models_file = function() return models_file end
        config.load_profiles = function()
            local profiles = {{name = '离线模型', model = 'offline', api_key = 'fixture',
                key = 'cfg', base_url = 'http://127.0.0.1:1/v1', api_format = 'openai'}}
            for i, profile in ipairs(config.load_user_models()) do
                profile.source, profile.json_index, profile.name_own = 'json', i, profile.name
                profiles[#profiles + 1] = profile
            end
            return profiles
        end
        native_view.edit_model = function(theme, values, operation, has_token, save)
            assert(theme == 'classic' and values[5] == '')
            if phase == 'model_cancel' then
                assert(operation == '' and values[3] == 'offline' and has_token)
                return
            elseif phase == 'model_add' then
                assert(operation == 'add' and not has_token)
                assert(save({'', 'https://', '', '', '', ''}))
                assert(not save({'测试模型', ' http://127.0.0.1:1/v1 ', ' test-model ', '', 'fixture-key',
                    'http://user:fixture-pass@localhost:8080'}))
            elseif phase == 'model_edit' then
                assert(operation == 'delete' and values[3] == 'test-model' and has_token)
                assert(values[6] == 'http://user:***@localhost:8080')
                values[1], values[3] = '改名', 'edited-model'
                assert(not save(values))
            else
                assert(phase == 'model_delete' and operation == 'delete' and values[3] == 'edited-model')
                return 'delete'
            end
            return 'saved'
        end
        require('xagent.mcp.bootstrap').bootstrap = function() return {} end
        require('xagent.core.loop').run = function(opts)
            assert(opts.cfg.model == 'offline' and opts.messages[#opts.messages].content == prompt)
            calls = calls + 1
            opts.on_event({type = 'text', text = partial})
            turn = coroutine.running()
            coroutine.yield()
            local response = {role = 'assistant', content = final}
            opts.messages[#opts.messages + 1] = response
            opts.on_event({type = 'assistant', message = response})
            return {stop_reason = 'end_turn', usage = {}}
        end
        local open = native_view.open
        native_view.open = function(theme)
            local set_theme
            window, set_theme = open(theme)
            assert(window, set_theme)
            return setmetatable({
                popup_menu_at = function(_, items, anchor, alignment)
                    local pick = assert(table.remove(menu_picks, 1))
                    assert(anchor == pick[1] and alignment == 'right' and #items == pick[2])
                    return pick[3]
                end,
                poll_event = function()
                    local event = send
                    send = nil
                    return event or window:poll_event()
                end,
            }, {__index = function(_, key)
                return function(_, ...) return window[key](window, ...) end
            end}), set_theme
        end
        app = dofile('scripts/xagent/xui.lua')
        app.__init()
        models = assert(window:find('models'))
        activity = assert(window:find('activity'))
        button = assert(window:find('send'))
        assert(models:get_value() == 1)
        assert(window:find('main_menu'):get_text() == '⋮')
        assert(window:find('actions'):get_text() == '⋮')
        local previous_right = 0
        for _, id in ipairs({'main_menu', 'minimize', 'maximize', 'close'}) do
            local x, y, width, height = window:find(id):bounds()
            assert(x >= previous_right and y == 0 and width == 46 and height == 38)
            previous_right = x + width
        end
        assert(window:find('maximize'):get_text() == '□')
        assert(window:set_splitter_position('divider', 265))
        local _, _, width = window:find('sidebar'):bounds()
        sidebar_width = width
        assert(sidebar_width == 265)
        send = {type = 'click', id = 'show_sidebar', action = 'chat.show_sidebar'}
    end,
    __update = function()
        app.__update()
        local status = assert(activity:get_text())
        if phase == 'sidebar_collapsed' then
            local x, _, width = window:find('conversation'):bounds()
            assert(x == 0 and width == window:size())
            assert(not window:find('search'):focus())
            send = {type = 'click', id = 'show_sidebar', action = 'chat.show_sidebar'}
            phase = 'sidebar_expanded'
        elseif phase == 'sidebar_expanded' then
            local _, _, width = window:find('sidebar'):bounds()
            assert(width == sidebar_width)
            assert(window:find('conversation'):bounds() == sidebar_width + 8)
            send = {type = 'click', id = 'start_project', action = 'chat.start_project'}
            phase = 'starter'
        elseif phase == 'starter' then
            assert(window:get_edit_text('editor') == '请介绍当前项目的结构、主要模块和运行方式。')
            local content_x, _, content_width = window:find('conversation_content'):bounds()
            local row_x, _, row_width = window:find('welcome_actions'):bounds()
            assert(math.abs(row_x + row_width / 2 - content_x - content_width / 2) < 1)
            assert(window:set_edit_text('editor', prompt))
            send = {type = 'click', id = 'send', action = 'chat.send'}
            phase = 'stream'
        elseif phase == 'stream' and status == '正在生成…' then
            assert(button:get_text() == '停止' and window:get_edit_text('editor') == '')
            assert(not models:is_enabled())
            send = {type = 'click', id = 'send', action = 'chat.send'}
            phase = 'stopping'
        elseif phase == 'stopping' and status:find('正在停止', 1, true) then
            assert(coroutine.resume(turn))
            assert(activity:get_text() == '已停止。' and button:get_text() == '↑')
            local item = assert(sessions.list(dir)[1])
            local saved = assert(sessions.load(item.path))
            assert(saved.transcript[#saved.transcript].content == partial)
            assert(window:set_edit_text('editor', prompt))
            send = {type = 'shortcut', action = 'send_prompt'}
            phase = 'complete'
        elseif phase == 'complete' and status == '正在生成…' then
            assert(coroutine.resume(turn))
            assert(calls == 2 and activity:get_text() == '回复完成。')
            assert(models:is_enabled())
            local items = sessions.list(dir)
            assert(#items == 1)
            local saved = assert(sessions.load(items[1].path))
            assert(saved.transcript[#saved.transcript].content == final)
            assert(window:find('history'):get_selection())
            send = {type = 'change', id = 'search', text = 'no-match-for-fixture'}
            phase = 'filtered'
        elseif phase == 'filtered' then
            assert(window:find('history'):get_selection() == nil)
            send = {type = 'change', id = 'search', text = ''}
            phase = 'unfiltered'
        elseif phase == 'unfiltered' then
            assert(window:find('history'):get_selection())
            send = {type = 'click', action = 'chat.collapse_sidebar'}
            phase = 'sessions_collapsed'
        elseif phase == 'sessions_collapsed' then
            local _, _, width = window:find('sidebar'):bounds()
            assert(width == sidebar_width and window:find('collapse_sidebar'):get_text() == '展开')
            assert(window:find('search'):focus())
            send = {type = 'click', action = 'chat.collapse_sidebar'}
            phase = 'sessions_expanded'
        elseif phase == 'sessions_expanded' then
            local _, _, width = window:find('sidebar'):bounds()
            assert(width == sidebar_width and window:find('collapse_sidebar'):get_text() == '折叠')
            menu_picks = {{'main_menu', 5, 2}}
            send = {type = 'click', action = 'chat.main_menu'}
            phase = 'models'
        elseif phase == 'models' then
            assert(window:find('inspector_title'):get_text() == '模型设置')
            local ix = window:find('inspector'):bounds()
            local x, _, width = window:find('conversation_content'):bounds()
            assert(x + width <= ix)
            send = {type = 'select', action = 'chat.inspector_select', node_id = '1'}
            phase = 'model_cancel'
        elseif phase == 'model_cancel' then
            assert(not fs.read_file(models_file))
            send = {type = 'click', action = 'chat.inspector_action'}
            phase = 'model_add'
        elseif phase == 'model_add' then
            assert(models:get_value() == 2)
            send = {type = 'select', action = 'chat.inspector_select', node_id = '2'}
            phase = 'model_edit'
        elseif phase == 'model_edit' then
            local saved = assert(require('xagent.config').load_user_models()[1])
            assert(saved.name == '改名' and saved.model == 'edited-model' and saved.api_key == 'fixture-key')
            assert(saved.proxy_own == 'http://user:fixture-pass@localhost:8080')
            assert(models:get_value() == 2)
            send = {type = 'select', action = 'chat.inspector_select', node_id = '2'}
            phase = 'model_delete'
        elseif phase == 'model_delete' then
            assert(#require('xagent.config').load_user_models() == 0 and models:get_value() == 1)
            assert(window:find('inspector_description'):get_text() == '选择模型进行编辑')
            send = {type = 'click', action = 'chat.inspector_close'}
            phase = 'close_inspector'
        elseif phase == 'close_inspector' then
            local ix = window:find('inspector'):bounds()
            local x, _, width = window:find('conversation_content'):bounds()
            assert(x + width > ix)
            menu_picks = {{'main_menu', 5, 5}, {'main_menu', 3, 1}}
            send = {type = 'click', action = 'chat.main_menu'}
            phase = 'theme'
        elseif phase == 'theme' then
            assert(window:get_theme().control.outline == '#42546DFF')
            menu_picks = {{'actions', 4, 2}}
            send = {type = 'click', action = 'chat.actions'}
            phase = 'rename'
        elseif phase == 'rename' then
            assert(window:find('rename'):has_focus())
            assert(window:set_edit_text('rename', '测试菜单重命名'))
            send = {type = 'click', action = 'chat.rename_save'}
            phase = 'pin'
        elseif phase == 'pin' then
            assert(sessions.list(dir)[1].title == '测试菜单重命名')
            menu_picks = {{'actions', 4, 1}}
            send = {type = 'click', action = 'chat.actions'}
            phase = 'delete'
        elseif phase == 'delete' then
            assert(sessions.list(dir)[1].pinned)
            menu_picks = {{'actions', 4, 4}, {'actions', 1, 1}}
            send = {type = 'click', action = 'chat.actions'}
            phase = 'deleted'
        elseif phase == 'deleted' then
            assert(#sessions.list(dir) == 0 and #menu_picks == 0)
            fs.mkdirp(dir)
            menu_picks = {{'main_menu', 5, 1}}
            send = {type = 'click', action = 'chat.main_menu'}
            phase = 'workspace'
        elseif phase == 'workspace' then
            assert(window:find('inspector_title'):get_text() == '工作区文件')
            assert(not window:find('inspector_action'):focus())
            send = {type = 'select', action = 'chat.inspector_select', node_id = utils.cwd() .. '/tmp'}
            phase = 'workspace_tmp'
        elseif phase == 'workspace_tmp' then
            send = {type = 'select', action = 'chat.inspector_select', node_id = utils.cwd() .. '/' .. dir}
            phase = 'workspace_watch'
        elseif phase == 'workspace_watch' then
            assert(window:find('inspector_description'):get_text() == utils.cwd() .. '/' .. dir)
            watch_id = utils.cwd() .. '/' .. watch_file
            assert(fs.write_file(watch_file, 'xwatch fixture'))
            phase = 'watch_added'
        elseif phase == 'watch_added' and window:find('inspector_tree'):set_selection(watch_id) then
            assert(os.remove(watch_file))
            phase = 'watch_removed'
        elseif phase == 'watch_removed' and not window:find('inspector_tree'):set_selection(watch_id) then
            menu_picks = {{'main_menu', 5, 4}}
            send = {type = 'click', action = 'chat.main_menu'}
            phase = 'logs_empty'
        elseif phase == 'logs_empty' then
            assert(window:find('inspector_description'):get_text() == '本次运行暂无 API 请求')
            log_record = api_log.begin({url = 'http://127.0.0.1:1/v1', model = 'offline', body = 'test-request'})
            phase = 'logs_pending'
        elseif phase == 'logs_pending' and window:find('inspector_tree'):set_selection(tostring(log_record.seq)) then
            assert(window:find('inspector_description'):get_text() == '有请求进行中')
            send = {type = 'select', action = 'chat.inspector_select', node_id = tostring(log_record.seq)}
            phase = 'log_detail'
        elseif phase == 'log_detail' then
            local detail = window:get_edit_text('inspector_detail')
            assert(detail:find('test-request', 1, true) and detail:find('（进行中）', 1, true))
            api_log.fail(log_record, {error = 'test-http-failure'})
            phase = 'log_finished'
        elseif phase == 'log_finished' and window:get_edit_text('inspector_detail'):find('test-http-failure', 1, true) then
            print('XUI_NATIVE_LAYOUT_OFFLINE_CHAT_PASS')
            xthread.stop(0)
        end
        assert(xtimer.now_ms() - started < 10000, 'Native layout chat timed out')
    end,
    __uninit = function()
        if app then app.__uninit() end
        os.remove(watch_file)
        os.remove(models_file)
        for _, item in ipairs(sessions.list(dir)) do os.remove(item.path) end
        os.remove(dir)
    end,
}
