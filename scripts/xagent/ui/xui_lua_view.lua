local xutils = require('xutils')
local text = dofile('scripts/core/share/xtext.lua')

local M = {}
local View = {}
View.__index = View

local function button(id, caption, bounds)
    bounds.type, bounds.id, bounds.text, bounds.on_click = 'button', id, caption, id
    return bounds
end

local layout = {
    type = 'panel', id = 'root', left = 0, right = 0, top = 0, bottom = 0,
    children = {
        button('new', '新对话', {left = 16, top = 16, width = 188, height = 36}),
        {type = 'tree', id = 'history', left = 16, width = 188, top = 64, bottom = 16, on_select = 'open'},
        {type = 'label', id = 'title', left = 224, right = 210, top = 16, height = 36, text = '新对话', size = 18},
        button('model', '选择模型', {right = 16, top = 16, width = 184, height = 36}),
        {type = 'slot', id = 'transcript', left = 224, right = 16, top = 64, bottom = 142},
        {type = 'slot', id = 'composer', left = 224, right = 16, bottom = 58, height = 72},
        {type = 'label', id = 'status', left = 224, right = 112, bottom = 16, height = 32},
        button('send', '发送', {right = 16, bottom = 16, width = 84, height = 32}),
    },
}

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

function View:show_model()
    local model = self.profiles[self.profile]
    local name = model and (model.name or model.model)
    assert(self.window:set_text('model', text.valid_utf8(name or '未配置模型')))
end

function M.open(xui, items, profiles, session_token, self_test)
    local window = assert(xui.open(940, 650, 'Codua · Lua UI'))
    local view = setmetatable({window = window, profiles = profiles, profile = 1,
        session_token = session_token, token = 'new', self_test = self_test}, View)
    assert(window:load_layout(assert(xutils.json_pack(layout))))
    assert(window:attach_edit('transcript', '', 'read_only'))
    assert(window:attach_edit('composer', '', 'multiline'))
    view:refresh_history(items)
    view:show_model()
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
        assert(self.window:get_edit_text('transcript'):find('本地回复', 1, true))
        self.passed = true
        self:close()
        return true
    end
    while true do
        local event = self.window:poll_event()
        if not event then break end
        if event.action == 'send' and self.busy then
            self.cancel = true
        elseif not self.busy and event.action == 'model' and #self.profiles > 0 then
            self.profile = self.profile % #self.profiles + 1
            self:show_model()
        elseif not self.busy and not self.request then
            if event.action == 'new' or event.action == 'open' then
                self.request = {event.node_id or 'new', 'open', self.profile, ''}
            elseif event.action == 'send' then
                local prompt = assert(self.window:get_edit_text('composer'))
                if prompt:find('%S') then
                    self.request = {self.token, 'send', self.profile, prompt}
                    self.busy = true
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

local function transcript(current, partial)
    local lines = {}
    for _, message in ipairs(current and current.transcript or {}) do
        lines[#lines + 1] = roles[message.role] or '消息'
        if type(message.content) == 'string' then
            lines[#lines + 1] = message.content
        elseif type(message.content) == 'table' then
            for _, block in ipairs(message.content) do
                if type(block) == 'table' then
                    lines[#lines + 1] = type(block.text) == 'string' and block.text or '[内容]'
                end
            end
        end
        lines[#lines + 1] = ''
    end
    if partial and partial ~= '' then
        lines[#lines + 1] = '助手'
        lines[#lines + 1] = partial
    end
    return (text.valid_utf8(table.concat(lines, '\n')):gsub('%z', ' '):gsub('\r\n', '\n'))
end

function View:receive(item, current, state, items)
    if self:should_close() then return false end
    if items then self:refresh_history(items) end
    self.token = state.resolved or self.token
    local streaming = state.kind == 'stream'
    if (streaming or state.kind == 'sent') and not self.sent then
        assert(self.window:set_edit_text('composer', ''))
    end
    self.busy, self.sent = streaming, streaming
    assert(self.window:set_text('send', streaming and '停止' or '发送'))
    assert(self.window:set_text('title', text.valid_utf8(tostring(item.title or '新对话')):gsub('%z', ' ')))
    assert(self.window:set_text('status', state.status or ''))
    local content = transcript(current, state.partial)
    if content ~= self.transcript then
        assert(self.window:set_edit_text('transcript', content))
        self.transcript = content
    end
    return true
end

function View:should_close() return self.window:should_close() end
function View:test_passed() return self.passed end
function View:close() self.window:close() end

return M
