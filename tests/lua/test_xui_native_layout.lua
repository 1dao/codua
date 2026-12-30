package.path = 'scripts/?.lua;' .. package.path

local utils = require('xutils')
local native_view = require('codua_native_view')
local sessions = require('xagent.session.session')
local api_log = require('xagent.llm.api_log')
local common = require('xagent.llm.common')
local fs = dofile('scripts/core/share/xfs.lua')
local dir = 'tmp/xui_native_layout_' .. utils.hex_encode(assert(xnet.random_bytes(8)))
local prompt = '原生界面\n离线测试 🙂'
local image_data = 'iVBORw0KGgoAAAANSUhEUgAAAIAAAABgCAYAAADVenpJAAAAvUlEQVR42u3SQREAAAjDMFShA+F4AiHLowZ6qe055VYm' ..
    'AGAEAAJAAAgAASAABIAAEAACQAAIAAEgAASAABAAAkAACAABIAAEgAAQAAJAAAgAASAABIAAEAACQAAIAAEgAASAABAAAkAACAABIAAEgAAQAA' ..
    'JAAAgAASAABIAAEAACQAAIAAEgAASAABAAAkAACAABIAAEgAAQAAJAAAgAASAABIAAEAACQAAIAABMAMAIAASAABAAAkAACABl9MLVNoIDUr53AAAAAElFTkSuQmCC'
local png = assert(utils.base64_decode(image_data))
local paste_queue, transcript_height = {}, nil
local message_image_id, answer_copy_ids, clipboard
local code_background
local partial, final = '已显示的片段', '完整回复 **粗体**\n\n```lua\nreturn 1\n```'
local history_first = '上一轮回答'
local history_progress = '先检查 **历史记录**。'
local selection_color = '#69BFA1C0'
local app, window, turn, send, activity, button, models
local calls, phase, started = 0, 'sidebar_collapsed', xtimer.now_ms()
local last_phase, last_progress = phase, started
local sidebar_width
local menu_picks = {}
local palette_opened = false
local watch_file = dir .. '/监控文件🙂.txt'
local drop_image_file = dir .. '/drop-fixture.png'
local models_file = dir .. '/models.json'
local mcp_file = dir .. '/mcp.json'
local history_workspace = dir .. '/other-project'
local history_id = 'other-project-session'
local watch_id
local log_record, log_session_id
local startup_mcp, last_mcp_workspace
local parallel_a = '保持后台运行的任务 A'
local parallel_b = '新建并行任务 B'
local parallel_jobs, parallel_token, parallel_workspace = {}, nil, nil
local parallel_b_token
local observed_dots = {}
local workspaces = {}
local oauth = require('xagent.auth.login')
local accounts = {chatgpt = require('xagent.auth.chatgpt'), claude = require('xagent.auth.claude')}
local login_pending, opened_browser
local model_visibility = {}

return {
    __tick_ms = 16,
    __thread_handle = dofile('scripts/core/share/xrouter.lua').handle,
    __init = function()
        local xui = require('xui')
        local app_paths = {}
        for _, entry in ipairs(assert(utils.list_dir('.'))) do app_paths[entry.name] = entry end
        assert(app_paths.layout.dir and not app_paths.Makefile.dir)
        assert(not utils.list_dir(dir))
        assert(xui.list_directory == nil)
        local scroll_probe = assert(xui.open(210, 150, 'Scroll panel test'))
        assert(scroll_probe:load_layout([[
            {"type":"panel","id":"page","width":180,"height":120,"flow":"column","scroll":"vertical","gap":8,
              "children":[{"type":"label","id":"heading","height":120,"text":"Settings"},
                          {"type":"edit","id":"field","height":28}]}
        ]]))
        local page, field = assert(scroll_probe:find('page')), assert(scroll_probe:find('field'))
        local position, limit = page:scroll_position()
        assert(position == 0 and limit == 36 and not field:focus())
        assert(page:scroll_to(limit))
        local _, field_y, field_width, field_height = field:bounds()
        assert(field_y == 92 and field_width == 168 and field_height == 28 and field:focus())
        assert(field:set_text('滚动后的原生编辑框') and field:get_text() == '滚动后的原生编辑框')
        assert(scroll_probe:step())
        assert(page:scroll_to(0) and not field:focus())
        scroll_probe:close()
        local probe = assert(xui.open(160, 100, 'Layout file test'))
        local loaded, load_error = probe:load_layout_file(dir .. '/missing.layout.json')
        assert(not loaded and load_error:find('read layout file', 1, true))
        assert(probe:load_layout_file('bin/codua.layout.json'))
        assert(probe:get_edit_text('editor') == '')
        assert(not probe:find('rename'):focus() and not probe:find('inspector_detail'):focus())
        assert(probe:set_splitter_position('divider', 265))
        loaded, load_error = probe:load_layout_file('bin/codua.layout.json')
        assert(not loaded and load_error:find('already has a layout', 1, true))
        local form_result, form_error = probe:show_form({
            title = 'Invalid', accept = 'OK', cancel = 'Cancel', fields = {{label = 'Missing callback'}},
        })
        assert(not form_result and form_error:find('Invalid form', 1, true))
        probe:close()
        local palette_test = assert(xui.open(160, 100, 'Layout theme test'))
        assert(palette_test:load_layout([[
            {"type":"panel","id":"root","theme":"surface","left":0,"right":0,"top":0,"bottom":0,"children":[
              {"type":"label","id":"heading","theme":"heading"},
              {"type":"button","id":"button","theme":"action"},
              {"type":"edit","id":"field","theme":"input"}
            ]}
        ]]))
        local styled, theme_error = palette_test:apply_layout_styles({{name = 'surface', color = '#203040'}})
        assert(not styled and theme_error:find('action', 1, true))
        local styles = {
            {name = 'surface', color = '#20304080', radius = 7, frame = {width = 1, color = '#104080'}},
            {name = 'action', button = {normal = '#335577'}, radius = 0},
            {name = 'heading', color = '#FFFFFF', text_size = 16},
            {name = 'input', edit = {background = '#203040', text = '#DDEEFF'}},
        }
        assert(palette_test:apply_layout_styles(styles))
        assert(palette_test:step())
        styles[1].color = '#00000000'
        assert(palette_test:apply_layout_styles(styles))
        assert(palette_test:step())
        assert(palette_test:apply_layout_styles({
            {name = 'surface', color = '#203040'},
            {name = 'action', button = {normal = '#335577'}},
            {name = 'heading', color = '#FFFFFF'},
            {name = 'input', edit = {background = '#101020', text = '#DDEEFF'}},
        }))
        palette_test:close()
        local get_config = utils.get_config
        utils.get_config = function(name, ...)
            if name == 'XUI_FRONTEND' then return 'layout' end
            if name == 'XUI_HISTORY_DIR' then return dir end
            if name == 'XUI_SELF_TEST' then return '' end
            if name == 'XUI_TEXT_SELECTION_COLOR' then return selection_color end
            return get_config(name, ...)
        end
        local config = require('xagent.config')
        for _, account in pairs(accounts) do
            local credential
            account.set_storage({
                load = function() return credential end,
                save = function(value) credential = value; return true end,
            })
        end
        local function finish_login()
            local pending = assert(login_pending)
            local credential = {account_id = 'fixture', access_token = 'fixture-oauth'}
            local account = pending.auth
            account.set_storage({
                load = function() return credential end,
                save = function(value) credential = value; return true end,
            })
            login_pending = nil
            pending.on_done(true)
        end
        oauth.start = function(options)
            assert(not login_pending and options.proxy == nil)
            assert(options.make_default == (options.auth == accounts.chatgpt))
            login_pending = options
            return 'https://example.invalid/' .. options.auth.label
        end
        oauth.running = function(auth) return login_pending ~= nil and (not auth or login_pending.auth == auth) end
        oauth.cancel = function() login_pending = nil end
        oauth.tick = function()
            if phase == 'chatgpt_callback' then finish_login() end
        end
        oauth.finish = function(code)
            assert(login_pending.auth == accounts.claude and code == 'fixture#state')
            finish_login()
        end
        require('xagent.ui.open_url').open = function(url)
            opened_browser = url
            return true
        end
        config.models_file = function() return models_file end
        config.load_profiles = function()
            local profiles = {{name = '离线模型', model = 'offline', api_key = 'fixture',
                key = 'cfg', base_url = 'http://127.0.0.1:1/v1', api_format = 'openai'}}
            for i, profile in ipairs(config.load_user_models()) do
                profile.source, profile.json_index, profile.name_own = 'json', i, profile.name
                if profile.base_url == accounts.chatgpt.endpoint then profile.auth_type = 'chatgpt' end
                profiles[#profiles + 1] = profile
            end
            return profiles
        end
        local function show_form(_, form, save)
            if form.accept == '提交授权码' then
                assert(phase == 'claude_login' and form.fields[1].password)
                assert(opened_browser == 'https://example.invalid/Claude')
                assert(save({'incomplete'}))
                assert(not save({' fixture#state '}))
                return 'accepted'
            elseif form.title == '设置 Token' then
                assert(phase == 'model_token' and form.fields[1].password and form.fields[1].value == '')
                assert(not save({'fixture-key'}))
                return 'accepted'
            elseif form.accept == '删除模型' or form.accept == '退出登录' then
                assert(phase == 'model_delete' or phase == 'claude_logout')
                assert(#form.fields == 0)
                return 'accepted'
            end
            local values = {}
            for i, field in ipairs(form.fields) do values[i] = field.value end
            assert(#form.fields == 5 and form.fields[5].password and values[5] == '')
            assert(form.fields[2].options[1].value == 'http')
            if phase == 'mcp_add' then
                assert(not form.alternate and values[2] == 'http')
                assert(save({'fixture_mcp', 'http', '', '[]', ''}))
                assert(not save({'fixture_mcp', 'http', 'http://127.0.0.1:1/mcp', '[]', ''}))
                return 'accepted'
            end
            assert(phase == 'mcp_delete' and form.confirm_alternate and values[1] == 'fixture_mcp')
            return 'alternate'
        end

        require('xagent.mcp.bootstrap').bootstrap = function(cwd, opts)
            workspaces[cwd] = opts.connections
            if not startup_mcp then startup_mcp = cwd end
            last_mcp_workspace = cwd
            return {}
        end
        local mcp_config = require('xagent.mcp.config')
        mcp_config.user_file = function() return mcp_file end
        dofile('tests/lua/xui_offline.lua')
        require('xagent.core.loop').run = function(opts)
            assert(opts.cfg.model == 'offline')
            if phase == 'quota_error' or phase == 'rate_limit_error' then
                local body = phase == 'quota_error' and
                    '{"code":"Throttling.AllocationQuota","message":"Your token-plan 1-month quota has been exhausted. The quota will reset at 12-11 16:00:00 UTC."}'
                    or '{"error":{"message":"Requests rate limit exceeded for fixture"}}'
                opts.on_event({type = 'error', error = common.format_http_error(429, body)})
                return {stop_reason = 'error', usage = {}}
            end
            local content = opts.messages[#opts.messages].content
            if content == parallel_a or content == parallel_b then
                parallel_jobs[content] = {thread = coroutine.running(), opts = opts}
            elseif calls == 0 then
                assert(content == prompt)
                assert(opts.ctx.confirm({name = 'Read', input = {path = 'sample.lua'}}))
                assert(not opts.ctx.confirm({name = 'Write', input = {path = 'sample.lua'}}))
            elseif calls == 1 then
                assert(opts.ctx.confirm({name = 'Write', input = {path = 'sample.lua'}}))
                local tool = assert(opts.ctx.tool_registry.find('AskUserQuestion'))
                local result = tool.call({questions = {
                    {id = 'one', question = '请选择一种编程语言', options = {
                        {label = 'C++', description = '系统开发'},
                        {label = 'Go', description = '后端服务'},
                        {label = 'Rust', description = '内存安全'},
                        {label = 'Lua', description = '嵌入式脚本'},
                    }},
                    {id = 'many', question = '多选', multi_select = true, options = {{label = 'X'}, {label = 'Y'}}},
                    {id = 'note', question = '说明'},
                    {id = 'last', question = '其他'},
                }}, opts.ctx)
                local answers = assert(utils.json_unpack(result.content)).answers
                assert(answers.one.selected[1] == 'Lua' and #answers.many.selected == 2)
                assert(answers.many.text == '补充' and answers.note.text == '123' and answers.last.skipped)
                assert(#content == 1 and content[1].type == 'image')
                assert(content[1].source.media_type == 'image/png' and content[1].source.data == image_data)
            else
                assert(content == prompt and #opts.messages == 1)
                assert(opts.ctx.cwd == utils.cwd() .. '/' .. history_workspace)
            end
            calls = calls + 1
            opts.on_event({type = 'text', text = partial})
            turn = coroutine.running()
            coroutine.yield()
            if content == parallel_a then
                local reply = opts.ctx.request_user_input({questions = {{id = 'draft', question = '保留草稿？', options = {}}}})
                assert(reply.cancelled)
                coroutine.yield()
            end
            local response = {role = 'assistant', content = final}
            opts.messages[#opts.messages + 1] = response
            opts.on_event({type = 'assistant', message = response})
            local usage = {}
            if content == parallel_a then
                usage = {input_tokens = 60, cache_creation_input_tokens = 40, cache_read_input_tokens = 300}
            elseif content == parallel_b then
                usage = {input_tokens = 120}
            end
            return {stop_reason = 'end_turn', usage = usage}
        end
        local open = native_view.open
        native_view.open = function(theme, restore_theme)
            assert(restore_theme)
            local set_theme, effective_theme
            window, set_theme, effective_theme = open(theme)
            assert(window, set_theme)
            return setmetatable({
                find = function(_, id)
                    local widget = window:find(id)
                    if id:match('^model_.*_controls$') then
                        return {set_visible = function(_, visible)
                            model_visibility[id] = visible
                            return widget:set_visible(visible)
                        end}
                    end
                    if id ~= 'transcript' then return widget end
                    return setmetatable({
                        set_rich_nodes = function(_, rows, mode)
                            message_image_id, answer_copy_ids = nil, {}
                            local previous_action = 0
                            for index, row in ipairs(rows) do
                                if row.image then message_image_id = row.id end
                                if row.kind == 'code' then code_background = row.background end
                                if row.kind == 'copy_action' then
                                    assert(row.label == '')
                                    local group = assert(row.action_group, 'Missing transcript action group')
                                    assert(group > previous_action and group < index, 'Invalid transcript action group')
                                    for member = group, index do
                                        assert(rows[member].action_group == group, 'Incorrect transcript action group')
                                    end
                                    previous_action = index
                                    answer_copy_ids[#answer_copy_ids + 1] = row.id
                                end
                            end
                            return widget:set_rich_nodes(rows, mode)
                        end,
                    }, {__index = function(_, key)
                        return function(_, ...) return widget[key](widget, ...) end
                    end})
                end,
                show_form = show_form,
                set_clipboard = function(_, value) clipboard = value; return true end,
                select_folder = function() return utils.cwd() .. '/' .. dir end,
                popup_menu_at = function(_, items, anchor, alignment)
                    local pick = assert(table.remove(menu_picks, 1))
                    assert(anchor == pick[1] and alignment == 'right' and #items == pick[2])
                    if anchor == 'actions' and #items == 5 then assert(items[3] == 'API 请求记录') end
                    if pick[4] then assert(items[pick[4]].checked) end
                    return pick[3]
                end,
                push_shortcuts = function(_, focus)
                    -- The transcript above is wrapped to inspect rendered rows.
                    return window:push_shortcuts(type(focus) == 'table' and window:find('transcript') or focus)
                end,
                take_image_paste = function(_, id)
                    return table.remove(paste_queue, 1) or window:take_image_paste(id)
                end,
                poll_event = function()
                    local event = send
                    send = nil
                    return event or window:poll_event()
                end,
            }, {__index = function(_, key)
                return function(_, ...) return window[key](window, ...) end
            end}), function(theme_name, save_theme)
                if theme_name then
                    assert(save_theme)
                    return set_theme(theme_name)
                end
                palette_opened = true
                return true
            end, effective_theme
        end
        local workspace = require('xagent.ui.workspace_directory')
        workspace.load_last = utils.cwd
        workspace.save_last = function() end
        app = dofile('scripts/xagent/xui.lua')
        local list_sessions = sessions.list
        sessions.list = function()
            return {
                {id = 'fixture-double', title = '重复分隔符', cwd = 'C://fixture/codua'},
                {id = 'fixture-normal', title = '单个分隔符', cwd = 'c:/fixture/codua'},
            }
        end
        app.__init()
        assert(startup_mcp == utils.cwd())
        sessions.list = list_sessions
        local history = assert(window:find('history'))
        assert(history:set_selection('workspace:' .. utils.hex_encode('sc:/fixture/codua'):lower()))
        assert(not history:set_selection('workspace:' .. utils.hex_encode('sc://fixture/codua'):lower()))
        assert(history:set_selection(utils.hex_encode('sfixture-double'):lower()))
        assert(history:set_selection(utils.hex_encode('sfixture-normal'):lower()))
        assert(history:set_selection(nil))
        models = assert(window:find('models'))
        activity = assert(window:find('activity'))
        button = assert(window:find('send'))
        assert(models:get_value() == 1)
        assert(window:find('main_menu'):get_text() == '⋮')
        assert(window:find('actions'):get_text() == '⋮')
        local workspace_x, workspace_y, workspace_width, workspace_height = window:find('workspace'):bounds()
        local new_button = assert(window:find('new_session'))
        local new_x, new_y, new_width, new_height = new_button:bounds()
        assert(new_button:get_text() == '+')
        assert(new_y == workspace_y and new_height == workspace_height)
        assert(workspace_x + workspace_width < new_x and new_x + new_width < window:find('readiness'):bounds())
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
        local now = xtimer.now_ms()
        if phase ~= last_phase then last_phase, last_progress = phase, now end
        assert(now - last_progress < 12000 and now - started < 60000, 'Native layout chat timed out in ' .. phase)
        app.__update()
        local status = assert(activity:get_text())
        if phase == 'sidebar_collapsed' then
            assert(window:get_theme().tree.text_selection == selection_color)
            local x, _, width = window:find('conversation'):bounds()
            assert(x == 0 and width == window:size())
            assert(not window:find('search'):focus())
            send = {type = 'click', id = 'show_sidebar', action = 'chat.show_sidebar'}
            phase = 'sidebar_expanded'
        elseif phase == 'sidebar_expanded' then
            local _, _, width = window:find('sidebar'):bounds()
            assert(width == sidebar_width)
            assert(window:find('conversation'):bounds() == sidebar_width + 8)
            local search_x, search_y, search_width = window:find('show_history_search'):bounds()
            local collapse_x, collapse_y, collapse_width = window:find('collapse_sidebar'):bounds()
            local _, caption_y = window:find('caption'):bounds()
            assert(collapse_y == search_y and search_y == caption_y)
            assert(search_x + search_width < collapse_x and collapse_x + collapse_width == width - 12)
            assert(window:find('collapse_sidebar'):get_text() == '▾')
            assert(not window:find('search'):focus())
            send = {type = 'click', id = 'start_project', action = 'chat.start_project'}
            phase = 'starter'
        elseif phase == 'starter' then
            assert(window:get_edit_text('editor') == '请介绍当前项目的结构、主要模块和运行方式。')
            local content_x, _, content_width = window:find('conversation_content'):bounds()
            local row_x, _, row_width = window:find('welcome_actions'):bounds()
            assert(math.abs(row_x + row_width / 2 - content_x - content_width / 2) < 1)
            local editor = window:find('editor')
            assert(editor:set_text('草稿'))
            assert(editor:set_edit_selection(#'草稿', #'草稿'))
            send = {type = 'file_drag_enter'}
            phase = 'file_drag_entered'
        elseif phase == 'file_drag_entered' then
            assert(window:find('attach'):get_text() == '↓')
            send = {type = 'file_drop', path = utils.cwd() .. '/docs/示例 file.txt'}
            phase = 'file_referenced'
        elseif phase == 'file_referenced' then
            assert(window:get_edit_text('editor') == '草稿 @"docs/示例 file.txt" ')
            send = {type = 'file_drag_leave'}
            phase = 'file_drag_left'
        elseif phase == 'file_drag_left' then
            assert(window:find('attach'):get_text() == '+')
            fs.mkdirp(dir)
            assert(fs.write_file(drop_image_file, png))
            send = {type = 'file_drop', path = utils.cwd() .. '/' .. drop_image_file}
            phase = 'image_dropped'
        elseif phase == 'image_dropped' then
            assert(window:find('image_remove_1'):focus())
            assert(window:get_edit_text('editor') == '草稿 @"docs/示例 file.txt" ')
            send = {type = 'click', action = 'chat.remove_image_1'}
            phase = 'dropped_image_removed'
        elseif phase == 'dropped_image_removed' then
            assert(window:find('composer_mode'):get_value() == 2)
            assert(window:find('composer_mode'):set_value(1))
            assert(not window:find('image_remove_1'):focus())
            assert(window:set_edit_text('editor', prompt))
            send = {type = 'click', id = 'send', action = 'chat.send'}
            phase = 'ask_read'
        elseif phase == 'ask_read' and window:find('card_title'):get_text():find('Read') then
            local px, py, pw, ph = window:find('interaction'):bounds()
            local cx, cy, cw = window:find('composer'):bounds()
            assert(px == cx and pw == cw and py + ph < cy)
            local _, ty, _, th = window:find('composer_toolbar'):bounds()
            for _, id in ipairs({'attach', 'composer_mode', 'composer_hint', 'models', 'send'}) do
                local _, y, _, h = window:find(id):bounds()
                assert(y + h / 2 == ty + th / 2, id)
            end
            send = {type = 'click', action = 'card.back'}
            phase = 'expanded'
        elseif phase == 'expanded' then
            assert(window:find('card_back'):get_text() == '收起参数')
            send = {type = 'click', action = 'card.send'}
            phase = 'ask_write'
        elseif phase == 'ask_write' and window:find('card_title'):get_text():find('Write') then
            send = {type = 'click', action = 'card.skip'}
            phase = 'stream'
        elseif phase == 'stream' and status == '正在生成…' then
            assert(window:find('composer_mode'):set_value(2))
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
            local _, _, _, height = window:find('transcript_frame'):bounds()
            transcript_height = height
            paste_queue = {png, png}
            phase = 'image_draft'
        elseif phase == 'image_draft' then
            local _, _, width, height = window:find('image_preview_2'):image_bounds()
            assert(width == 52 and height == 39)
            local _, _, _, viewport = window:find('transcript_frame'):bounds()
            assert(viewport < transcript_height)
            send = {type = 'click', action = 'chat.open_draft_image_2'}
            phase = 'draft_image_viewer'
        elseif phase == 'draft_image_viewer' then
            local _, _, width, height = window:find('image_viewer_picture'):image_bounds()
            assert(width > 128 and math.abs(width / height - 4 / 3) < 0.001)
            assert(window:find('image_viewer_close'):has_focus())
            send = {type = 'shortcut', action = 'chat.close_image'}
            phase = 'draft_image_closed'
        elseif phase == 'draft_image_closed' then
            assert(window:find('editor'):has_focus())
            send = {type = 'click', action = 'chat.remove_image_1'}
            phase = 'image_removed'
        elseif phase == 'image_removed' then
            assert(window:get_edit_text('editor') == '')
            send = {type = 'shortcut', action = 'send_prompt'}
            phase = 'question'
        elseif phase == 'question' and window:find('card_title'):get_text():find('1/4') then
            local options = window:find('card_options')
            assert(not options:focus())
            local _, _, _, height = window:find('interaction'):bounds()
            assert(height <= 270)
            local _, overflow = options:scroll_position()
            assert(overflow == 0)
            send = {type = 'select', action = 'card.choose', node_id = '4'}
            phase = 'multi'
        elseif phase == 'multi' then
            assert(window:find('card_title'):get_text():find('2/4'))
            send = {type = 'shortcut', action = 'card.pick1'}
            phase = 'multi_second'
        elseif phase == 'multi_second' then
            send = {type = 'select', action = 'card.choose', node_id = '2'}
            phase = 'multi_send'
        elseif phase == 'multi_send' then
            assert(window:set_edit_text('card_reply', '补充'))
            send = {type = 'click', action = 'card.send'}
            phase = 'previous'
        elseif phase == 'previous' then
            send = {type = 'click', action = 'card.back'}
            phase = 'check_draft'
        elseif phase == 'check_draft' then
            assert(window:get_edit_text('card_reply') == '补充')
            send = {type = 'click', action = 'card.send'}
            phase = 'free_text'
        elseif phase == 'free_text' then
            assert(window:set_edit_text('card_reply', '123'))
            send = {type = 'shortcut', action = 'card.enter'}
            phase = 'skip'
        elseif phase == 'skip' then
            send = {type = 'click', action = 'card.skip'}
            phase = 'complete'
        elseif phase == 'complete' and status == '正在生成…' then
            assert(coroutine.resume(turn))
            assert(calls == 2 and activity:get_text() == '回复完成。')
            assert(models:is_enabled())
            local items = sessions.list(dir)
            assert(#items == 1)
            local saved = assert(sessions.load(items[1].path))
            assert(saved.transcript[#saved.transcript].content == final)
            local archived = saved.transcript[#saved.transcript - 1].content
            assert(archived[1].type == 'image' and archived[1].source.data == image_data)
            assert(saved.messages[#saved.messages - 1].content[1].text == sessions.IMAGE_RESUME_HINT)
            local raw = assert(fs.read_file(items[1].path))
            local start = assert(raw:find(image_data, 1, true))
            assert(not raw:find(image_data, start + #image_data, true))
            assert(window:find('history'):get_selection())
            send = {type = 'select', action = 'chat.open_message_image', node_id = assert(answer_copy_ids[#answer_copy_ids])}
            phase = 'answer_copied'
        elseif phase == 'answer_copied' then
            assert(clipboard == '[图片]\n\n' .. final)
            assert(activity:get_text() == '已复制本轮对话。')
            send = {type = 'select', action = 'chat.open_message_image', node_id = assert(message_image_id)}
            phase = 'message_image_viewer'
        elseif phase == 'message_image_viewer' then
            assert(window:find('image_viewer_close'):has_focus())
            send = {type = 'click', action = 'chat.close_image'}
            phase = 'message_image_closed'
        elseif phase == 'message_image_closed' then
            assert(window:find('transcript'):has_focus())
            send = {type = 'click', id = 'show_history_search', action = 'chat.show_history_search'}
            phase = 'search_open'
        elseif phase == 'search_open' then
            assert(window:find('search'):has_focus())
            assert(window:find('search'):set_text('no-match-for-fixture'))
            send = {type = 'change', id = 'search', text = 'no-match-for-fixture'}
            phase = 'filtered'
        elseif phase == 'filtered' then
            assert(window:find('history'):get_selection() == nil)
            assert(window:find('editor'):focus())
            phase = 'search_hidden'
        elseif phase == 'search_hidden' then
            assert(not window:find('search'):focus())
            assert(window:find('history'):get_selection() == nil)
            assert(window:find('caption'):get_text() == '历史会话 · 已筛选')
            send = {type = 'click', id = 'show_history_search', action = 'chat.show_history_search'}
            phase = 'search_reopened'
        elseif phase == 'search_reopened' then
            assert(window:find('search'):has_focus())
            assert(window:find('search'):get_text() == 'no-match-for-fixture')
            assert(window:find('search'):set_text(''))
            send = {type = 'change', id = 'search', text = ''}
            phase = 'unfiltered'
        elseif phase == 'unfiltered' then
            assert(window:find('history'):get_selection())
            send = {type = 'click', action = 'chat.collapse_sidebar'}
            phase = 'sessions_collapsed'
        elseif phase == 'sessions_collapsed' then
            local _, _, width = window:find('sidebar'):bounds()
            assert(width == sidebar_width and window:find('collapse_sidebar'):get_text() == '▸')
            send = {type = 'click', action = 'chat.collapse_sidebar'}
            phase = 'sessions_expanded'
        elseif phase == 'sessions_expanded' then
            local _, _, width = window:find('sidebar'):bounds()
            assert(width == sidebar_width and window:find('collapse_sidebar'):get_text() == '▾')
            menu_picks = {{'main_menu', 4, 2}}
            send = {type = 'click', action = 'chat.main_menu'}
            phase = 'models'
        elseif phase == 'models' then
            assert(window:find('inspector_title'):get_text() == '模型设置')
            local add_x, _, add_width = window:find('inspector_add'):bounds()
            local close_x = window:find('inspector_close'):bounds()
            assert(close_x - add_x - add_width == 4)
            local ix = window:find('inspector'):bounds()
            local content = window:find('conversation_content')
            local x, _, width = content:bounds()
            assert(x + width <= ix)
            assert(window:set_splitter_position('divider', sidebar_width + 16))
            local moved_x, _, moved_width = content:bounds()
            assert(moved_x == x + 16 and moved_width == width - 16)
            assert(window:set_splitter_position('divider', sidebar_width))
            send = {type = 'select', action = 'chat.inspector_select', node_id = '1'}
            phase = 'model_cancel'
        elseif phase == 'model_cancel' then
            assert(window:get_edit_text('model_id') == 'offline')
            assert(window:find('model_auth'):get_value() == 1 and not model_visibility.model_oauth_controls)
            send = {type = 'click', action = 'model.cancel'}
            phase = 'model_new'
        elseif phase == 'model_new' then
            assert(not fs.read_file(models_file))
            send = {type = 'click', action = 'chat.inspector_add'}
            phase = 'model_validate'
        elseif phase == 'model_validate' then
            assert(window:find('model_auth'):get_value() == 1 and not model_visibility.model_oauth_controls)
            send = {type = 'click', action = 'model.save'}
            phase = 'model_invalid'
        elseif phase == 'model_invalid' then
            assert(window:find('model_status'):get_text():find('模型名称', 1, true))
            assert(window:set_edit_text('model_name', '测试模型'))
            assert(window:set_edit_text('model_url', ' http://127.0.0.1:1/v1 '))
            assert(window:set_edit_text('model_id', ' test-model '))
            assert(window:set_edit_text('model_proxy', 'http://user:fixture-pass@localhost:8080'))
            send = {type = 'click', action = 'model.token'}
            phase = 'model_token'
        elseif phase == 'model_token' then
            assert(window:find('model_token'):get_text():find('已设置', 1, true))
            send = {type = 'click', action = 'model.save'}
            phase = 'model_add'
        elseif phase == 'model_add' then
            assert(models:get_value() == 2)
            send = {type = 'select', action = 'chat.inspector_select', node_id = '2'}
            phase = 'model_edit_open'
        elseif phase == 'model_edit_open' then
            assert(window:get_edit_text('model_proxy') == 'http://user:***@localhost:8080')
            assert(window:set_edit_text('model_name', '改名') and window:set_edit_text('model_id', 'edited-model'))
            send = {type = 'click', action = 'model.save'}
            phase = 'model_edit'
        elseif phase == 'model_edit' then
            local saved = assert(require('xagent.config').load_user_models()[1])
            assert(saved.name == '改名' and saved.model == 'edited-model' and saved.api_key == 'fixture-key')
            assert(saved.proxy_own == 'http://user:fixture-pass@localhost:8080')
            assert(models:get_value() == 2)
            send = {type = 'select', action = 'chat.inspector_select', node_id = '2'}
            phase = 'model_delete_open'
        elseif phase == 'model_delete_open' then
            send = {type = 'click', action = 'model.alternate'}
            phase = 'model_delete'
        elseif phase == 'model_delete' then
            assert(#require('xagent.config').load_user_models() == 0 and models:get_value() == 1)
            assert(window:find('inspector_description'):get_text() == '')
            local _, y = window:find('inspector'):bounds()
            local _, tree_y = window:find('inspector_tree'):bounds()
            assert(tree_y == y + 40)
            assert(not window:find('inspector_refresh'):focus())
            send = {type = 'click', action = 'chat.inspector_add'}
            phase = 'oauth_open'
        elseif phase == 'oauth_open' then
            assert(not model_visibility.model_oauth_controls and model_visibility.model_token_controls)
            assert(window:set_edit_text('model_url', 'https://example.invalid/v1'))
            assert(window:set_edit_text('model_name', '保留名称'))
            assert(window:set_edit_text('model_id', 'ChatGPT-model'))
            assert(window:set_edit_text('model_proxy', 'direct'))
            send = {type = 'change', id = 'model_auth', value = 2}
            phase = 'chatgpt_selected'
        elseif phase == 'chatgpt_selected' then
            assert(window:get_edit_text('model_url') == accounts.chatgpt.endpoint)
            assert(window:get_edit_text('model_name') == '保留名称')
            assert(model_visibility.model_oauth_controls and not model_visibility.model_token_controls)
            assert(window:find('model_login'):get_text() == '登录 ChatGPT')
            send = {type = 'change', id = 'model_auth', value = 1}
            phase = 'auth_token_again'
        elseif phase == 'auth_token_again' then
            assert(window:get_edit_text('model_url') == 'https://example.invalid/v1')
            assert(not model_visibility.model_oauth_controls)
            send = {type = 'change', id = 'model_auth', value = 2}
            phase = 'chatgpt_ready'
        elseif phase == 'chatgpt_ready' then
            send = {type = 'click', action = 'model.login'}
            phase = 'chatgpt_login'
        elseif phase == 'chatgpt_login' then
            assert(oauth.running(accounts.chatgpt) and opened_browser == 'https://example.invalid/ChatGPT')
            phase = 'chatgpt_callback'
        elseif phase == 'chatgpt_callback' then
            assert(not oauth.running() and accounts.chatgpt.account())
            assert(window:find('model_status'):get_text() == 'ChatGPT 已登录')
            send = {type = 'click', action = 'model.save'}
            phase = 'chatgpt_add'
        elseif phase == 'chatgpt_add' then
            local model = assert(require('xagent.config').load_user_models()[1])
            assert(model.base_url == accounts.chatgpt.endpoint and model.api_format == 'responses' and not model.api_key)
            assert(model.name == '保留名称' and model.model == 'ChatGPT-model')
            send = {type = 'click', action = 'chat.inspector_add'}
            phase = 'claude_open'
        elseif phase == 'claude_open' then
            assert(window:find('model_auth'):get_value() == 1)
            send = {type = 'change', id = 'model_auth', value = 3}
            phase = 'claude_selected'
        elseif phase == 'claude_selected' then
            assert(window:find('model_login'):get_text() == '登录 Claude' and not model_visibility.model_token_controls)
            assert(window:set_edit_text('model_id', 'Claude-model'))
            assert(window:set_edit_text('model_proxy', 'direct'))
            send = {type = 'click', action = 'model.login'}
            phase = 'claude_login'
        elseif phase == 'claude_login' then
            assert(not oauth.running() and accounts.claude.account())
            send = {type = 'click', action = 'model.save'}
            phase = 'claude_add'
        elseif phase == 'claude_add' then
            local model = assert(require('xagent.config').load_user_models()[2])
            assert(model.base_url == accounts.claude.endpoint and model.api_format == 'anthropic')
            assert(model.auth_type == 'claude' and not model.api_key)
            send = {type = 'select', action = 'chat.inspector_select', node_id = '3'}
            phase = 'claude_edit'
        elseif phase == 'claude_edit' then
            assert(window:find('model_auth'):get_value() == 3)
            assert(window:find('model_logout'):get_text() == '退出 Claude')
            send = {type = 'click', action = 'model.logout'}
            phase = 'claude_logout'
        elseif phase == 'claude_logout' then
            assert(not accounts.claude.account() and accounts.chatgpt.account())
            assert(window:find('model_status'):get_text() == 'Claude 已退出。')
            send = {type = 'click', action = 'model.cancel'}
            phase = 'oauth_closed'
        elseif phase == 'oauth_closed' then
            assert(models:set_value(1))
            send = {type = 'change', id = 'models', value = 1}
            phase = 'oauth_done'

        elseif phase == 'oauth_done' then
            menu_picks = {{'main_menu', 4, 3}}
            send = {type = 'click', action = 'chat.main_menu'}
            phase = 'mcp_catalog'
        elseif phase == 'mcp_catalog' then
            assert(window:find('inspector_title'):get_text() == 'MCP 服务器')
            assert(window:find('inspector_add'):get_text() == '+')
            local x, _, width = window:find('inspector_add'):bounds()
            local refresh_x, _, refresh_width = window:find('inspector_refresh'):bounds()
            assert(width == refresh_width and x + width <= refresh_x)
            assert(not window:find('inspector_action'):focus())
            send = {type = 'click', action = 'chat.inspector_add'}
            phase = 'mcp_add'
        elseif phase == 'mcp_add' then
            local tree = window:find('inspector_tree')
            assert(tree:set_selection('mcp:fixture_mcp'))
            local _, label = tree:get_selection()
            assert(label:match('^fixture_mcp · http · 0 工具'))
            send = {type = 'click', action = 'chat.inspector_refresh'}
            phase = 'mcp_refresh'
        elseif phase == 'mcp_refresh' then
            assert(window:find('inspector_tree'):get_selection() == 'mcp:fixture_mcp')
            send = {type = 'select', action = 'chat.inspector_select', node_id = 'mcp:fixture_mcp'}
            phase = 'mcp_delete'
        elseif phase == 'mcp_delete' then
            assert(not window:find('inspector_tree'):set_selection('mcp:fixture_mcp'))
            send = {type = 'click', action = 'chat.inspector_close'}
            phase = 'close_inspector'
        elseif phase == 'close_inspector' then
            local ix = window:find('inspector'):bounds()
            local x, _, width = window:find('conversation_content'):bounds()
            assert(x + width > ix)
            menu_picks = {{'main_menu', 4, 4}, {'main_menu', 4, 1}}
            send = {type = 'click', action = 'chat.main_menu'}
            phase = 'theme'
        elseif phase == 'theme' then
            local theme = window:get_theme()
            assert(theme.control.outline == '#685260FF' and theme.tree.selected == '#564151FF')
            assert(theme.tree.text_selection == selection_color)
            assert(code_background == '#382D35')
            menu_picks = {{'main_menu', 4, 4}, {'main_menu', 4, 4, 1}}
            send = {type = 'click', action = 'chat.main_menu'}
            phase = 'palette'
        elseif phase == 'palette' then
            assert(palette_opened and window:get_theme().tree.text_selection == selection_color)
            menu_picks = {{'actions', 5, 2}}
            send = {type = 'click', action = 'chat.actions'}
            phase = 'rename'
        elseif phase == 'rename' then
            assert(window:find('rename'):has_focus())
            assert(window:set_edit_text('rename', '测试菜单重命名'))
            send = {type = 'click', action = 'chat.rename_save'}
            phase = 'pin'
        elseif phase == 'pin' then
            assert(sessions.list(dir)[1].title == '测试菜单重命名')
            menu_picks = {{'actions', 5, 1}}
            send = {type = 'click', action = 'chat.actions'}
            phase = 'delete'
        elseif phase == 'delete' then
            assert(sessions.list(dir)[1].pinned)
            menu_picks = {{'actions', 5, 5}, {'actions', 1, 1}}
            send = {type = 'click', action = 'chat.actions'}
            local create = sessions.new
            sessions.new = function(opts)
                sessions.new = create
                local fresh = create(opts)
                log_session_id = fresh.id
                return fresh
            end
            phase = 'deleted'
        elseif phase == 'deleted' then
            assert(#sessions.list(dir) == 0 and #menu_picks == 0)
            fs.mkdirp(dir)
            menu_picks = {{'main_menu', 4, 1}}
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
            assert(window:find('actions'):is_enabled())
            menu_picks = {{'actions', 1, 1}}
            send = {type = 'click', action = 'chat.actions'}
            phase = 'logs_empty'
        elseif phase == 'logs_empty' then
            assert(window:find('inspector_description'):get_text() == '当前会话暂无 API 请求')
            assert(not window:find('inspector_action'):focus())
            assert(window:find('inspector_refresh'):focus())
            log_record = api_log.begin({session_id = assert(log_session_id), url = 'http://127.0.0.1:1/v1', model = 'offline', body = 'test-request'})
            phase = 'logs_pending'
        elseif phase == 'logs_pending' and window:find('inspector_tree'):set_selection(tostring(log_record.id)) then
            assert(window:find('inspector_description'):get_text() == '有请求进行中')
            send = {type = 'select', action = 'chat.inspector_select', node_id = tostring(log_record.id)}
            phase = 'log_detail'
        elseif phase == 'log_detail' then
            local detail = window:get_edit_text('inspector_detail')
            assert(detail:find('test-request', 1, true) and detail:find('（进行中）', 1, true))
            api_log.fail(log_record, {error = 'test-http-failure'})
            phase = 'log_finished'
        elseif phase == 'log_finished' and window:get_edit_text('inspector_detail'):find('test-http-failure', 1, true) then
            assert(window:find('inspector_action'):get_text() == '返回')
            send = {type = 'click', action = 'chat.inspector_refresh'}
            phase = 'log_refreshed'
        elseif phase == 'log_refreshed' then
            assert(window:get_edit_text('inspector_detail'):find('test-http-failure', 1, true))
            send = {type = 'click', action = 'chat.inspector_action'}
            phase = 'log_back'
        elseif phase == 'log_back' then
            assert(window:find('inspector_tree'):set_selection(tostring(log_record.id)))
            assert(not window:find('inspector_action'):focus())
            send = {type = 'click', action = 'chat.workspace.pick'}
            phase = 'workspace_mcp'
        elseif phase == 'workspace_mcp' then
            assert(last_mcp_workspace == utils.cwd() .. '/' .. dir)
            fs.mkdirp(history_workspace)
            local original = sessions.new({id = history_id, cwd = utils.cwd() .. '/' .. history_workspace})
            original:add_user('历史会话内容')
            original.transcript[#original.transcript + 1] = {role = 'assistant', content = history_first}
            original:add_user({
                {type = 'text', text = '继续检查'},
                {type = 'text', text = '<system-reminder>隐藏提示</system-reminder>'},
            })
            original.transcript[#original.transcript + 1] = {role = 'assistant', content = {
                {type = 'text', text = history_progress},
                {type = 'tool_use', id = 'call_1', name = 'read', input = {path = 'fixture.txt'}},
            }}
            original.transcript[#original.transcript + 1] = {role = 'user', content = {
                {type = 'tool_result', tool_use_id = 'call_1', content = '工具输出'},
            }}
            original.transcript[#original.transcript + 1] = {role = 'assistant', content = final}
            assert(original:save(dir))
            -- Reload history from disk as on startup, without reusing the last folder selection.
            app.__uninit()
            app = dofile('scripts/xagent/xui.lua')
            app.__init()
            activity = assert(window:find('activity'))
            assert(window:find('workspace'):get_text() ~= 'other-project')
            send = {type = 'select', action = 'chat.history.open',
                node_id = utils.hex_encode('s' .. history_id):lower()}
            phase = 'history_workspace'
        elseif phase == 'history_workspace' then
            assert(window:find('workspace'):get_text() == 'other-project')
            send = {type = 'select', action = 'chat.open_message_image', node_id = assert(answer_copy_ids[#answer_copy_ids])}
            phase = 'history_answer_copied'
        elseif phase == 'history_answer_copied' then
            local expected = table.concat({
                '继续检查', history_progress, 'read  fixture.txt', '工具输出', final,
            }, '\n\n')
            assert(clipboard == expected, 'Copy omitted visible content in the turn')
            assert(#answer_copy_ids == 2)
            send = {type = 'select', action = 'chat.open_message_image', node_id = answer_copy_ids[1]}
            phase = 'history_first_answer_copied'
        elseif phase == 'history_first_answer_copied' then
            assert(clipboard == '历史会话内容\n\n' .. history_first)
            send = {type = 'click', id = 'show_sidebar', action = 'chat.show_sidebar'}
            phase = 'new_with_sidebar_collapsed'
        elseif phase == 'new_with_sidebar_collapsed' then
            assert(window:find('conversation'):bounds() == 0)
            send = {type = 'click', id = 'new_session', action = 'chat.chat_tab'}
            phase = 'new_in_history_workspace'
        elseif phase == 'new_in_history_workspace' then
            assert(window:find('workspace'):get_text() == 'other-project', 'New chat lost the active workspace')
            assert(window:set_edit_text('editor', prompt))
            send = {type = 'click', action = 'chat.send'}
            phase = 'save_in_history_workspace'
        elseif phase == 'save_in_history_workspace' and status == '正在生成…' then
            assert(coroutine.resume(turn))
            local items = sessions.list(dir)
            assert(#items == 2 and calls == 3)
            for _, item in ipairs(items) do
                local saved = assert(sessions.load(item.path))
                assert(saved.cwd == utils.cwd() .. '/' .. history_workspace)
                local expected = item.id == history_id and '历史会话内容' or prompt
                assert(saved.transcript[1].content == expected)
            end
            assert(window:set_edit_text('editor', prompt))
            send = {type = 'click', action = 'chat.send'}
            phase = 'quota_error'
        elseif phase == 'quota_error' then
            assert(status == '模型服务额度已用尽。 HTTP 429: Your token-plan 1-month quota has been exhausted. The quota will reset at 12-11 16:00:00 UTC.', status)
            assert(window:set_edit_text('editor', prompt))
            send = {type = 'click', action = 'chat.send'}
            phase = 'rate_limit_error'
        elseif phase == 'rate_limit_error' then
            assert(status == '模型请求失败。 HTTP 429: Requests rate limit exceeded for ***', status)
            send = {type = 'click', action = 'chat.show_sidebar'}
            phase = 'parallel_ready'
        elseif phase == 'parallel_ready' then
            send = {type = 'click', action = 'chat.chat_tab'}
            phase = 'parallel_first_new'
        elseif phase == 'parallel_first_new' then
            parallel_workspace = assert(workspaces[utils.cwd() .. '/' .. history_workspace])
            assert(window:set_edit_text('editor', parallel_a))
            send = {type = 'click', action = 'chat.send'}
            phase = 'parallel_a'
        elseif phase == 'parallel_a' and status == '正在生成…' then
            local token, title = window:find('history'):get_selection()
            assert(token and (not parallel_token or token == parallel_token))
            parallel_token = token
            local dots = assert(title:match(' (%.+)$'))
            local previous = observed_dots[#observed_dots]
            if not previous and dots ~= '.' then return end
            if dots ~= previous then
                assert(dots == ({'.', '..', '...', '.'})[#observed_dots + 1])
                observed_dots[#observed_dots + 1] = dots
            end
            if #observed_dots < 4 then return end
            for _, item in ipairs(sessions.list(dir)) do
                assert(utils.hex_encode('s' .. item.id):lower() ~= parallel_token)
            end
            assert(parallel_jobs[parallel_a].opts.ctx.mcp_registry == parallel_workspace)
            assert(coroutine.resume(parallel_jobs[parallel_a].thread))
            phase = 'parallel_card'
        elseif phase == 'parallel_card' and status == '等待你的回答…' then
            assert(window:set_edit_text('card_reply', '会话 A 的回答'))
            send = {type = 'click', action = 'chat.chat_tab'}
            phase = 'parallel_new'
        elseif phase == 'parallel_new' then
            assert(status == '' and window:find('send'):get_text() == '↑')
            assert(window:find('history'):get_selection() == nil)
            assert(not parallel_jobs[parallel_a].opts.should_stop())
            send = {type = 'select', action = 'chat.history.open', node_id = parallel_token}
            phase = 'parallel_reopened'
        elseif phase == 'parallel_reopened' then
            assert(status == '等待你的回答…' and window:find('send'):get_text() == '停止')
            assert(window:get_edit_text('card_reply') == '会话 A 的回答')
            send = {type = 'shortcut', action = 'card.close'}
            phase = 'parallel_cancel_card'
        elseif phase == 'parallel_cancel_card' then
            send = {type = 'click', action = 'chat.workspace.pick'}
            phase = 'parallel_other_workspace'
        elseif phase == 'parallel_other_workspace' then
            assert(status == '' and window:find('workspace'):get_text() ~= 'other-project')
            assert(window:set_edit_text('editor', parallel_b))
            send = {type = 'click', action = 'chat.send'}
            phase = 'parallel_b'
        elseif phase == 'parallel_b' and status == '正在生成…' then
            local a, b = parallel_jobs[parallel_a], parallel_jobs[parallel_b]
            parallel_b_token = assert(window:find('history'):get_selection())
            assert(parallel_b_token ~= parallel_token and b.opts.ctx.mcp_registry ~= parallel_workspace)
            assert(coroutine.status(a.thread) == 'suspended' and coroutine.status(b.thread) == 'suspended')
            assert(not a.opts.should_stop() and not b.opts.should_stop())
            assert(coroutine.resume(a.thread))
            assert(window:find('history'):get_selection() == parallel_b_token)
            assert(activity:get_text() == '正在生成…' and window:find('send'):get_text() == '停止')
            assert(window:find('history'):set_selection(parallel_token))
            local _, label = window:find('history'):get_selection()
            assert(label:match(' ●$'))
            send = {type = 'click', action = 'chat.send'}
            phase = 'parallel_stop_b'
        elseif phase == 'parallel_stop_b' and status:find('正在停止', 1, true) then
            local a, b = parallel_jobs[parallel_a], parallel_jobs[parallel_b]
            assert(not a.opts.should_stop() and b.opts.should_stop())
            assert(coroutine.resume(b.thread))
            assert(activity:get_text() == '已停止。 · 本轮缓存命中 0%')
            assert(window:set_edit_text('editor', 'B 的未发送草稿'))
            send = {type = 'select', action = 'chat.history.open', node_id = parallel_token}
            phase = 'parallel_read_a'
        elseif phase == 'parallel_read_a' then
            local token, label = window:find('history'):get_selection()
            assert(token == parallel_token and not label:find('●', 1, true))
            assert(status == '本轮缓存命中 75%', status)
            local persisted = {}
            for _, item in ipairs(sessions.list(dir)) do
                local saved = assert(sessions.load(item.path))
                persisted[saved.transcript[#saved.transcript - 1].content] = saved.transcript[#saved.transcript].content
            end
            assert(persisted[parallel_a] == final and persisted[parallel_b] == partial)
            assert(window:get_edit_text('editor') == '')
            send = {type = 'select', action = 'chat.history.open', node_id = parallel_b_token}
            phase = 'parallel_draft'
        elseif phase == 'parallel_draft' then
            assert(status == '本轮缓存命中 0%', status)
            assert(window:get_edit_text('editor') == 'B 的未发送草稿')
            print('XUI_NATIVE_LAYOUT_OFFLINE_CHAT_PASS')
            xthread.stop(0)
        end
    end,
    __uninit = function()
        if app then app.__uninit() end
        os.remove(watch_file)
        os.remove(drop_image_file)
        os.remove(models_file)
        os.remove(mcp_file)
        for _, item in ipairs(sessions.list(dir)) do os.remove(item.path) end
        os.remove(history_workspace)
        os.remove(dir)
    end,
}
