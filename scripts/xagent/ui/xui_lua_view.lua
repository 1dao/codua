local completion = require('xagent.ui.xui_completion')
local xutils = require('xutils')
local text = dofile('scripts/core/share/xtext.lua')
local pathutil = dofile('scripts/core/share/xpath.lua')
local is_user_input = require('xagent.session.session').is_user_input
local rich_text = require('xagent.ui.xui_rich_text')
local source = require('xagent.ui.source_highlighter')

local M = {}
local View = {}
local history_dot_interval_ms = 300
View.__index = View
local lua_ids = {composer = 'composer', model = 'model', title = 'title', status = 'status', reference = 'reference'}
local native_ids = {composer = 'editor', model = 'models', title = 'heading', status = 'activity', reference = 'attach'}
local native_actions = {
    ['chat.chat_tab'] = 'new', ['chat.history.open'] = 'open',
    ['chat.attach'] = 'reference', ['chat.send'] = 'send',
}
local starters = {
    {id = 'start_project', prompt = '请介绍当前项目的结构、主要模块和运行方式。'},
    {id = 'start_feature', prompt = '我想实现一个新功能。请先查看现有实现，再和我一起明确需求。'},
    {id = 'start_debug', prompt = '请根据下面的现象和日志，帮我定位问题：'},
}

local function button(id, caption, bounds)
    bounds.type, bounds.id, bounds.text, bounds.on_click = 'button', id, caption, id
    return bounds
end

local function profile_names(profiles)
    local names = {}
    for index, profile in ipairs(profiles) do
        names[index] = text.valid_utf8(profile.name or profile.model or '模型'):gsub('[%z\r\n]', ' ')
    end
    if #names == 0 then names[1] = '未配置模型' end
    return names
end

local layout = {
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
            {type = 'select', id = 'model', right = 16, top = 16, width = 184, height = 36},
            {type = 'tree', id = 'transcript', left = 4, right = 16, top = 64, bottom = 142,
                on_select = 'chat.open_message_image'},
            {type = 'slot', id = 'composer', left = 4, right = 16, bottom = 58, height = 72},
            {type = 'label', id = 'status', left = 4, right = 202, bottom = 16, height = 32},
            button('reference', '引用文件', {right = 108, bottom = 16, width = 84, height = 32}),
            button('send', '发送', {right = 16, bottom = 16, width = 84, height = 32}),
            {type = 'panel', id = 'suggestions', visible = false, color = '#FFFFFF', radius = 16,
                left = 4, right = 16, bottom = 136, height = 262, children = {
                    {type = 'tree', id = 'suggest_list', left = 8, right = 8, top = 7, bottom = 7,
                        radius = 12, on_select = 'suggest_pick'},
                }},
        }},
    },
}

function View:refresh_history(items, reset_expansion)
    self.history_source = items
    local rows, recent, lookup, running_labels = {}, {}, {}, {}
    local groups, by_path, visible = {}, {}, {}
    local query = self.history_query or ''
    for _, item in ipairs(items) do
        if type(item.id) == 'string' or type(item.id) == 'number' then
            local token = self.session_token(item.id)
            if not lookup[token] then
                lookup[token] = item
                local title = text.valid_utf8(tostring(item.title or '未命名会话')):gsub('[%z\r\n]', ' ')
                local row = {id = token, label = item.pinned and '★ ' .. title or title}
                if self.turns[token] then
                    running_labels[row] = row.label
                    row.label = row.label .. ' ' .. self.history_dots
                elseif self.unread[token] then row.label = row.label .. ' ●' end
                if self.native_layout then
                    local directory = tostring(item.cwd or '')
                    if pathutil.is_windows then directory = pathutil.normalize_windows_separators(directory) end
                    directory = directory:gsub('/+$', '')
                    local key = pathutil.is_windows and directory:lower() or directory
                    if title:lower():find(query, 1, true) or key:lower():find(query, 1, true) then
                        local group = by_path[key]
                        if not group then
                            group = {id = 'workspace:' .. self.session_token(key),
                                title = text.valid_utf8(pathutil.basename(directory)), pinned = {}, recent = {}}
                            groups[#groups + 1], by_path[key] = group, group
                        end
                        row.depth = 1
                        local bucket = item.pinned and group.pinned or group.recent
                        bucket[#bucket + 1] = row
                        visible[token] = true
                    end
                else
                    local bucket = item.pinned and rows or recent
                    bucket[#bucket + 1] = row
                end
            end
        end
    end
    table.move(recent, 1, #recent, #rows + 1, rows)
    for _, group in ipairs(groups) do
        rows[#rows + 1] = {id = group.id, label = group.title ~= '' and group.title or '工作区',
            expanded = not self.sessions_collapsed or self.history_search_expanded == true}
        table.move(group.pinned, 1, #group.pinned, #rows + 1, rows)
        table.move(group.recent, 1, #group.recent, #rows + 1, rows)
    end
    self.history_items = lookup
    self.history_visible = visible
    self.history_rows, self.history_running_labels = rows, running_labels
    if reset_expansion then assert(self.history:set_nodes(rows))
    else assert(self.history:refresh_nodes(rows)) end
end

function View:update_history(items, turns, unread)
    self.turns, self.unread = turns, unread
    if next(turns) then
        if not self.history_animation_start then
            self.history_animation_start, self.history_dots = xtimer.now_ms(), '.'
        end
    else
        self.history_animation_start = nil
    end
    self:refresh_history(items)
    self:sync_history_selection()
end

function View:animate_history()
    if not self.history_animation_start or not next(self.history_running_labels) then return end
    local ticks = (xtimer.now_ms() - self.history_animation_start) // history_dot_interval_ms
    local dots = ('.'):rep(ticks % 3 + 1)
    if dots == self.history_dots then return end
    self.history_dots = dots
    for row, title in pairs(self.history_running_labels) do row.label = title .. ' ' .. dots end
    assert(self.history:refresh_nodes(self.history_rows))
end

function View:sync_history_selection()
    local item = self.history_items[self.token]
    local can_edit = item and item.path ~= nil and not self.busy
    local selected = item and (not self.native_layout or self.history_visible[self.token]) and self.token or nil
    if self.history:get_selection() ~= selected then assert(self.history:set_selection(selected)) end
    if not self.history_actions then return end
    local enabled = can_edit == true
    if self.history_actions:is_enabled() ~= enabled then assert(self.history_actions:set_enabled(enabled)) end
    assert(self.window:set_text('pin', item and item.pinned and '取消置顶' or '置顶'))
end

function View:show_history_search(visible)
    assert(self.history_search:set_visible(visible))
    assert(self.history_caption:set_visible(not visible))
    self.history_search_visible = visible
    if visible then
        assert(self.history_search:focus())
    else
        assert(self.history_caption:set_text(self.history_query and self.history_query ~= '' and
            '历史会话 · 已筛选' or '历史会话'))
    end
end

function View:show_history_prompt(action)
    if action and not self.history_prompt then
        assert(self.window:push_shortcuts(self.composer))
        assert(self.window:set_shortcut('escape', {}, 'history_cancel'))
    elseif not action and not self.history_prompt then
        return
    end
    self.history_prompt = action
    local opening = action ~= nil
    local renaming = action == 'rename'
    if self.native_layout then
        for _, id in ipairs({'rename', 'rename_save', 'rename_cancel'}) do
            assert(self.window:find(id):set_visible(opening))
        end
        assert(self.window:find('activity'):set_visible(not opening))
        assert(self.window:find('actions'):set_visible(not opening))
        if opening then
            self.rename_title = assert(self.window:find('heading'):get_text())
            assert(self.history_edit:set_text(text.valid_utf8(self.history_items[self.token].title or ''):gsub('[%z\r\n]', ' ')))
            self.history_edit:focus()
        else
            if self.rename_title then assert(self.window:set_text('heading', self.rename_title)) end
            self.rename_title = nil
            assert(self.window:pop_shortcuts())
        end
        return
    end
    assert(self.history:set_visible(not opening))
    assert(self.history_actions:set_visible(not opening))
    assert(self.history_form:set_visible(opening))
    assert(self.conversation:set_enabled(not opening))
    assert(self.new_button:set_enabled(not opening))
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
        assert(self.window:pop_shortcuts())
    end
end

function View:handle_history_prompt(event)
    if event.action == 'history_cancel' then
        self:show_history_prompt(nil)
    elseif event.action == 'history_confirm' or (self.history_prompt == 'rename' and
        event.type == 'submit' and event.id == (self.native_layout and 'rename' or 'history_edit')) then
        local action = self.history_prompt
        local value = action == 'rename' and (event.text or assert(self.history_edit:get_text())) or ''
        if action == 'rename' and not value:find('%S') then
            assert(self.window:set_text(self.native_layout and 'heading' or 'history_question', '请输入会话名称'))
            self.history_edit:focus()
            return
        end
        self:show_history_prompt(nil)
        self.request = {self.token, action, self.profile, value}
    end
end

function View:show_conversation_actions()
    local item = self.history_items[self.token]
    local can_edit = item and item.path and not self.busy
    local logs = 'API 请求记录'
    local entries = can_edit and {item.pinned and '取消置顶' or '置顶', '重命名', logs, false, '删除'} or {logs}
    local choice = self.window:popup_menu_at(entries, 'actions', 'right')
    if not choice then return end
    if entries[choice] == logs then
        self.native_menu:show(4)
    elseif choice == 1 then
        self.request = {self.token, 'pin', self.profile, ''}
    elseif choice == 2 then
        self:show_history_prompt('rename')
    elseif choice == 5 and self.window:popup_menu_at({'确认删除'}, 'actions', 'right') == 1 then
        self.request = {self.token, 'delete', self.profile, ''}
    end
end

function View:update_models(result)
    local profiles = {}
    for i = 3, #result, 2 do
        profiles[#profiles + 1] = {name = result[i], key = result[i + 1]}
    end
    self.profiles = profiles
    self.profile = assert(tonumber(result[2]))
    assert(self.model:set_items(profile_names(profiles), self.profile))
    assert(self.model:set_enabled(not self.busy and #profiles > 0))
end

function View:set_status(status)
    assert(self.window:set_text(self.ids.status, status or ''))
end

function View:set_busy(busy)
    if self.busy == busy then return end
    self.busy = busy
    if busy then
        -- A selection queued after Send may already be visible in the native control.
        assert(self.model:set_value(self.profile))
    end
    if self.native_layout then
        assert(self.window:set_file_drop_target(not busy and 'composer' or nil))
        if busy then self:set_file_drag(false) end
    end
    assert(self.model:set_enabled(not busy and #self.profiles > 0))
    assert(self.reference:set_enabled(not busy))
    self:sync_history_selection()
end

function View:refresh_image_draft()
    local visible = #self.images > 0
    assert(self.image_draft:set_visible(visible))
    assert(self.transcript_panel:set_layout_insets({bottom = visible and 56 or 0}))
    for i, slot in ipairs(self.image_tiles) do
        local image = self.images[i]
        assert(slot.tile:set_visible(image ~= nil))
        assert(slot.preview:set_image(image and image.texture))
    end
    self:layout_welcome()
end

function View:handle_image_viewer(event)
    if not self.image_viewer then return false end
    if self.image_viewer:handle(event) then
        if not self.image_viewer.visible then self.zoomed_image = nil end
        return true
    end
    if self.history_prompt then return false end
    local draft = event.action and event.action:match('^chat%.open_draft_image_([1-4])$')
    local image, focus
    if draft then
        image, focus = self.images[tonumber(draft)], self.composer
    elseif event.action == 'chat.open_message_image' then
        image, focus = self.transcript_images[event.node_id], self.transcript
    else
        return false
    end
    if not image then return true end
    local position, limit = self.transcript:scroll_position()
    self.zoomed_image = {follow = position and limit - position <= 0.5}
    assert(self.image_viewer:open(image.texture, focus))
    return true
end

function View:image_status(message)
    assert(self.window:set_text(self.ids.status, message))
    assert(self.header:set_visible(not self.empty or message ~= ''))
end

function View:add_draft_image(bytes, media_type)
    if #self.images >= #self.image_tiles then
        self:image_status('每条消息最多添加 4 张图片。')
        return false
    end
    local texture, width, height = self.image_texture(bytes)
    if not texture then
        self:image_status('无法预览图片。')
        return false
    end
    self.images[#self.images + 1] = {bytes = bytes, media_type = media_type,
        texture = texture, width = width, height = height}
    self:image_status('')
    return true
end

function View:poll_image_paste()
    local changed = false
    while true do
        local png, err = self.take_image_paste()
        if not png then
            if err and not self.busy then self:image_status(err) end
            break
        end
        if not self.busy then
            changed = self:add_draft_image(png, 'image/png') or changed
        end
    end
    if changed then self:refresh_image_draft() end
end

function View:prompt_content(prompt)
    if not self.images or #self.images == 0 then
        return prompt:find('%S') and prompt or nil
    end
    local content = {}
    for _, image in ipairs(self.images) do
        content[#content + 1] = {type = 'image', source = {
            type = 'base64', media_type = image.media_type, data = xutils.base64_encode(image.bytes)}}
    end
    if prompt:find('%S') then content[#content + 1] = {type = 'text', text = prompt} end
    return content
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

function View:insert_reference(path, draft, first)
    path = reference_path(path, self.workspace)
    if path == '' or path:find('[%z\r\n"]') then
        assert(self.window:set_text(self.ids.status, '文件路径含有引号或换行，无法引用。'))
        return
    end
    local separator = first > 0 and not draft:sub(first, first):match('%s') and ' ' or ''
    if not self.composer:replace_selection(separator .. '@"' .. path .. '" ') then
        assert(self.window:set_text(self.ids.status, '无法在输入框插入文件引用。'))
    end
end

function View:choose_reference()
    local composer = self.composer
    if not composer:focus() then return end
    local first, last = composer:get_edit_selection()
    if first == nil then
        assert(self.window:set_text(self.ids.status, '无法读取输入位置。'))
        return
    end
    local draft = assert(composer:get_text())
    local path, err = self.window:open_file({title = '选择要引用的文件', directory = self.workspace})
    if self:should_close() then return end
    composer:focus()
    local restored = composer:get_text() == draft and composer:set_edit_selection(first, last)
    if not path then
        if err then assert(self.window:set_text(self.ids.status, '无法打开文件选择窗口。')) end
        return
    end
    if not restored then
        assert(self.window:set_text(self.ids.status, '无法在输入框插入文件引用。'))
        return
    end
    self:insert_reference(path, draft, first)
end

function View:set_file_drag(over)
    if over and not self.file_drag_hint then
        self.file_drag_hint = assert(self.window:find('composer_hint'):get_text())
        assert(self.window:set_text('composer_hint', '松开以添加文件'))
        assert(self.reference:set_text('↓'))
    elseif not over and self.file_drag_hint then
        assert(self.window:set_text('composer_hint', self.file_drag_hint))
        assert(self.reference:set_text('+'))
        self.file_drag_hint = nil
    end
end

function View:drop_file(path)
    local extension = path:lower():match('%.([a-z]+)$')
    if extension == 'png' or extension == 'jpg' or extension == 'jpeg' then
        if #self.images >= #self.image_tiles then
            self:image_status('每条消息最多添加 4 张图片。')
            return
        end
        local bytes, media = self.read_dropped_image(path)
        if not bytes then self:image_status('无法读取图片，支持 20 MiB 以内的 PNG 或 JPEG。')
        elseif self:add_draft_image(bytes, media) then self:refresh_image_draft() end
        return
    end
    local composer = self.composer
    if not composer:focus() then return end
    local first = composer:get_edit_selection()
    if first ~= nil then self:insert_reference(path, assert(composer:get_text()), first) end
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

function View:copy_turn(event)
    if self.history_prompt or self.zoomed_image or event.type ~= 'select' or
        event.action ~= 'chat.open_message_image' then return false end
    local parts = self.transcript_turns and self.transcript_turns[event.node_id]
    if not parts then return false end
    local copied = self.window:set_clipboard(table.concat(parts, '\n\n'))
    assert(self.window:set_text(self.ids.status, copied and '已复制本轮对话。' or '无法复制本轮对话。'))
    return true
end

function View:layout_welcome()
    if self.native_menu then self.native_menu:reflow() end
    local _, content_y, width = self.content:bounds()
    local _, composer_y = self.composer_panel:bounds()
    if self.images and #self.images > 0 then composer_y = composer_y - 68 end
    local space = composer_y - content_y
    if self.welcome_width == width and self.welcome_space == space and self.welcome_empty == self.empty then return end
    self.welcome_width, self.welcome_space, self.welcome_empty = width, space, self.empty
    local top = math.max(12, space * 0.32 - 32)
    local visible = self.empty and top + 70 <= space
    assert(self.welcome:set_bounds(0, top, width, 140))
    assert(self.welcome:set_visible(visible))
    local show_actions = visible and width >= 260 and top + 137 <= space
    assert(self.welcome_actions:set_visible(show_actions))
    if not show_actions then return end
    local row_width = math.min(width, 452)
    local button_width = (row_width - 20) / 3
    assert(self.welcome_actions:set_bounds((width - row_width) / 2, 99, row_width, 38))
    for i, entry in ipairs(self.starters) do
        assert(entry.widget:set_bounds((i - 1) * (button_width + 10), 0, button_width, 38))
    end
end

function View:insert_starter(action)
    for _, entry in ipairs(self.starters) do
        if entry.action == action then
            local editor = self.composer
            local draft = assert(editor:get_text())
            if editor:focus() then
                assert(editor:set_edit_selection(#draft))
                assert(editor:replace_selection((draft == '' and '' or '\n\n') .. entry.prompt))
            end
            return
        end
    end
end

function M.open(xui, items, profiles, session_token, self_test, native_theme, settings, workspace)
    local selection_color = xutils.get_config('XUI_TEXT_SELECTION_COLOR')
    if selection_color == '' then selection_color = nil end
    if selection_color then
        assert((#selection_color == 7 or #selection_color == 9) and selection_color:match('^#%x+$'),
            'XUI_TEXT_SELECTION_COLOR must be #RRGGBB or #RRGGBBAA')
    end
    local window, set_native_theme, take_image_paste, image_texture, read_dropped_image
    if native_theme then
        local restored_theme
        window, set_native_theme, restored_theme = xui.open(native_theme, true)
        assert(window, set_native_theme)
        assert(window:enable_image_paste('editor'))
        take_image_paste = function()
            local data, err = window:take_image_paste('editor')
            if err then return nil, '无法读取剪贴板图片。' end
            return data
        end
        image_texture = function(bytes) return window:image_texture(bytes) end
        read_dropped_image = require('xui').read_image_file
        native_theme = restored_theme or native_theme
    else window = assert(xui.open(940, 650, 'Codua · Lua UI')) end
    local function apply_selection_color()
        if selection_color then assert(window:set_theme({tree = {text_selection = selection_color}})) end
    end
    apply_selection_color()
    local ids = native_theme and native_ids or lua_ids
    local view = setmetatable({window = window, profiles = profiles, profile = 1, busy = false,
        session_token = session_token, token = 'new', self_test = self_test, workspace = workspace or xutils.cwd(),
        native_layout = native_theme ~= nil, ids = ids,
        turns = {}, unread = {}, drafts = {},
        transcript_generation = 0, transcript_blocks = setmetatable({}, {__mode = 'k'})}, View)
    if not native_theme then
        assert(window:load_layout(assert(xutils.json_pack(layout))))
        assert(window:attach_splitter('history_divider', 'sidebar', 'conversation',
            {position = 212, first_min = 148, second_min = 340}))
        assert(window:attach_edit(ids.composer, '', 'multiline'))
        view.history_actions = assert(window:find('history_actions'))
        view.history_form = assert(window:find('history_prompt'))
        view.history_cancel = assert(window:find('history_cancel'))
        view.new_button = assert(window:find('new'))
        view.conversation = assert(window:find('conversation'))
        view.history_edit = assert(window:find('history_edit'))
        assert(view.history_edit:attach_edit(''))
        assert(view.history_form:set_visible(false))
    end
    view.transcript = assert(window:find('transcript'))
    if native_theme then
        assert(view.transcript:set_tree_copy_enabled(true))
        view.history_search = assert(window:find('search'))
        view.history_caption = assert(window:find('caption'))
        view.transcript_panel = assert(window:find('transcript_frame'))
        view.image_draft = assert(window:find('image_draft'))
        view.body = assert(window:find('body'))
        view.image_viewer = require('xui.helpers').image_viewer(window, {
            panel = assert(window:find('image_viewer')), picture = assert(window:find('image_viewer_picture')),
            close = assert(window:find('image_viewer_close')), content = view.body, action = 'chat.close_image',
            insets = {left = 24, right = 24, top = 46, bottom = 24},
        })
        view.transcript_images = {}
        view.images, view.image_tiles = {}, {}
        view.take_image_paste, view.image_texture = take_image_paste, image_texture
        view.read_dropped_image = read_dropped_image
        assert(window:set_file_drop_target('composer'))
        for i = 1, 4 do
            view.image_tiles[i] = {tile = assert(window:find('image_tile_' .. i)),
                preview = assert(window:find('image_preview_' .. i))}
            assert(view.image_tiles[i].preview:set_image_fit('contain'))
        end
        view.welcome = assert(window:find('welcome'))
        view.welcome_actions = assert(window:find('welcome_actions'))
        view.content = assert(window:find('conversation_content'))
        view.history_edit = assert(window:find('rename'))
        view.composer_panel = assert(window:find('composer'))
        view.permission_mode = assert(window:find('composer_mode'))
        view.permission_panel = assert(window:find('permission'))
        view.permission_input = assert(window:find('permission_input'))
        view.header = assert(window:find('conversation_header'))
        view.empty = true
        view.starters = {}
        for i, entry in ipairs(starters) do
            view.starters[i] = {action = 'chat.' .. entry.id, prompt = entry.prompt, widget = assert(window:find(entry.id))}
        end
        assert(window:set_text('workspace', text.valid_utf8(pathutil.basename(view.workspace) or '工作区')))
    else
        assert(view.transcript:set_focus_enabled(false))
    end
    view.composer = assert(window:find(ids.composer))
    view.suggestions = assert(window:find('suggestions'))
    view.suggest_list = assert(window:find('suggest_list'))
    view.model = assert(window:find(ids.model))
    assert(view.model:set_items(profile_names(profiles), 1))
    view.reference = assert(window:find(ids.reference))
    view.history = assert(window:find('history'))
    if native_theme then
        local function apply_theme(theme)
            if not theme then return set_native_theme() end
            local ok, message = set_native_theme(theme, true)
            if not ok then return false, message end
            apply_selection_color()
            return view:render_transcript(view.transcript_owner, view.transcript_partial), message
        end
        view.native_menu = require('xagent.ui.xui_native_menu').new(view, native_theme, apply_theme, settings)
    end
    if #profiles == 0 then assert(view.model:set_enabled(false)) end
    assert(window:set_shortcut('enter', {'primary'}, 'send_prompt', ids.composer))
    if native_theme then view:layout_welcome()
    else view.composer:focus() end
    view:refresh_history(items)
    view:sync_history_selection()
    return view
end

function View:show_permission(pending)
    if self.permission == pending then return end
    self.permission = pending
    if pending then
        assert(self.window:set_text('permission_title', 'Ask · 是否允许调用 ' .. pending.name .. '？'))
        assert(self.permission_input:set_text(assert(xutils.json_pack(pending.input))))
        self.permission_input:set_edit_selection(0)
    end
    assert(self.permission_panel:set_visible(pending ~= nil))
end

function View:step()
    assert(self.window:step())
    if self.window:should_close() then return true end
    if self.native_layout then
        if self.native_menu.model_editor.draft then
            self.native_menu.model_editor:layout()
        elseif self.zoomed_image then
            self.image_viewer:layout()
        else
            self:layout_welcome()
            self:poll_image_paste()
        end
    end
    if self.self_test then
        if self.native_layout then
            assert(self.permission_mode:get_value() == 2)
            assert(self.permission_mode:set_value(1) and self.permission_mode:get_value() == 1)
            self:show_permission({name = 'Read', input = {path = 'sample.lua'}})
            assert(self.permission_input:get_text():find('sample.lua', 1, true))
            self:show_permission(nil)
            assert(self.permission_mode:set_value(2))
        end
        assert(self.composer:set_text('/'))
        completion.handle(self, {type = 'change', id = self.ids.composer})
        assert(self.suggest_list:focus() and self.suggest_list:has_focus())
        completion.step(self)
        assert(self.composer:has_focus() and not self.suggest_list:has_focus())
        assert(self.suggest_list:get_selection() == '1')
        assert(completion.handle(self, {action = 'suggest_down'}) and self.completion.index == 2)
        assert(completion.handle(self, {action = 'suggest_up'}) and self.completion.index == 1)
        assert(completion.handle(self, {action = 'suggest_escape'}) and not self.completion)
        assert(self.composer:get_text() == '/')
        assert(self.composer:set_text('/rol'))
        completion.handle(self, {type = 'change', id = self.ids.composer})
        assert(completion.handle(self, {action = 'suggest_tab'}))
        assert(self.composer:get_text() == '/role ')
        assert(self.composer:set_text('查看 @scripts/xag'))
        completion.handle(self, {type = 'change', id = self.ids.composer})
        assert(self.completion.items[1].is_dir)
        assert(completion.handle(self, {action = 'suggest_enter'}))
        assert(self.composer:get_text() == '查看 @scripts/xagent/')
        assert(self.composer:set_text('查看 @scripts/xagent/ui/xui_comple'))
        completion.handle(self, {type = 'change', id = self.ids.composer})
        assert(completion.handle(self, {action = 'suggest_pick', node_id = '1'}))
        assert(self.composer:get_text() == '查看 @scripts/xagent/ui/xui_completion.lua ')
        assert(self.composer:set_text('查看 @xui_completion.lua'))
        completion.handle(self, {type = 'change', id = self.ids.composer})
        while not self.file_index.finished do completion.step(self) end
        assert(self.completion.items[1].desc == 'scripts/xagent/ui')
        assert(self.suggest_list:get_selection() == '1')
        assert(completion.handle(self, {action = 'suggest_enter'}))
        assert(self.composer:get_text() == '查看 @scripts/xagent/ui/xui_completion.lua ')
        assert(self.composer:set_text('中文示例 🙂'))
        assert(self.composer:get_text() == '中文示例 🙂')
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
        if self.native_layout then
            event.action = native_actions[event.action] or event.action
            if event.action == 'chat.rename_save' then event.action = 'history_confirm' end
            if event.action == 'chat.rename_cancel' then event.action = 'history_cancel' end
        end
        if event.type == 'click' and self.permission and
            (event.action == 'permission.allow' or event.action == 'permission.deny') then
            local pending = self.permission
            self:show_permission(nil)
            pending.resolve(event.action == 'permission.allow')
        elseif self.native_menu and self.native_menu.model_editor:handle(event) then
        elseif completion.handle(self, event) then
        elseif self.native_layout and event.type == 'file_drag_leave' then
            self:set_file_drag(false)
        elseif self.native_layout and (event.type == 'file_drag_enter' or event.type == 'file_drop') then
            if not self.busy and not self.request and not self.history_prompt and not self.zoomed_image then
                if event.type == 'file_drag_enter' then self:set_file_drag(true)
                else self:drop_file(event.path) end
            end
        elseif self:copy_turn(event) or self:handle_image_viewer(event) then
        elseif self.native_layout and event.type == 'click' and event.action == 'chat.show_sidebar' then
            local collapsed = not self.history_collapsed
            assert(self.window:set_splitter_collapsed('divider', collapsed))
            self.history_collapsed = collapsed
            self:layout_welcome()
        elseif self.native_layout and event.type == 'click' and event.action == 'chat.show_history_search' then
            if not self.history_collapsed then self:show_history_search(true) end
        elseif self.native_layout and event.type == 'click' and event.action == 'chat.collapse_sidebar' then
            self.sessions_collapsed = not self.sessions_collapsed
            self.history_search_expanded = false
            assert(self.window:set_text('collapse_sidebar', self.sessions_collapsed and '▸' or '▾'))
            self:refresh_history(self.history_source, true)
            self:sync_history_selection()
        elseif self.history_prompt then
            self:handle_history_prompt(event)
        elseif self.native_menu and self.native_menu:handle(event) then
            self:layout_welcome()
        elseif event.type == 'context_menu' and not self.native_layout then
            self:show_transcript_menu(event)
        elseif event.action == 'send' and self.busy then
            if self.request and self.request[2] == 'send' then
                -- Both clicks arrived before dispatch. Keep the draft for editing.
                self.request = nil
                self:set_busy(false)
            elseif not self.request then
                self.cancel = true
            end
        elseif not self.request and (event.action == 'new' or event.action == 'open') then
            local token = event.action == 'new' and 'new' or event.node_id
            if token and (event.action == 'new' or self.history_items[token]) then
                self.composer:focus()
                self.request = {token, 'open', self.profile, ''}
            end
        elseif self.native_layout and event.type == 'change' and event.id == 'search' then
            local was_expanded = self.history_search_expanded == true
            self.history_query = (event.text or ''):lower()
            self.history_search_expanded = self.history_query ~= ''
            self:refresh_history(self.history_source, self.sessions_collapsed and
                was_expanded ~= self.history_search_expanded)
            self:sync_history_selection()
        elseif event.type == 'change' and event.id == self.ids.model then
            if not self.busy and self.profiles[event.value] and self.profile ~= event.value then
                self.profile = event.value
                if self.on_model_change then self.on_model_change() end
            end
        elseif not self.busy and not self.request then
            local remove_image = self.native_layout and event.action and event.action:match('^chat%.remove_image_([1-4])$')
            if remove_image then
                local index = tonumber(remove_image)
                if self.images[index] then
                    table.remove(self.images, index)
                    self:refresh_image_draft()
                end
                self.composer:focus()
            elseif self.history_items[self.token] and (event.action == 'rename' or event.action == 'delete') then
                self:show_history_prompt(event.action)
            elseif self.history_items[self.token] and event.action == 'pin' then
                self.request = {self.token, 'pin', self.profile, ''}
            elseif event.action == 'reference' then
                self:choose_reference()
            elseif self.native_layout and event.action == 'chat.actions' then
                self:show_conversation_actions()
            elseif event.action == 'send' or event.action == 'send_prompt' then
                if event.action == 'send' then self.composer:focus() end
                local prompt = self:prompt_content(assert(self.composer:get_text()))
                if type(prompt) == 'string' and prompt:match('^/mcp%s*$') and self.native_menu then
                    self.native_menu:show(3)
                    assert(self.composer:set_text(''))
                elseif type(prompt) == 'string' and (prompt:match('^/new%s*$') or prompt:match('^/clear%s*$')) then
                    assert(self.composer:set_text(''))
                    self.request = {'new', 'open', self.profile, ''}
                elseif prompt then
                    self.request = {self.token, 'send', self.profile, prompt}
                    self:set_busy(true)
                end
            elseif self.native_layout and event.type == 'click' then
                self:insert_starter(event.action)
            end
        end
    end
    if self.native_menu then
        self.native_menu:poll_watch()
        self.native_menu:poll_logs()
        self.native_menu:poll_mcp()
    end
    if self.history_search_visible and (self.history_collapsed or not self.history_search:has_focus()) then
        self:show_history_search(false)
    end
    completion.step(self)
    self:animate_history()
    return true
end

function View:poll_request()
    local request = self.request
    self.request = nil
    if request then return table.unpack(request) end
end

function View:take_cancel()
    local cancel = self.cancel
    self.cancel = nil
    return cancel
end

local roles = { assistant = 'codua', system = '系统', error = '错误' }

local palettes = {
    light = {accent = '#126F64', command = '#007A84', output = '#617478', code = '#EEF3F2',
        table_header = '#EFF7F4', table_border = '#D7E0DE', syntax = {238, 243, 242}},
    dark = {accent = '#DEC3D5', command = '#DAC5D2', output = '#C6B3BF', code = '#382D35',
        table_header = '#473740', table_border = '#5D4955', syntax = {56, 45, 53}},
}

local function append_message(rows, key, role, blocks, palette, images)
    if roles[role] then
        local color = role == 'error' and (palette == palettes.dark and '#FF9999' or '#B42318') or palette.accent
        rows[#rows + 1] = {id = key .. ':role', label = roles[role], foreground = color}
    end
    for index, block in ipairs(blocks) do
        local code = block.kind == 'code'
        local colors = {}
        for _, span in ipairs(block.syntax or {}) do
            local rgba = source.color(span.kind, palette.syntax)
            local color = span.kind == 'link' and palette.command or rgba and ('#%02X%02X%02X'):format(table.unpack(rgba))
            if color then colors[#colors + 1] = {span.first - 1, span.last, color} end
        end
        local id = key .. ':' .. index
        if block.image then images[id] = block.image end
        rows[#rows + 1] = {
            id = id,
            label = block.label,
            depth = block.depth,
            expanded = block.expanded,
            kind = block.kind,
            heading = block.heading,
            language = block.language,
            bold = block.bold,
            bubble = role == 'user',
            foreground = role == 'tool' and not code and palette.command or role == 'tool_result' and not code and palette.output or nil,
            background = code and palette.code or block.table_header and palette.table_header or nil,
            caption = code and palette.accent or nil,
            table_columns = block.table_columns,
            table_border = block.table_columns and palette.table_border or nil,
            colors = #colors > 0 and colors or nil,
            image = block.image and block.image.texture,
        }
    end
    rows[#rows + 1] = {id = key .. ':space', label = ''}
end

local function message_sections(role, content, image_texture)
    local sections, parts = {}, {}
    local function flush()
        if #parts == 0 then return end
        local cleaned = rich_text.clean(table.concat(parts, '\n'), role == 'assistant')
        sections[#sections + 1] = {role = role, copy_text = cleaned,
            rows = role == 'assistant' and rich_text.blocks(cleaned) or {{label = cleaned}}}
        parts = {}
    end
    if type(content) == 'string' then
        parts[1] = content
    elseif type(content) == 'table' then
        for _, block in ipairs(content) do
            if type(block) == 'table' then
                if block.type == 'tool_use' then
                    flush()
                    local rows = rich_text.tool_call(block.name, block.input)
                    local copy = {}
                    for i, row in ipairs(rows) do
                        copy[i] = (row.language and row.language .. '\n' or '') .. row.label
                    end
                    sections[#sections + 1] = {role = 'tool', copy_text = table.concat(copy, '\n'), rows = rows}
                elseif block.type == 'tool_result' then
                    flush()
                    local value = type(block.content) == 'string' and block.content or '[结果]'
                    sections[#sections + 1] = {role = 'tool_result', copy_text = rich_text.clean(value, true),
                        rows = rich_text.tool_blocks(value)}
                elseif block.type == 'image' then
                    local source = block.source
                    local data = image_texture and type(source) == 'table' and source.type == 'base64' and source.data
                    local png = type(data) == 'string' and #data <= 28 * 1024 * 1024 and xutils.base64_decode(data)
                    local texture, width, height
                    if png then texture, width, height = image_texture(png) end
                    if texture then
                        flush()
                        sections[#sections + 1] = {role = role, copy_text = '[图片]', rows = {{label = '[图片]',
                            image = {texture = texture, width = width, height = height}}}}
                    else
                        parts[#parts + 1] = '[图片]'
                    end
                elseif type(block.text) == 'string' then
                    if role ~= 'user' or block.text:sub(1, 17) ~= '<system-reminder>' then
                        parts[#parts + 1] = block.text
                    end
                else
                    parts[#parts + 1] = '[内容]'
                end
            end
        end
    end
    flush()
    return sections
end

function View:render_transcript(current, partial)
    local switching = current ~= self.transcript_owner
    local messages = current and current.transcript or {}
    local previous = self.transcript_frame or {}
    local frame = {}
    local theme = self.native_menu and self.native_menu.theme or 'light'
    local palette = theme == 'dark' and palettes.dark or palettes.light
    local changed = switching or #messages ~= #previous or partial ~= self.transcript_partial or
        palette ~= self.transcript_palette
    for index, message in ipairs(messages) do
        local role = message.role
        local content = message.content
        local cached = self.transcript_blocks[message]
        if not cached or cached.content ~= content or cached.role ~= role then
            cached = {content = content, role = role, user_input = is_user_input(message),
                sections = message_sections(role, content, self.image_texture)}
            self.transcript_blocks[message] = cached
        end
        frame[index] = cached
        if cached ~= previous[index] then changed = true end
    end
    if not changed then return true end

    local generation = switching and self.transcript_generation + 1 or self.transcript_generation
    local prefix, rows, images, turns = generation .. ':', {}, {}, {}
    local turn_parts = {}
    local turn_start = 1
    local function append_copy(index)
        if #turn_parts > 0 then
            local id = prefix .. index .. ':copy'
            rows[#rows + 1] = {id = id, label = '', kind = 'copy_action'}
            for row = turn_start, #rows do rows[row].action_group = turn_start end
            turns[id] = turn_parts
        end
        turn_parts = {}
        turn_start = #rows + 1
    end
    for index, message in ipairs(frame) do
        if message.user_input then append_copy(index - 1) end
        for section_index, section in ipairs(message.sections) do
            append_message(rows, prefix .. index .. ':' .. section_index, section.role, section.rows, palette, images)
            if section.copy_text:find('%S') then turn_parts[#turn_parts + 1] = section.copy_text end
        end
    end
    if partial and partial ~= '' then
        local cleaned = rich_text.clean(partial, true)
        append_message(rows, prefix .. (#messages + 1) .. ':1', 'assistant', rich_text.blocks(cleaned), palette, images)
        if cleaned:find('%S') then turn_parts[#turn_parts + 1] = cleaned end
    end
    append_copy(#messages)
    local follow = self.zoomed_image and self.zoomed_image.follow
    local ok, err = self.transcript:set_rich_nodes(rows, (switching or follow) and 'end' or 'follow')
    if ok then
        self.transcript_owner, self.transcript_generation = current, generation
        self.transcript_frame, self.transcript_partial = frame, partial
        self.transcript_palette = palette
        self.transcript_images = images
        self.transcript_turns = turns
    end
    return ok, err
end

function View:receive(item, current, state, items)
    if self:should_close() then return false end
    if items then self:refresh_history(items) end
    local previous_token = self.token
    self.token = state.resolved or self.token
    local switching = self.token ~= previous_token or (self.token == 'new' and current ~= self.transcript_owner)
    if switching and self.native_menu and self.native_menu.page == 4 then
        self.native_menu:show(4)
    end
    if state.clear_input or switching then
        completion.update(self)
        local draft
        if state.clear_input then
            self.drafts[previous_token], self.drafts[self.token] = nil, nil
        else
            if state.discard_draft then
                self.drafts[previous_token] = nil
            elseif previous_token ~= 'new' then
                local value = assert(self.composer:get_text())
                local has_images = self.images and #self.images > 0
                self.drafts[previous_token] = (value ~= '' or has_images) and {value, self.images} or nil
            end
            draft = self.drafts[self.token]
            self.drafts[self.token] = nil
        end
        assert(self.composer:set_text(draft and draft[1] or ''))
        if self.images then
            self.images = draft and draft[2] or {}
            self:refresh_image_draft()
        end
    end
    if current and current.cwd and current.cwd ~= self.workspace then
        self.workspace = current.cwd
        if self.native_menu then
            assert(self.window:set_text('workspace', text.valid_utf8(pathutil.basename(self.workspace))))
            self.native_menu.directory = nil
            if self.native_menu.page == 1 then self.native_menu:show(1) end
        end
    end
    if items or self.token ~= previous_token then self:sync_history_selection() end
    local streaming = state.kind == 'stream'
    self:set_busy(streaming)
    local ready = self.native_layout and '↑' or '发送'
    assert(self.window:set_text('send', streaming and '停止' or ready))
    assert(self.window:set_text(self.ids.title, text.valid_utf8(tostring(item.title or '新对话')):gsub('%z', ' ')))
    self:set_status(state.status)
    if self.native_layout then
        local has_transcript = current and #current.transcript > 0 or false
        self.empty = not has_transcript
        self:layout_welcome()
        assert(self.transcript_panel:set_visible(has_transcript))
        assert(self.header:set_visible(has_transcript or (state.status or '') ~= ''))
    end
    return self:render_transcript(current, state.partial)
end

function View:should_close() return self.window:should_close() end
function View:test_passed() return self.passed end
function View:close()
    if self.native_menu then self.native_menu:watch(nil) end
    self.window:close()
end

return M
