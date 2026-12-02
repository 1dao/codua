local xutils = require('xutils')
local text = dofile('scripts/core/share/xtext.lua')
local rich_text = require('xagent.ui.xui_rich_text')

local M = {}
local View = {}
View.__index = View

local function button(id, caption, bounds)
    bounds.type, bounds.id, bounds.text, bounds.on_click = 'button', id, caption, id
    return bounds
end

local function make_layout(profiles)
    local names = {}
    for index, profile in ipairs(profiles) do
        names[index] = text.valid_utf8(profile.name or profile.model or '模型'):gsub('[%z\r\n]', ' ')
    end
    if #names == 0 then names[1] = '未配置模型' end
    return {
        type = 'panel', id = 'root', left = 0, right = 0, top = 0, bottom = 0,
        children = {
            {type = 'panel', id = 'sidebar', children = {
                button('new', '新对话', {left = 16, right = 8, top = 16, height = 36}),
                {type = 'tree', id = 'history', left = 16, right = 8, top = 64, bottom = 16, on_select = 'open'},
            }},
            {type = 'panel', id = 'history_divider', color = '#212b3a'},
            {type = 'panel', id = 'conversation', children = {
                {type = 'label', id = 'title', left = 4, right = 210, top = 16, height = 36, text = '新对话', size = 18},
                {type = 'select', id = 'model', right = 16, top = 16, width = 184, height = 36,
                    items = names, selected = 1},
                {type = 'tree', id = 'transcript', left = 4, right = 16, top = 64, bottom = 142},
                {type = 'slot', id = 'composer', left = 4, right = 16, bottom = 58, height = 72},
                {type = 'label', id = 'status', left = 4, right = 112, bottom = 16, height = 32},
                button('send', '发送', {right = 16, bottom = 16, width = 84, height = 32}),
            }},
        },
    }
end

function View:refresh_history(items)
    local rows = {}
    for _, item in ipairs(items) do
        if type(item.id) == 'string' or type(item.id) == 'number' then
            rows[#rows + 1] = {id = self.session_token(item.id),
                label = text.valid_utf8(tostring(item.title or '未命名会话')):gsub('%z', ' ')}
        end
    end
    assert(self.window:set_tree_nodes('history', rows))
end

function View:set_busy(busy)
    if self.busy == busy then return end
    self.busy = busy
    if busy then
        -- A selection queued after Send may already be visible in the native control.
        assert(self.model:set_value(self.profile))
    end
    assert(self.model:set_enabled(not busy and #self.profiles > 0))
end

function M.open(xui, items, profiles, session_token, self_test)
    local window = assert(xui.open(940, 650, 'Codua · Lua UI'))
    local view = setmetatable({window = window, profiles = profiles, profile = 1, busy = false,
        session_token = session_token, token = 'new', self_test = self_test,
        transcript_generation = 0, transcript_blocks = setmetatable({}, {__mode = 'k'})}, View)
    assert(window:load_layout(assert(xutils.json_pack(make_layout(profiles)))))
    assert(window:attach_splitter('history_divider', 'sidebar', 'conversation',
        {position = 212, first_min = 148, second_min = 340}))
    view.transcript = assert(window:find('transcript'))
    assert(view.transcript:set_focus_enabled(false))
    assert(window:attach_edit('composer', '', 'multiline'))
    view.composer = assert(window:find('composer'))
    view.model = assert(window:find('model'))
    if #profiles == 0 then assert(view.model:set_enabled(false)) end
    assert(window:set_shortcut('enter', {'primary'}, 'send_prompt', 'composer'))
    view.composer:focus()
    view:refresh_history(items)
    return view
end

function View:step()
    assert(self.window:step())
    if self.window:should_close() then return true end
    if self.self_test then
        assert(self.window:set_edit_text('composer', '中文示例 🙂'))
        assert(self.window:get_edit_text('composer') == '中文示例 🙂')
        assert(self:receive({title = '离线示例'}, {transcript = {
            {role = 'user', content = '测试'}, {role = 'assistant', content = '本地回复'},
        }}, {kind = 'sent', resolved = 'test', status = '已完成'}))
        local scroll, limit = self.transcript:scroll_position()
        assert(scroll == limit)
        self.passed = true
        self:close()
        return true
    end
    while true do
        local event = self.window:poll_event()
        if not event then break end
        if event.action == 'send' and self.busy then
            self.cancel = true
        elseif event.type == 'change' and event.id == 'model' then
            if not self.busy and self.profiles[event.value] then self.profile = event.value end
        elseif not self.busy and not self.request then
            if event.action == 'new' or event.action == 'open' then
                self.composer:focus()
                self.request = {event.node_id or 'new', 'open', self.profile, ''}
            elseif event.action == 'send' or event.action == 'send_prompt' then
                if event.action == 'send' then self.composer:focus() end
                local prompt = assert(self.window:get_edit_text('composer'))
                if prompt:find('%S') then
                    self.request = {self.token, 'send', self.profile, prompt}
                    self:set_busy(true)
                end
            end
        end
    end
    return true
end

function View:poll_request()
    local request = self.request
    self.request = nil
    if request then
        self.token = request[1]
        return table.unpack(request)
    end
end

function View:take_cancel()
    local cancel = self.cancel
    self.cancel = nil
    return cancel
end

local roles = { user = '你', assistant = '助手', tool = '工具', system = '系统' }

local function message_text(content)
    if type(content) == 'string' then return content end
    local parts = {}
    if type(content) == 'table' then
        for _, block in ipairs(content) do
            if type(block) == 'table' then
                parts[#parts + 1] = type(block.text) == 'string' and block.text or '[内容]'
            end
        end
    end
    return table.concat(parts, '\n')
end

local function append_message(rows, key, role, blocks)
    if role ~= 'user' then rows[#rows + 1] = {id = key .. ':role', label = roles[role] or '消息'} end
    for index, block in ipairs(blocks) do
        rows[#rows + 1] = {
            id = key .. ':' .. index,
            label = block.label,
            kind = block.kind,
            heading = block.heading,
            language = block.language,
            bold = block.bold,
            bubble = role == 'user',
        }
    end
    rows[#rows + 1] = {id = key .. ':space', label = ''}
end

function View:render_transcript(current, partial)
    local switching = current ~= self.transcript_owner
    local messages = current and current.transcript or {}
    local previous = self.transcript_frame or {}
    local frame = {}
    local changed = switching or #messages ~= #previous or partial ~= self.transcript_partial
    for index, message in ipairs(messages) do
        local role = message.role
        local content = message_text(message.content)
        local cached = self.transcript_blocks[message]
        if not cached or cached.content ~= content or cached.role ~= role then
            local styled = role == 'assistant'
            local cleaned = rich_text.clean(content, styled)
            cached = {content = content, role = role,
                rows = styled and rich_text.blocks(cleaned) or {{label = cleaned}}}
            self.transcript_blocks[message] = cached
        end
        frame[index] = cached
        if cached ~= previous[index] then changed = true end
    end
    if not changed then return true end

    local generation = switching and self.transcript_generation + 1 or self.transcript_generation
    local prefix, rows = generation .. ':', {}
    for index, message in ipairs(frame) do
        append_message(rows, prefix .. index, message.role, message.rows)
    end
    if partial and partial ~= '' then
        append_message(rows, prefix .. (#messages + 1), 'assistant',
            rich_text.blocks(rich_text.clean(partial, true)))
    end
    local ok, err = self.transcript:set_rich_nodes(rows, switching and 'end' or 'follow')
    if ok then
        self.transcript_owner, self.transcript_generation = current, generation
        self.transcript_frame, self.transcript_partial = frame, partial
    end
    return ok, err
end

function View:receive(item, current, state, items)
    if self:should_close() then return false end
    if items then self:refresh_history(items) end
    self.token = state.resolved or self.token
    local streaming = state.kind == 'stream'
    if (streaming or state.kind == 'sent') and not self.sent then
        assert(self.window:set_edit_text('composer', ''))
    end
    self:set_busy(streaming)
    self.sent = streaming
    assert(self.window:set_text('send', streaming and '停止' or '发送'))
    assert(self.window:set_text('title', text.valid_utf8(tostring(item.title or '新对话')):gsub('%z', ' ')))
    assert(self.window:set_text('status', state.status or ''))
    return self:render_transcript(current, state.partial)
end

function View:should_close() return self.window:should_close() end
function View:test_passed() return self.passed end
function View:close() self.window:close() end

return M
