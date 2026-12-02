local xutils = require('xutils')
local text = dofile('scripts/core/share/xtext.lua')
local pathutil = dofile('scripts/core/share/xpath.lua')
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
                {type = 'tree', id = 'history', left = 16, right = 8, top = 64, bottom = 92, on_select = 'open'},
                {type = 'panel', id = 'history_actions', left = 16, right = 8, bottom = 16, height = 68, children = {
                    button('rename', '改名', {left = 0, top = 0, width = 46, height = 30}),
                    button('pin', '置顶', {left = 52, right = 0, top = 0, height = 30}),
                    button('delete', '删除会话', {left = 0, right = 0, bottom = 0, height = 30}),
                }},
                {type = 'panel', id = 'history_prompt', left = 16, right = 8, top = 64, bottom = 16, children = {
                    {type = 'label', id = 'history_question', left = 0, right = 0, top = 0, height = 28},
                    {type = 'slot', id = 'history_edit', left = 0, right = 0, top = 34, height = 30},
                    button('history_cancel', '取消', {left = 0, top = 76, width = 54, height = 30}),
                    button('history_confirm', '保存', {right = 0, top = 76, width = 54, height = 30}),
                }},
            }},
            {type = 'panel', id = 'history_divider', color = '#212b3a'},
            {type = 'panel', id = 'conversation', children = {
                {type = 'label', id = 'title', left = 4, right = 210, top = 16, height = 36, text = '新对话', size = 18},
                {type = 'select', id = 'model', right = 16, top = 16, width = 184, height = 36,
                    items = names, selected = 1},
                {type = 'tree', id = 'transcript', left = 4, right = 16, top = 64, bottom = 142},
                {type = 'slot', id = 'composer', left = 4, right = 16, bottom = 58, height = 72},
                {type = 'label', id = 'status', left = 4, right = 202, bottom = 16, height = 32},
                button('reference', '引用文件', {right = 108, bottom = 16, width = 84, height = 32}),
                button('send', '发送', {right = 16, bottom = 16, width = 84, height = 32}),
            }},
        },
    }
end

function View:refresh_history(items)
    local rows, recent, lookup = {}, {}, {}
    for _, item in ipairs(items) do
        if type(item.id) == 'string' or type(item.id) == 'number' then
            local token = self.session_token(item.id)
            if not lookup[token] then
                lookup[token] = item
                local title = text.valid_utf8(tostring(item.title or '未命名会话')):gsub('[%z\r\n]', ' ')
                local group = item.pinned and rows or recent
                group[#group + 1] = {id = token, label = item.pinned and '★ ' .. title or title}
            end
        end
    end
    table.move(recent, 1, #recent, #rows + 1, rows)
    self.history_items = lookup
    assert(self.history:refresh_nodes(rows))
end

function View:sync_history_selection()
    local item = self.history_items[self.token]
    local selected = item and self.token or nil
    if self.history:get_selection() ~= selected then assert(self.history:set_selection(selected)) end
    local enabled = item ~= nil and not self.busy
    if self.history_actions:is_enabled() ~= enabled then assert(self.history_actions:set_enabled(enabled)) end
    assert(self.window:set_text('pin', item and item.pinned and '取消置顶' or '置顶'))
end

function View:show_history_prompt(action)
    self.history_prompt = action
    local opening = action ~= nil
    local renaming = action == 'rename'
    assert(self.history:set_visible(not opening))
    assert(self.history_actions:set_visible(not opening))
    assert(self.history_form:set_visible(opening))
    assert(self.conversation:set_enabled(not opening))
    assert(self.new_button:set_enabled(not opening))
    assert(self.window:set_shortcut('escape', {}, opening and 'history_cancel' or nil))
    if opening then
        assert(self.window:set_text('history_question', renaming and '输入会话名称' or '删除选中的会话？'))
        assert(self.window:set_text('history_confirm', renaming and '保存' or '删除'))
        assert(self.history_edit:set_visible(renaming))
        if renaming then
            local title = self.history_items[self.token].title or ''
            assert(self.history_edit:set_text(text.valid_utf8(tostring(title)):gsub('[%z\r\n]', ' ')))
            self.history_edit:focus()
        else
            self.history_cancel:focus()
        end
    else
        self.composer:focus()
    end
end

function View:handle_history_prompt(event)
    if event.action == 'history_cancel' then
        self:show_history_prompt(nil)
    elseif event.action == 'history_confirm' or (self.history_prompt == 'rename' and
        event.type == 'submit' and event.id == 'history_edit') then
        local action = self.history_prompt
        local value = action == 'rename' and (event.text or assert(self.history_edit:get_text())) or ''
        if action == 'rename' and not value:find('%S') then
            assert(self.window:set_text('history_question', '请输入会话名称'))
            self.history_edit:focus()
            return
        end
        self:show_history_prompt(nil)
        self.request = {self.token, action, self.profile, value}
    end
end

function View:set_busy(busy)
    if self.busy == busy then return end
    self.busy = busy
    if busy then
        -- A selection queued after Send may already be visible in the native control.
        assert(self.model:set_value(self.profile))
    end
    assert(self.model:set_enabled(not busy and #self.profiles > 0))
    assert(self.reference:set_enabled(not busy))
    self:sync_history_selection()
end

local function reference_path(path, workspace)
    local compare_path = path
    if pathutil.is_windows then
        path = path:gsub('\\', '/')
        workspace = workspace:gsub('\\', '/')
        compare_path = path:lower()
    end
    local prefix = workspace:gsub('/+$', '') .. '/'
    if compare_path:sub(1, #prefix) == (pathutil.is_windows and prefix:lower() or prefix) then
        path = path:sub(#prefix + 1)
    end
    return path
end

function View:choose_reference()
    local composer = self.composer
    if not composer:focus() then return end
    local first, last = composer:get_edit_selection()
    if first == nil then
        assert(self.window:set_text('status', '无法读取输入位置。'))
        return
    end
    local draft = assert(composer:get_text())
    local path, err = self.window:open_file({title = '选择要引用的文件', directory = self.workspace})
    if self:should_close() then return end
    composer:focus()
    local restored = composer:get_text() == draft and composer:set_edit_selection(first, last)
    if not path then
        if err then assert(self.window:set_text('status', '无法打开文件选择窗口。')) end
        return
    end
    path = reference_path(path, self.workspace)
    if path == '' or path:find('[%z\r\n"]') then
        assert(self.window:set_text('status', '文件路径含有引号或换行，无法引用。'))
        return
    end
    local separator = first > 0 and not draft:sub(first, first):match('%s') and ' ' or ''
    local inserted = restored and composer:replace_selection(separator .. '@"' .. path .. '" ')
    if not inserted then assert(self.window:set_text('status', '无法在输入框插入文件引用。')) end
end

function View:show_transcript_menu(point)
    local x, y, width, height = self.transcript:bounds()
    if point.x < x or point.x >= x + width or point.y < y or point.y >= y + height then return end
    local selected = self.transcript:get_selected_text()
    if not selected or selected == '' then return end
    local item, err = self.window:popup_menu({'复制选中文字'}, point.x, point.y)
    if item == 1 then
        local copied
        copied, err = self.window:set_clipboard(selected)
        if copied then return end
    end
    if err and not self:should_close() then assert(self.window:set_text('status', '无法复制选中文字。')) end
end

function M.open(xui, items, profiles, session_token, self_test)
    local window = assert(xui.open(940, 650, 'Codua · Lua UI'))
    local view = setmetatable({window = window, profiles = profiles, profile = 1, busy = false,
        session_token = session_token, token = 'new', self_test = self_test, workspace = xutils.cwd(),
        transcript_generation = 0, transcript_blocks = setmetatable({}, {__mode = 'k'})}, View)
    assert(window:load_layout(assert(xutils.json_pack(make_layout(profiles)))))
    assert(window:attach_splitter('history_divider', 'sidebar', 'conversation',
        {position = 212, first_min = 148, second_min = 340}))
    view.transcript = assert(window:find('transcript'))
    assert(view.transcript:set_focus_enabled(false))
    assert(window:attach_edit('composer', '', 'multiline'))
    view.composer = assert(window:find('composer'))
    view.model = assert(window:find('model'))
    view.reference = assert(window:find('reference'))
    view.history = assert(window:find('history'))
    view.history_actions = assert(window:find('history_actions'))
    view.history_form = assert(window:find('history_prompt'))
    view.history_cancel = assert(window:find('history_cancel'))
    view.new_button = assert(window:find('new'))
    view.conversation = assert(window:find('conversation'))
    view.history_edit = assert(window:find('history_edit'))
    assert(view.history_edit:attach_edit(''))
    assert(view.history_form:set_visible(false))
    if #profiles == 0 then assert(view.model:set_enabled(false)) end
    assert(window:set_shortcut('enter', {'primary'}, 'send_prompt', 'composer'))
    view.composer:focus()
    view:refresh_history(items)
    view:sync_history_selection()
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
        if self.history_prompt then
            self:handle_history_prompt(event)
        elseif event.type == 'context_menu' then
            self:show_transcript_menu(event)
        elseif event.action == 'send' and self.busy then
            self.cancel = true
        elseif event.action == 'open' and self.busy then
            self:sync_history_selection()
        elseif event.type == 'change' and event.id == 'model' then
            if not self.busy and self.profiles[event.value] then self.profile = event.value end
        elseif not self.busy and not self.request then
            if event.action == 'new' or event.action == 'open' then
                self.composer:focus()
                self.request = {event.node_id or 'new', 'open', self.profile, ''}
            elseif self.history_items[self.token] and (event.action == 'rename' or event.action == 'delete') then
                self:show_history_prompt(event.action)
            elseif self.history_items[self.token] and event.action == 'pin' then
                self.request = {self.token, 'pin', self.profile, ''}
            elseif event.action == 'reference' then
                self:choose_reference()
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
        self:sync_history_selection()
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
    local previous_token = self.token
    self.token = state.resolved or self.token
    if current and current.cwd then self.workspace = current.cwd end
    if items or self.token ~= previous_token then self:sync_history_selection() end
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
