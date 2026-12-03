local xutils = require('xutils')
local xwatch = require('xwatch')
local text = dofile('scripts/core/share/xtext.lua')
local path = dofile('scripts/core/share/xpath.lua')

local M = {}
local Menu = {}
Menu.__index = Menu

local pages = {'工作区文件', '模型设置', '工具与 MCP', 'API 请求记录', '外观设置'}
local catalogs = {'models', 'tools', 'logs'}
local themes = {{'dark', '深色'}, {'light', '浅色'}, {'classic', '经典浅色'}}

local function clean(value)
    return text.valid_utf8(tostring(value or '')):gsub('%z', '�')
end

function M.new(view, theme, apply_theme, settings, edit_model, edit_mcp)
    local window = view.window
    local conversation = assert(window:find('conversation'))
    local x, y, width, height = conversation:bounds()
    local cx, cy, cw, ch = view.content:bounds()
    return setmetatable({view = view, window = window, theme = theme, apply_theme = apply_theme,
        request = settings, edit_model = assert(edit_model), edit_mcp = assert(edit_mcp),
        panel = assert(window:find('inspector')), tree = assert(window:find('inspector_tree')),
        detail_edit = assert(window:find('inspector_detail')),
        conversation = conversation, left = cx - x, top = cy - y, right = x + width - cx - cw,
        bottom = y + height - cy - ch}, Menu)
end

function Menu:reflow()
    if not self.page and not self.inset then return end
    local _, _, width, height = self.conversation:bounds()
    local _, _, panel_width = self.panel:bounds()
    local inset = self.page and panel_width or 0
    if width == self.width and height == self.height and inset == self.inset then return end
    self.width, self.height, self.inset = width, height, inset
    assert(self.view.content:set_bounds(self.left, self.top,
        math.max(0, width - self.left - self.right - inset), math.max(0, height - self.top - self.bottom)))
    if self.page then
        self:layout_list()
        self:layout_add()
    end
end

function Menu:layout_list()
    local _, _, width, height = self.panel:bounds()
    local top = self.list_top or 70
    assert(self.tree:set_bounds(8, top, math.max(0, width - 16), math.max(0, height - top - 8)))
end

function Menu:layout_add()
    if self.page ~= 2 and self.page ~= 3 then return end
    local x, y = self.panel:bounds()
    local refresh_x, top, width, height = self.window:find('inspector_refresh'):bounds()
    local left = refresh_x
    if self.page == 3 then
        local close_x = self.window:find('inspector_close'):bounds()
        left = refresh_x - (close_x - refresh_x)
    end
    assert(self.window:find('inspector_add'):set_bounds(left - x, top - y, width, height))
end

function Menu:set_description(message)
    message = clean(message)
    assert(self.window:set_text('inspector_description', message))
    local top = (self.page == 2 or self.page == 3) and message == '' and 40 or 70
    if self.list_top ~= top then
        self.list_top = top
        self:layout_list()
    end
end

function Menu:watch(directory)
    if self.watcher and directory == self.watched_directory then return end
    if self.watcher then self.watcher:close() end
    self.watched_directory = directory
    self.watcher = directory and xwatch.open(directory) or nil
end

function Menu:poll_watch()
    if self.page ~= 1 or self.detail then return end
    local now = xtimer.now_ms()
    if now < (self.next_watch or 0) then return end
    self.next_watch = now + 150
    if self.watcher then
        local paths, structural, overflow = self.watcher:read(0)
        if paths then
            if not overflow then
                if not structural then return end
                local direct = false
                for _, changed in ipairs(paths) do
                    if not changed:find('/', 1, true) then direct = true; break end
                end
                if not direct then return end
            end
        else
            self:watch(nil)
        end
    else
        self.next_watch = now + 1000
    end
    self:show(1, true)
end

local function log_detail(reply)
    if reply[1] ~= 'ok' then return clean(reply[2]) end
    return clean(table.concat({reply[2], '请求', reply[3], '响应', reply[4]}, '\n\n'))
end

function Menu:poll_logs(force)
    if self.page ~= 4 then return end
    local now = xtimer.now_ms()
    if not force and now < (self.next_log_poll or 0) then return end
    self.next_log_poll = now + 300
    local result = self.request({'logs'})
    local snapshot = table.concat(result, '\0')
    if not force and snapshot == self.log_snapshot then return end
    self.log_snapshot = snapshot
    if self.log_entry then
        local detail = log_detail(self.request(self.log_entry))
        if detail ~= self.detail then
            self.detail = detail
            assert(self.detail_edit:set_text(detail))
        end
    else
        self:show(4, true, result)
    end
end

function Menu:poll_mcp()
    if self.page ~= 3 or self.detail or not self.mcp_connecting then return end
    local now = xtimer.now_ms()
    if now < (self.next_mcp_poll or 0) then return end
    self.next_mcp_poll = now + 300
    local result = self.request({'tools', 'compact'})
    if result[2] ~= 'connecting' then self:show(3, true, result) end
end

function Menu:show(page, refresh, catalog)
    self.page, self.detail, self.entries, self.log_entry = page, nil, {}, nil
    local window = self.window
    if page ~= 1 then self:watch(nil) end
    assert(self.panel:set_visible(page ~= nil))
    if not page then return end
    assert(self.detail_edit:set_visible(false))
    assert(self.tree:set_visible(true))
    local rows, folder_ids, description = {}, {}, ''
    local function add(label, entry, id, depth)
        id = id or tostring(#rows + 1)
        rows[#rows + 1] = {id = id, label = clean(label):gsub('[\r\n]', ' '), depth = depth}
        self.entries[id] = entry
        if entry.directory then folder_ids[#folder_ids + 1] = id end
    end
    if page == 1 then
        local directory = self.directory or self.view.workspace
        self:watch(directory)
        description = directory
        if directory ~= self.view.workspace then add('..', {directory = path.dirname(directory)}, 'parent') end
        local entries = xutils.list_dir(directory)
        if not entries then description = '无法读取目录。' end
        table.sort(entries or {}, function(a, b)
            if a.dir ~= b.dir then return a.dir end
            return a.name:lower() < b.name:lower()
        end)
        for _, entry in ipairs(entries or {}) do
            if entry.name ~= '.' and entry.name ~= '..' then
                local target = directory .. '/' .. entry.name
                add(entry.name, entry.dir and {directory = target} or {file = target}, target)
            end
        end
    else
        local result = catalog or self.request({catalogs[page - 1], page == 3 and 'compact' or nil})
        if page == 3 then self.mcp_connecting = result[1] == 'ok' and result[2] == 'connecting' end
        if page == 4 then self.log_snapshot = table.concat(result, '\0') end
        if result[1] ~= 'ok' then description = result[2]
        elseif page == 2 then
            description = #result == 2 and '暂无模型' or ''
            for i = 3, #result, 2 do add(result[i], {model_key = result[i + 1]}) end
        elseif page == 3 then
            local has_server, builtin = false, false
            for i = 3, #result, 3 do
                local kind, name, label = result[i], result[i + 1], result[i + 2]
                if kind == 'mcp' then
                    has_server = true
                    add(label, {mcp_key = name}, 'mcp:' .. name)
                elseif kind == 'remote' then
                    add(label, {text = label}, nil, 1)
                elseif kind == 'builtin' then
                    if not builtin then add('内置工具', {}, 'builtin'); builtin = true end
                    add(name, {text = label}, 'builtin:' .. name, 1)
                else
                    add(label, {text = label})
                end
            end
            description = self.mcp_connecting and '正在连接 MCP…' or (has_server and '' or '暂无 MCP 服务器')
        else
            description = #result == 2 and '本次运行暂无 API 请求' or
                (result[2] == 'pending' and '有请求进行中' or '选择请求查看详情')
            for i = 3, #result, 2 do add(result[i + 1], {'log-read', result[i]}, result[i]) end
        end
    end
    assert(window:set_text('inspector_title', page == 3 and 'MCP 服务器' or pages[page]))
    self:set_description(description)
    self:layout_add()
    assert(window:find('inspector_add'):set_visible(page == 2 or page == 3))
    assert(window:find('inspector_action'):set_visible(false))
    assert(window:find('inspector_refresh'):set_visible(page == 3 or page == 4))
    if refresh then assert(self.tree:refresh_nodes(rows))
    else assert(self.tree:set_nodes(rows)) end
    assert(self.tree:set_folder_icons(folder_ids))
end

function Menu:active_model_key()
    local profile = self.view.profiles[self.view.profile]
    return profile and (profile.key or tostring(self.view.profile)) or ''
end

function Menu:refresh_mcp()
    local result = self.request({'mcp-reload', '', '', '', '', '', '', tostring(self.view.profile)})
    if result[1] == 'ok' then self:show(3, true)
    else self:set_description(result[2]) end
end

function Menu:open_model(key)
    local function status(message)
        self:set_description(message)
    end
    if self.view.busy or self.view.request then
        status('请在本轮回复结束后修改模型设置。')
        return
    end
    local values, operation, has_token = {'', 'https://', '', '', '', ''}, 'add', false
    if key then
        local reply = self.request({'model-form', key})
        if reply[1] ~= 'ok' then status(reply[2]); return end
        values = {table.unpack(reply, 2, 7)}
        operation, has_token = reply[8], reply[9] == '1'
    end
    local active_key = self:active_model_key()
    local result
    local outcome, error_message = self.edit_model(self.theme, values, operation, has_token, function(fields)
        for i, value in ipairs(fields) do fields[i] = value:match('^%s*(.-)%s*$') end
        result = self.request({key and 'model-save' or 'model-add', key or '',
            fields[1], fields[2], fields[3], fields[4], fields[5], fields[6], active_key, 'form'})
        if result[1] ~= 'ok' then return result[2] end
    end)
    if outcome == 'delete' or outcome == 'restore' then
        result = self.request({'model-' .. outcome, key, '', '', '', '', '', '', active_key})
    elseif outcome ~= 'saved' then
        assert(self.tree:set_selection(nil))
        if error_message then status(error_message) end
        return
    end
    if result[1] ~= 'ok' then status(result[2]); return end
    self.view:update_models(result)
    self:show(2)
end

function Menu:open_mcp(key)
    local function status(message)
        self:set_description(message)
    end
    local values, has_secrets = {'', 'http', '', '[]', ''}, false
    if key then
        local reply = self.request({'mcp-read', key})
        if reply[1] ~= 'ok' then status(reply[2]); return end
        if reply[6] == 'project' then
            self:show_detail(table.concat({reply[2], reply[3], reply[4], '项目配置 · .mcp.json'}, '\n'))
            return
        end
        values, has_secrets = {reply[2], reply[3], reply[4], reply[5], ''}, reply[7] == '1'
    end
    if self.view.busy or self.view.request or self.mcp_connecting then
        status('请在当前请求或 MCP 连接结束后重试。')
        return
    end
    local profile = tostring(self.view.profile)
    local result
    local outcome, error_message = self.edit_mcp(self.theme, values, key and 'delete' or 'add', has_secrets,
        function(fields)
            for i, value in ipairs(fields) do fields[i] = value:match('^%s*(.-)%s*$') end
            result = self.request({'mcp-save', key or '', fields[1], fields[2], fields[3], fields[4], fields[5], profile})
            if result[1] ~= 'ok' then return result[2] end
        end)
    if outcome == 'delete' then
        result = self.request({'mcp-delete', key, '', '', '', '', '', profile})
    elseif outcome ~= 'saved' then
        assert(self.tree:set_selection(nil))
        if error_message then status(error_message) end
        return
    end
    if result[1] == 'ok' then self:show(3, true)
    else status(result[2]) end
end

function Menu:select(id)
    local entry = self.entries[id]
    if not entry then return end
    if self.page == 2 then
        self:open_model(entry.model_key)
        return
    end
    if entry.mcp_key then self:open_mcp(entry.mcp_key); return end
    if entry.directory then
        self.directory = entry.directory
        self:show(1)
        return
    end
    local detail = entry.file or entry.text
    if entry[1] then
        local reply = self.request(entry)
        if entry[1] == 'log-read' then
            self.log_entry, detail = entry, log_detail(reply)
        elseif reply[1] ~= 'ok' then detail = reply[2]
        else
            detail = table.concat({reply[2], reply[3], reply[4], reply[6]}, '\n')
        end
    end
    if detail then self:show_detail(detail) end
end

function Menu:show_detail(detail)
    self.detail, self.entries = clean(detail), {}
    assert(self.window:set_text('inspector_description', '详情'))
    if self.page then
        assert(self.window:find('inspector_add'):set_visible(false))
        assert(self.window:find('inspector_action'):set_visible(true))
    end
    if self.page == 3 then
        assert(self.window:find('inspector_refresh'):set_visible(false))
    end
    assert(self.tree:set_visible(false))
    assert(self.detail_edit:set_text(self.detail))
    assert(self.detail_edit:set_visible(true))
    self.detail_edit:focus()
    self.detail_edit:set_edit_selection(0)
end

function Menu:pick_workspace()
    if self.view.busy or self.view.request then return end
    local directory = self.window:select_folder({title = '选择工作区', directory = self.view.workspace})
    if directory then
        self.directory = nil
        self.view.request = {self.view.token, 'workspace', self.view.profile, directory}
    end
end

function Menu:handle(event)
    local action = event.action
    local window = self.window
    if action == 'chat.main_menu' then
        local choice = window:popup_menu_at(pages, 'main_menu', 'right')
        if choice == #pages then
            local items = {}
            for i, theme in ipairs(themes) do items[i] = {label = theme[2], checked = self.theme == theme[1]} end
            local index = window:popup_menu_at(items, 'main_menu', 'right')
            if index then
                self.theme = themes[index][1]
                assert(self.apply_theme(self.theme))
            end
        elseif choice then
            self.directory = nil
            self:show(choice)
        end
    elseif action == 'chat.workspace.pick' then
        self:pick_workspace()
    elseif action == 'chat.inspector_close' then
        self:show(nil)
    elseif action == 'chat.inspector_select' and self.page then
        self:select(event.node_id)
    elseif action == 'chat.inspector_action' and self.detail then
        self:show(self.page)
    elseif action == 'chat.inspector_add' and self.page == 2 then
        self:open_model()
    elseif action == 'chat.inspector_add' and self.page == 3 then
        self:open_mcp()
    elseif action == 'chat.inspector_refresh' and self.page == 3 then
        self:refresh_mcp()
    elseif action == 'chat.inspector_refresh' and self.page == 4 then
        self:poll_logs(true)
    else
        return false
    end
    return true
end

return M
