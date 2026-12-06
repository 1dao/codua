-- The xui frontends use the same Codua lifecycle and session state.
package.path = 'scripts/?.lua;' .. package.path

local router = dofile('scripts/core/share/xrouter.lua')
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
local xutils = require('xutils')

local window, network_started, conversation, conversation_token, active_turn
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

local roles = {user = '你', assistant = '助手', tool = '工具', system = '系统'}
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
    if active_turn then
        if window.ui:take_cancel() then
            conversation.cancelled = true
            active_turn.status = '正在停止，等待当前模型请求结束…'
            active_turn.dirty = true
        end
        if active_turn.dirty then
            local now = xtimer.now_ms()
            if now >= active_turn.next_publish then
                active_turn.publish()
                active_turn.next_publish, active_turn.dirty = now + stream_interval_ms, false
            end
        end
        return
    end
    local request = window.pending_send or {window.ui:poll_request()}
    local token, action, profile_index, prompt = table.unpack(request)
    if not token then return end
    local send_cancelled = window.pending_send and window.ui:take_cancel()
    if action == 'send' and window.tools.connecting and not send_cancelled then
        window.pending_send = request
        return
    end
    window.pending_send = nil
    local item = window.sessions[token] or {title = '新对话'}
    if conversation_token ~= token or (token == 'new' and action == 'open') then
        conversation_token = token
        conversation = token == 'new' and session.new({cwd = window.cwd()})
            or (item.path and session.load(item.path))
    end
    local current = conversation
    local function reply(kind, status, history, resolved, partial)
        if current and current.title then item.title = current.title end
        local ok, err = window.reply(token, item, current, {
            kind = kind, resolved = resolved, status = status, history = history, partial = partial,
        })
        if ok == false and (kind == 'stream' or window.ui:should_close()) then return end
        if not ok then print(err or 'The xui window rejected a conversation update'); xthread.stop(1) end
    end
    if not current then reply('idle', '无法打开会话。'); return end
    if send_cancelled then reply('idle', '已取消发送。'); return end
    local function connect_workspace(cwd)
        local selected = window.profiles[tonumber(profile_index) or 1]
        window.tools:ensure_workspace(cwd, selected and selected.verify)
    end
    if action == 'workspace' then
        local stat = xpath.is_absolute(prompt) and not prompt:find('[%z\1-\31\127]') and xutils.stat(prompt)
        if not stat or stat.type ~= 'directory' then
            reply('idle', '无法打开所选目录。')
            return
        end
        window.default_cwd = prompt
        conversation = session.new({cwd = prompt})
        conversation_token, current = 'new', conversation
        item = {title = '新对话'}
        reply('idle', nil, nil, 'new')
        connect_workspace(current.cwd)
        return
    end
    if action == 'open' then
        reply('idle')
        connect_workspace(current.cwd)
        return
    end
    if action == 'delete' then
        if not item.path or not session.delete(item.path) then
            reply('idle', '会话删除失败。')
            return
        end
        conversation = session.new({cwd = current.cwd})
        conversation_token, current = 'new', conversation
        item = {title = '新对话'}
        local data, sessions = history_payload(session.list(window.history_dir))
        window.sessions = sessions
        reply('idle', '会话已删除。', data, 'new')
        return
    end
    if action == 'pin' or action == 'rename' then
        local saved
        if item.path and action == 'rename' and prompt:find('%S') then
            local title = label(prompt, '未命名会话')
            saved = session.rename(item.path, title)
            if saved then current.title = title end
        elseif item.path and action == 'pin' then
            saved = session.set_history_flag(item.path, 'pinned', not item.pinned)
            if saved then current.pinned = not item.pinned end
        end
        local data, sessions = history_payload(session.list(window.history_dir))
        window.sessions = sessions
        reply('idle', saved and '会话已更新。' or '会话更新失败。', data)
        return
    end
    if action ~= 'send' or (type(prompt) == 'string' and not prompt:find('%S')) then reply('idle'); return end

    local cfg = window.profiles[tonumber(profile_index)]
    if not cfg or (not cfg.auth_type and (not cfg.api_key or cfg.api_key == '')) then
        reply('idle', '请为所选模型配置凭据。')
        return
    end
    current.cancelled = nil
    local turn = { partial = '', status = '正在思考…', next_publish = 0, dirty = true }
    turn.publish = function() reply('stream', turn.status, nil, nil, turn.partial) end
    active_turn = turn
    local co = coroutine.create(function()
        local accepted = false
        local original_messages, original_transcript_count
        local ok, result = pcall(function()
            current.cfg = cfg
            local instructions
            current.tools, instructions = window.tools:prepare(current.cwd, cfg.verify)
            if current.cancelled then return end
            current.system = system_prompt.build({cwd = current.cwd, mcp_instructions = instructions})
            current.max_tokens = 4096
            current:add_user(prompt, type(prompt) == 'table')
            accepted = true
            original_messages = table.move(current.messages, 1, #current.messages, 1, {})
            original_transcript_count = #current.transcript
            return current:run(function(event)
                if current.cancelled then return end
                if event.type == 'text' and type(event.text) == 'string' then
                    turn.partial = turn.partial .. event.text
                    turn.status = '正在生成…'
                elseif event.type == 'truncated_retry' or event.type == 'assistant' then
                    turn.partial = ''
                elseif event.type == 'compact_start' then
                    turn.status = '正在压缩上下文…'
                elseif event.type == 'error' then
                    turn.error = event.error
                end
                turn.dirty = true
            end, true)
        end)
        active_turn = nil
        if window.closing then return end
        window.ui:take_cancel()
        local status
        if current.cancelled then
            -- The shared loop stops at a turn boundary. Keep only text visible before Stop.
            if original_messages then
                current.messages = original_messages
                current.last_usage, current.usage_anchor_index = nil, nil
                for i = #current.transcript, original_transcript_count + 1, -1 do current.transcript[i] = nil end
                if turn.partial ~= '' then
                    local partial = {role = 'assistant', content = text.valid_utf8(turn.partial)}
                    current.messages[#current.messages + 1] = partial
                    current.transcript[#current.transcript + 1] = partial
                end
            end
            status = '已停止。'
        elseif not ok or not result or result.stop_reason == 'error' then
            status = request_error_status(turn.error or (not ok and result), cfg.api_key)
        else status = '回复完成。' end

        local resolved, data
        if accepted then
            if current:save(window.history_dir) then
                resolved = session_token(current.id)
                local sessions
                data, sessions = history_payload(session.list(window.history_dir))
                window.sessions = sessions
                conversation_token = resolved
            else
                status = status .. ' 会话保存失败。'
            end
        end
        reply(accepted and 'sent' or 'idle', status, data, resolved)
    end)
    assert(coroutine.resume(co))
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
    window = { sessions = sessions, history_dir = dir, profiles = profiles, default_cwd = xutils.cwd() }
    window.busy = function() return active_turn ~= nil end
    window.cwd = function() return conversation and conversation.cwd or window.default_cwd end
    window.tools = require('xagent.ui.xui_tools').new()
    local test_mode = xutils.get_config('XUI_SELF_TEST')
    window.test = test_mode == '1' or test_mode == 'chat'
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
            settings and function(fields) return settings.request(window, fields) end)
        window.ui = view
        window.reply = function(_, item, current, state)
            return view:receive(item, current, state, state.history and session.list(dir))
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
    if conversation then conversation.cancelled = true end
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
