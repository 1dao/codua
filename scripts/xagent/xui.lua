-- The xui frontends use the same Codua lifecycle and session state.
package.path = 'scripts/?.lua;' .. package.path

local router = dofile('scripts/core/share/xrouter.lua')
local async = dofile('scripts/core/share/xasync.lua')
local fs = dofile('scripts/core/share/xfs.lua')
local module_path = fs.is_windows and 'tools/?.dll' or 'tools/?.so;xui/bin/lua/?.so'
package.cpath = module_path .. ';' .. package.cpath
local text = dofile('scripts/core/share/xtext.lua')
local xpath = dofile('scripts/core/share/xpath.lua')
local process = require('xagent.proc.subprocess')
local session = require('xagent.session.session')
local config = require('xagent.config')
local oauth_login = require('xagent.auth.login')
local rich_text = require('xagent.ui.xui_rich_text')
local system_prompt = require('xagent.context.system_prompt')
local tokens = require('xagent.context.tokens')
local xutils = require('xutils')
local workspace_directory = require('xagent.ui.workspace_directory')

local window, network_started
local stream_interval_ms = 150

local function label(value, fallback)
    local cleaned = text.valid_utf8(tostring(value or '')):gsub('[%z\1-\31\127]', ' ')
    if not cleaned:find('%S') then return fallback end
    local cut = utf8.offset(cleaned, 241)
    return cut and cleaned:sub(1, cut - 1) .. '…' or cleaned
end

local function request_error_status(err, api_key)
    local heading = '模型请求失败。'
    if type(err) == 'string' and type(api_key) == 'string' and api_key ~= '' then
        err = err:gsub(api_key:gsub('(%W)', '%%%1'), '***')
    end
    local detail = label(type(err) == 'string' and err or nil)
    if not detail then return heading end
    -- HTTP 429 also covers rate limits. Use the provider's explicit quota message.
    if detail:lower():find('quota has been exhausted', 1, true) then
        heading = '模型服务额度已用尽。'
    end
    return heading .. ' ' .. detail
end

local function session_token(id)
    return xutils.hex_encode(type(id):sub(1, 1) .. id):lower()
end

local function history_payload(items, profiles)
    local groups, lookup, by_token = {}, {}, {}
    for _, item in ipairs(items) do
        local id = type(item.id)
        if id == 'string' or id == 'number' then
            local token = session_token(item.id)
            if not by_token[token] then
                local dir = tostring(item.cwd or '')
                if xpath.is_windows then dir = xpath.normalize_windows_separators(dir) end
                dir = dir:gsub('/+$', '')
                local key = dir:lower()
                local group = lookup[key]
                if not group then
                    group = { key = xutils.hex_encode('d' .. key):lower(),
                        title = label(dir:match('([^/]+)$'), '工作区'), pinned = {}, recent = {} }
                    groups[#groups + 1], lookup[key] = group, group
                end
                local title = label(item.title, '未命名会话')
                local flags = item.pinned and 'p' or ''
                local rows = item.pinned and group.pinned or group.recent
                rows[#rows + 1] = 'S\t' .. token .. '\t' .. flags .. '\t' .. title .. '\n'
                by_token[token] = item
            end
        end
    end

    local lines = {'xui-history-2\n'}
    for _, profile in ipairs(profiles or {}) do
        lines[#lines + 1] = 'M\t' .. label(profile.name or profile.model, '模型') .. '\n'
    end
    for _, group in ipairs(groups) do
        lines[#lines + 1] = 'G\t' .. group.key .. '\t' .. group.title .. '\n'
        lines[#lines + 1] = table.concat(group.pinned)
        lines[#lines + 1] = table.concat(group.recent)
    end
    return table.concat(lines), by_token
end

local roles = {user = '你', assistant = '助手', tool = '工具', system = '系统', error = '错误'}
local markdown_previews = setmetatable({}, {__mode = 'k'})

local function escape_preview(value)
    return (value:gsub('\\', '\\\\'):gsub('\n', '\\n'):gsub('\t', '\\t'))
end

local function markdown_preview(value)
    local lines = {}
    for _, block in ipairs(rich_text.blocks(value)) do
        local ranges = {}
        local label = block.label
        for _, span in ipairs(block.bold or {}) do
            ranges[#ranges + 1] = span[1] .. ':' .. span[2]
        end
        if block.table_columns then
            label = label:gsub('\t', '  │  ')
            if block.table_header and #label > 0 then ranges[1] = '0:' .. #label end
        end
        lines[#lines + 1] = table.concat({'M', block.kind, block.heading or 0,
            escape_preview(block.language or ''), table.concat(ranges, ','), escape_preview(label)}, '\t') .. '\n'
    end
    return table.concat(lines)
end

local function preview_payload(token, item, loaded, state)
    local lines = {'xui-preview-2\n', token, '\n', state.kind, '\n', state.resolved or token, '\n',
        'T\t' .. label(item.title, '未命名会话') .. '\n', 'I\t' .. label(state.status, '') .. '\n'}
    if loaded and type(loaded.cwd) == 'string' and not loaded.cwd:find('[%z\r\n\t]') then
        lines[#lines + 1] = 'W\t' .. loaded.cwd .. '\n'
    end
    local function add(value)
        for line in (rich_text.clean(value) .. '\n'):gmatch('(.-)\n') do
            lines[#lines + 1] = 'L\t' .. line .. '\n'
        end
    end

    if loaded then
        for _, message in ipairs(loaded.transcript) do
            local bubble = message.role == 'user'
            local styled = message.role == 'assistant'
            local parts = (bubble or styled) and {} or nil
            if not bubble then add(roles[message.role] or label(message.role, '消息')) end
            local function add_part(value)
                if parts then parts[#parts + 1] = rich_text.clean(value, styled) else add(value) end
            end
            if type(message.content) == 'string' then
                add_part(message.content)
            elseif type(message.content) == 'table' then
                for _, block in ipairs(message.content) do
                    if type(block) == 'table' and type(block.text) == 'string' then
                        add_part(block.text)
                    elseif type(block) == 'table' then
                        add_part('[' .. label(block.type, '内容') .. ']')
                    end
                end
            end
            if bubble then
                lines[#lines + 1] = 'U\t' .. escape_preview(table.concat(parts, '\n')) .. '\n'
            elseif styled then
                local source = table.concat(parts, '\n')
                local cached = markdown_previews[message]
                if not cached or cached.source ~= source then
                    cached = {source = source, preview = markdown_preview(source)}
                    markdown_previews[message] = cached
                end
                lines[#lines + 1] = cached.preview
            end
            add('')
        end
        if #loaded.transcript == 0 and (state.resolved or token) ~= 'new' then
            add('这条会话没有消息')
        end
    else
        add('无法读取此会话')
    end

    if state.partial and state.partial ~= '' then
        add('助手')
        lines[#lines + 1] = markdown_preview(rich_text.clean(state.partial, true))
    end
    lines[#lines + 1] = 'xui-preview-end\n'
    if state.history then
        lines[#lines + 1] = state.history
        lines[#lines + 1] = 'xui-history-end\n'
    end
    lines[#lines + 1] = 'xui-packet-end\n'
    return table.concat(lines)
end

local function reload_history()
    window.saved_items = session.list(window.history_dir)
    local data, sessions = history_payload(window.saved_items)
    window.sessions = sessions
    return not window.parallel and data or nil
end

local function refresh_history()
    if not window.parallel then return end
    local items = {}
    for token, entry in pairs(window.unsaved) do
        if not window.sessions[token] then items[#items + 1] = entry.item end
    end
    table.sort(items, function(a, b) return a.id > b.id end)
    table.move(window.saved_items, 1, #window.saved_items, #items + 1, items)
    window.ui:update_history(items, window.turns, window.unread)
end

local function new_entry(cwd)
    return {token = 'new', session = session.new({cwd = cwd}), item = {title = '新对话'}}
end

local function reply(entry, kind, status, options)
    local state = options or {}
    state.kind, state.status = kind, status
    if entry.session and entry.session.title then entry.item.title = entry.session.title end
    if window.parallel then state.resolved = entry.token end
    local ok, err = window.reply(state.request_token or entry.token, entry.item, entry.session, state)
    if ok == false and (kind == 'stream' or window.ui:should_close()) then return end
    if not ok then print(err or 'The xui window rejected a conversation update'); xthread.stop(1) end
end

local function ensure_workspace(entry, profile)
    return window.tools:ensure_workspace(entry.session.cwd, profile and profile.verify)
end

local function turn_status(entry, status)
    if entry.session.active_role then
        status = (status or '') .. ' · 角色 ' .. entry.session.active_role.id
    end
    local ratio = window.cache_hits[entry.session.id]
    if ratio == nil then return status end
    local hit = string.format('本轮缓存命中 %d%%', math.floor(ratio * 100 + 0.5))
    return status and status ~= '' and status .. ' · ' .. hit or hit
end

local function show_current(status)
    local entry = window.current
    if not entry then return end
    local turn = window.turns[entry.token]
    if turn then
        reply(entry, 'stream', status or turn.status, {partial = turn.partial})
        turn.next_publish, turn.dirty = xtimer.now_ms() + stream_interval_ms, false
    else
        reply(entry, 'idle', status or turn_status(entry, entry.status))
    end
end

local function finish_turn(turn, ok, result)
    local entry = turn.entry
    local current = entry.session
    local active_token = entry.token
    window.turns[active_token] = nil
    if window.closing then return end
    local status
    if current.cancelled then
        -- Preserve the user message and any visible partial response on Stop.
        current.messages = turn.original_messages
        current.last_usage, current.usage_anchor_index = nil, nil
        for i = #current.transcript, turn.original_transcript_count + 1, -1 do current.transcript[i] = nil end
        if turn.partial ~= '' then
            local partial = {role = 'assistant', content = text.valid_utf8(turn.partial)}
            current.messages[#current.messages + 1] = partial
            current.transcript[#current.transcript + 1] = partial
        end
        status = '已停止。'
    elseif not ok or not result or result.stop_reason == 'error' then
        status = request_error_status(turn.error or (not ok and result), turn.profile.api_key)
    elseif turn.compact then
        status = turn.compressed and '上下文已压缩。' or '无需压缩。'
    elseif turn.vision_rejected then
        status = '回复完成。当前模型不支持图片输入，本次使用纯文本。'
    else status = '回复完成。' end

    local resolved = current:save(window.history_dir) and session_token(current.id)
    local history
    if resolved then
        window.unsaved[active_token] = nil
        entry.token = resolved
        history = reload_history()
        entry.item = window.sessions[resolved] or entry.item
    else
        status = status .. ' 会话保存失败。'
    end
    entry.status = status
    local usage = ok and result and result.stop_reason ~= 'error' and result.usage
    window.cache_hits[current.id] = tokens.cache_hit_ratio(usage)
    if window.current == entry then
        reply(entry, 'sent', turn_status(entry, status), {
            history = history, resolved = resolved, request_token = turn.request_token,
        })
    elseif window.parallel then
        window.unread[entry.token] = true
    end
    if window.parallel then refresh_history() end
end

local turn_log = require('xagent.core.turn_log')

local function run_turn(turn)
    turn.started = true
    local co = coroutine.create(function()
        local current = turn.entry.session
        if window.ui.native_layout then
            local function interact(card)
                if current.cancelled then return {cancelled = true} end
                local reply = async.await(function(resolve)
                    card.resolve = resolve
                    turn.interaction = card
                    turn.status, turn.dirty = card.tool and '等待工具授权…' or '等待你的回答…', true
                end)
                turn.interaction = nil
                turn.status, turn.dirty = '正在思考…', true
                return reply
            end
            current.request_user_input = function(request)
                return interact({questions = request.questions, index = 1, answers = {}})
            end
            current.confirm = function(req)
                if current.cancelled then return false end
                if window.ui.permission_mode:get_value() == 2 then return true end
                local reply = interact({tool = req})
                return reply.allowed == true and not current.cancelled
            end
        end
        local ok, result = pcall(function()
            local workspace = turn.workspace
            current.tools = workspace.registry.to_api_params()
            current.tool_registry, current.mcp_registry = workspace.registry, workspace.connections
            current.system = system_prompt.build({cwd = current.cwd, mcp_instructions = workspace.connections.instructions()})
            if turn.compact then
                local result = current:compact(turn.compact ~= '' and turn.compact or nil)
                turn.error = result.error
                turn.compressed = result.did_compact or result.did_micro
                return {stop_reason = result.error and 'error' or 'end_turn'}
            end
            return current:run(function(event)
                if current.cancelled then return end
                if event.type == 'text' and type(event.text) == 'string' then
                    turn.partial = turn.partial .. event.text
                    turn.status = '正在生成…'
                elseif event.type == 'vision_rejected' then
                    turn.vision_rejected = true
                    turn.status = '当前模型不支持图片输入，正在用纯文本重试…'
                elseif event.type == 'stream_retry' then
                    turn.partial = ''
                    turn.status = '正在重试模型请求… ' .. event.attempt
                elseif event.type == 'stream_resumed' then
                    turn.status = '正在思考…'
                elseif event.type == 'truncated_retry' or event.type == 'assistant' then
                    turn.partial = ''
                elseif event.type == 'compact_start' then
                    turn.compact_started = xtimer.now_ms()
                    turn.status = '正在压缩上下文.'
                elseif event.type == 'compact' and turn.compact_started then
                    turn.compact_started = nil
                    turn.status = '正在思考…'
                    turn.next_publish = 0
                elseif event.type == 'error' then
                    turn.error = event.error
                end
                turn.dirty = true
            end, true)
        end)
        if not ok then turn_log.write(current, 0, 'stop', 'exception', result) end
        finish_turn(turn, ok, result)
    end)
    assert(coroutine.resume(co))
end

local function start_turn(entry, profile, prompt)
    local current = entry.session
    local compact = type(prompt) == 'string' and prompt:match('^/compact%f[%s%z]%s*(.*)$')
    local request_token = entry.token
    if window.parallel and entry.token == 'new' then
        entry.token = session_token(current.id)
        entry.item = {id = current.id, cwd = current.cwd, title = entry.item.title}
        window.unsaved[entry.token] = entry
    end
    current:set_model(profile)
    current.max_tokens, current.cancelled = 4096, nil
    local forced
    if type(prompt) == 'string' then
        prompt, forced = require('xagent.context.roles').split(prompt)
    end
    if not compact then current:add_user(prompt, type(prompt) == 'table') end
    current.turn_role = forced
    if window.unsaved[entry.token] then
        entry.item.title = current.title or label(type(prompt) == 'string' and prompt or '[图片]', entry.item.title)
    end
    local workspace = ensure_workspace(entry, profile)
    local turn = {
        entry = entry, profile = profile, workspace = workspace, request_token = request_token, compact = compact,
        partial = '', status = workspace.connecting and '正在连接 MCP…' or '正在思考…',
        original_messages = table.move(current.messages, 1, #current.messages, 1, {}),
        original_transcript_count = #current.transcript,
    }
    window.turns[entry.token] = turn
    window.unread[entry.token] = nil
    reply(entry, 'stream', turn.status, {clear_input = true})
    turn.next_publish = xtimer.now_ms() + stream_interval_ms
    refresh_history()
end

local function find_entry(token)
    local turn = window.turns[token]
    if turn then return turn.entry end
    if window.current and window.current.token == token then return window.current end
    if window.unsaved[token] then return window.unsaved[token] end
    if token == 'new' then return new_entry(window.cwd()) end
    local item = window.sessions[token]
    if item and item.path then
        local ok, current = pcall(session.load, item.path)
        if ok and current then return {token = token, item = item, session = current} end
    end
end

local function handle_request(token, action, profile_index, prompt)
    local profile = window.profiles[tonumber(profile_index)]
    if action == 'workspace' then
        if not workspace_directory.is_workspace(prompt) then
            if window.parallel and window.current then show_current('无法打开所选目录。')
            else reply(window.current or new_entry(window.cwd()), 'idle', '无法打开所选目录。') end
            return
        end
        window.default_cwd = prompt
        if not window.test then workspace_directory.save_last(prompt) end
        window.current = new_entry(prompt)
        reply(window.current, 'idle', nil, {request_token = token, resolved = 'new'})
        ensure_workspace(window.current, profile)
        return
    end

    local entry = action == 'open' and token == 'new' and new_entry(window.cwd()) or find_entry(token)
    if not entry then
        local message = '无法打开会话。'
        if window.parallel and window.current then show_current(message)
        else reply({token = token, item = {title = '新对话'}}, 'idle', message) end
        return
    end
    if action == 'open' then
        window.current = entry
        if token ~= 'new' and not window.test then workspace_directory.save_last(entry.session.cwd) end
        window.unread[token] = nil
        show_current()
        refresh_history()
        ensure_workspace(entry, profile)
        return
    end

    if window.turns[token] or (window.current and window.current.token ~= token) then return end
    window.current = entry
    local item, current = entry.item, entry.session
    if action == 'delete' then
        if not item.path or not session.delete(item.path) then
            reply(entry, 'idle', '会话删除失败。')
            return
        end
        window.unread[token] = nil
        window.cache_hits[current.id] = nil
        require('xagent.llm.api_log').clear(current.id)
        window.current = new_entry(current.cwd)
        local history = reload_history()
        reply(window.current, 'idle', '会话已删除。', {
            request_token = token, resolved = 'new', history = history, discard_draft = true,
        })
        refresh_history()
    elseif action == 'rename' or action == 'pin' then
        local saved
        if item.path and action == 'rename' and prompt:find('%S') then
            local title = label(prompt, '未命名会话')
            saved = session.rename(item.path, title)
            if saved then current.title = title end
        elseif item.path and action == 'pin' then
            saved = session.set_history_flag(item.path, 'pinned', not item.pinned)
            if saved then current.pinned = not item.pinned end
        end
        local history = reload_history()
        entry.item = window.sessions[token] or item
        reply(entry, 'idle', saved and '会话已更新。' or '会话更新失败。', {history = history})
        refresh_history()
    elseif action == 'send' and (type(prompt) ~= 'string' or prompt:find('%S')) then
        if type(prompt) == 'string' then
            local cmd, args = prompt:match('^/(%S+)%s*(.*)$')
            local status
            if cmd == 'role' and not args:find('%s') then
                status = require('xagent.context.roles').command(current, args)
            elseif cmd == 'context' then
                local budget = tokens.build_budget_snapshot(current.messages, {
                    model = profile and profile.model, context_window = profile and profile.context_window,
                    usage = current.last_usage, usage_anchor_index = current.usage_anchor_index,
                    system = current.request_system or current.system,
                })
                status = string.format('上下文约 %d / %d tokens (%.0f%%)', budget.estimated,
                    budget.context_window, budget.percent * 100)
            elseif cmd == 'help' then
                status = '/role · /context · /compact · /new · @文件 · Tab 补全 · Ctrl+Enter 发送'
            elseif cmd == 'mcp' then
                status = '请使用 MCP 管理面板配置服务器。'
            elseif cmd and cmd ~= 'compact' and cmd ~= 'role' then
                for _, skill in ipairs(require('xagent.ui.xui_completion').skills(current.cwd)) do
                    if skill.name:lower() == cmd:lower() then
                        prompt = require('xagent.skills').render_body(skill, args, current.id)
                        break
                    end
                end
            end
            if status then
                reply(entry, 'sent', status, {request_token = token, clear_input = true})
                return
            end
        end
        if not profile or (not profile.auth_type and (not profile.api_key or profile.api_key == '')) then
            reply(entry, 'idle', '请为所选模型配置凭据。')
            return
        end
        start_turn(entry, profile, prompt)
    else
        reply(entry, 'idle')
    end
end

local function update()
    if not window then return end
    oauth_login.tick()
    assert(window.ui:step())
    if window.ui:should_close() then
        local ok = not window.test or window.ui:test_passed()
        if window.test then print(ok and 'XUI_PREVIEW_READY' or 'xui closed before the self-test passed') end
        xthread.stop(ok and 0 or 1)
        return
    end
    assert(not window.test or xtimer.now_ms() < window.test_deadline, 'xui self-test timed out')
    if window.ui:take_cancel() and window.current then
        local turn = window.turns[window.current.token]
        if turn then
            turn_log.write(turn.entry.session, 0, 'cancel_requested', 'user_stop')
            turn.entry.session.cancelled = true
            turn.compact_started = nil
            turn.status, turn.dirty = '正在停止，等待当前模型请求结束…', true
            require('xagent.llm.common').cancel_stopped()
            if turn.interaction then
                turn.interaction.resolve({cancelled = true})
            end
        end
    end
    local token, action, profile, prompt = window.ui:poll_request()
    if token then handle_request(token, action, profile, prompt) end

    for _, turn in pairs(window.turns) do
        if not turn.started and turn.entry.session.cancelled then
            finish_turn(turn)
        elseif not turn.started and not turn.workspace.connecting then
            turn.status, turn.dirty = '正在思考…', true
            run_turn(turn)
        end
    end
    local visible = window.current and window.turns[window.current.token]
    if window.ui.native_layout then
        window.ui.card:show(visible and visible.interaction)
    end
    if visible then
        local now = xtimer.now_ms()
        if visible.compact_started then
            local dots = math.floor((now - visible.compact_started) / 400) % 3 + 1
            local status = '正在压缩上下文' .. string.rep('.', dots)
            if visible.status ~= status then
                visible.status = status
                if window.ui.set_status then window.ui:set_status(status)
                else visible.dirty = true end
            end
        end
        if visible.dirty and now >= visible.next_publish then show_current() end
    end
    window.tools:prune(window.cwd(), window.turns)
end

local function init()
    local frontend = xutils.get_config('XUI_FRONTEND') or ''
    assert(frontend == '' or frontend == 'lua' or frontend == 'native' or frontend == 'layout',
        'XUI_FRONTEND must be native, lua or layout')
    local use_layout = frontend == 'layout' or (frontend == '' and package.preload.codua_native_view ~= nil)
    local use_lua = use_layout or frontend == 'lua' or (frontend == '' and not package.preload.xui_native_chat)
    if use_layout then assert(package.preload.codua_native_view, 'Use bin/codua.exe for the native layout UI') end
    if not use_lua then
        assert(package.preload.xui_native_chat, 'Use bin/codua_xui.exe for the native UI')
    end
    local xui = require(use_layout and 'codua_native_view' or use_lua and 'xui' or 'xui_native_chat')

    assert(xnet.init())
    network_started = true
    assert(process.setup())
    local dir = xutils.get_config('XUI_HISTORY_DIR') or ''
    dir = dir ~= '' and dir or nil
    local profiles = config.load_profiles()
    local items = session.list(dir)
    local data, sessions = history_payload(items, profiles)
    window = {sessions = sessions, saved_items = items, history_dir = dir, profiles = profiles,
        default_cwd = xutils.cwd(), parallel = use_lua, turns = {}, unsaved = {}, unread = {},
        cache_hits = {}}
    window.busy = function() return next(window.turns) ~= nil end
    window.cwd = function() return window.current and window.current.session.cwd or window.default_cwd end
    window.tools = require('xagent.ui.xui_tools').new(use_layout)
    local test_mode = xutils.get_config('XUI_SELF_TEST')
    window.test = test_mode == '1' or test_mode == 'chat'
    if not window.test then window.default_cwd = workspace_directory.load_last() end
    if window.test then window.test_deadline = xtimer.now_ms() + 20000 end
    local function connect_startup_workspace()
        local selected = profiles[1]
        window.tools:ensure_workspace(window.default_cwd, selected and selected.verify)
    end

    if use_lua then
        local theme = use_layout and xutils.get_config('XUI_THEME')
        local settings = use_layout and require('xagent.ui.xui_settings')
        local view = require('xagent.ui.xui_lua_view').open(xui, items, profiles, session_token, window.test,
            use_layout and (theme and theme ~= '' and theme or 'classic') or nil,
            settings and function(fields) return settings.request(window, fields) end, window.default_cwd)
        view.on_model_change = function()
            if window.current then window.current.session.vision_disabled = nil end
        end
        window.ui = view
        window.reply = function(_, item, current, state)
            return view:receive(item, current, state)
        end
        connect_startup_workspace()
        return
    end

    local settings = require('xagent.ui.xui_settings')
    local layout = assert(fs.read_file('bin/chat.layout.json') or fs.read_file('xui/examples/chat.layout.json'),
        'Cannot read the native xui chat layout')
    local native = assert(xui.open_chat(data, layout, function(body)
        return settings.handle(window, body)
    end, test_mode == 'chat' and 'chat' or window.test and 'preview' or nil))
    window.reply = function(token, item, current, state)
        return native:receive(preview_payload(token, item, current, state), state.kind == 'stream')
    end
    window.ui = {
        step = function() return native:step() end,
        should_close = function() return native:should_close() end,
        test_passed = function() return native:test_passed() end,
        take_cancel = function() return native:take_cancel() end,
        close = function() native:close() end,
        poll_request = function()
            local request = native:poll_request()
            if request then
                return request:match('^XUI_SESSION ([a-z0-9]+) ([a-z]+) (%d+)\n(.*)\nXUI_REQUEST_END\n$')
            end
        end,
    }
    connect_startup_workspace()
end

local function uninit()
    if window then window.closing = true end
    oauth_login.cancel()
    if window then
        for _, turn in pairs(window.turns) do
            turn_log.write(turn.entry.session, 0, 'cancel_requested', 'window_closed')
            turn.entry.session.cancelled = true
        end
    end
    if window and window.ui then window.ui:close() end
    if window and window.tools then window.tools:shutdown()
    else process.shutdown() end
    if network_started then xnet.uninit() end
end

local function guarded(fn)
    return function()
        local ok, err = xpcall(fn, debug.traceback)
        if not ok then print(err); xthread.stop(1) end
    end
end

return {
    __tick_ms = 16,
    __thread_handle = router.handle,
    __init = guarded(init),
    __update = guarded(update),
    __uninit = uninit,
}
