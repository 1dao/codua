local search = require('xagent.ui.xui_file_search')
local complete = require('xagent.ui.complete')
local utils = require('xutils')
local M = {}
local keys = {'up', 'down', 'tab', 'enter', 'escape'}
local builtins = {
    {name='role', desc='查看或切换角色'},
    {name='context', desc='查看上下文用量'},
    {name='compact', desc='压缩上下文'},
    {name='help', desc='查看输入帮助'},
    {name='new', desc='新会话'},
}

-- Parallel sessions may use different projects. Keep their skill lists local.
function M.skills(cwd)
    return require('xagent.skills.loader').load_all(cwd).skills
end

local function compute(view, input)
    local menu = complete.compute(input, {
        quoted_paths = true,
        slash_items = function()
            local items = {table.unpack(builtins)}
            if view.native_menu then items[#items+1] = {name='mcp', desc='打开 MCP 管理面板'} end
            view.completion_skills = view.completion_skills or M.skills(view.workspace)
            for _, skill in ipairs(view.completion_skills) do
                items[#items+1] = {name=skill.name, desc=skill.description}
            end
            return items
        end,
        list_dir = function(dir)
            dir = dir:gsub('\\', '/')
            if dir:match('^/') or dir:find(':') or ('/' .. dir):find('/../', 1, true) then return {} end
            local path = view.workspace .. '/' .. dir
            if view.completion_path ~= path then
                local children = {}
                for _, entry in ipairs(utils.list_dir(path) or {}) do
                    if entry.name ~= '.' and entry.name ~= '..' then
                        children[#children+1] = entry.name .. (entry.dir and '/' or '')
                    end
                end
                view.completion_path, view.completion_children = path, children
            end
            return view.completion_children
        end,
    })
    local token = complete.detect(input, true)
    if token and token.kind == 'at' and token.dir_part == '' and token.leaf ~= ''
        and token.leaf:sub(1, 1) ~= '.' then
        local index = view.file_index
        if not index or index.root ~= view.workspace or
            (index.finished and xtimer.now_ms() - index.finished > 5000 and not view.search_input) then
            index = search.new(view.workspace)
            view.file_index = index
            search.advance(index, utils.list_dir, xtimer.now_ms)
        end
        view.search_input = input
        local items = search.search(index, token.leaf, menu and menu.items)
        if #items == 0 then return nil end
        return {kind = 'at', items = items, prefix = token.prefix, dir_part = ''}
    end
    view.search_input = nil
    return menu
end

local function layout(view)
    local parent = view.content or view.conversation
    local _, y, width = parent:bounds()
    local _, top = (view.composer_panel or view.composer):bounds()
    local lift = view.images and #view.images > 0 and 68 or 0
    local bottom = top - y - lift - 5
    local height = math.min(bottom, 14 + math.min(8, #view.completion.items) * view.row_height)
    local w = width - (view.native_layout and 0 or 20)
    if view.popup_w == w and view.popup_h == height and view.popup_bottom == bottom then return end
    view.popup_w, view.popup_h, view.popup_bottom = w, height, bottom
    assert(view.suggestions:set_bounds(view.native_layout and 0 or 4, bottom - height,
        math.max(1, w), math.max(1, height)))
end

local function select_item(view)
    local menu = view.completion
    assert(view.suggest_list:set_selection(tostring(menu.index)))
    local scroll = view.suggest_list:scroll_position()
    local _, _, _, height = view.suggest_list:bounds()
    local top = (menu.index - 1) * view.row_height
    if top < scroll then
        assert(view.suggest_list:scroll_to(top))
    elseif top + view.row_height > scroll + height then
        assert(view.suggest_list:scroll_to(top + view.row_height - height))
    end
end

local function draw(view)
    local menu = view.completion
    assert(view.suggestions:set_visible(menu ~= nil))
    if not menu then return end
    view.row_height = view.window:get_theme().tree.row_height
    layout(view)
    local muted = view.native_menu and view.native_menu.theme == 'dark' and '#BBAEB6' or '#858B93'
    local rows, folder_ids = {}, {}
    for i, item in ipairs(menu.items) do
        if item.is_dir then folder_ids[#folder_ids + 1] = tostring(i) end
        local icon = menu.kind == 'at' and not item.is_dir and '📄  ' or ''
        local name = icon .. item.label
        local detail = (item.desc or ''):gsub('%s+', ' ')
        local label = detail == '' and name or name .. '   ' .. detail
        rows[i] = {id = tostring(i), label = label,
            colors = detail ~= '' and {{#name, #label, muted}} or nil}
    end
    assert(view.suggest_list:set_rich_nodes(rows, 'top'))
    assert(view.suggest_list:set_folder_icons(folder_ids))
    select_item(view)
end

function M.step(view)
    if view.completion then
        -- A scrollbar press can focus the rich tree without picking a row.
        -- Return keyboard focus to the editor, keeping tree hover and selection.
        if view.suggest_list:has_focus() then view.composer:focus() end
        layout(view)
    end
    local index = view.file_index
    if not view.search_input or index.finished then return end
    local changed = search.advance(index, utils.list_dir, xtimer.now_ms)
    if not index.dirs[index.next_dir] then index.finished = xtimer.now_ms() end
    if changed then M.update(view, view.search_input) end
end

function M.update(view, input)
    if not input then view.search_input = nil end
    local old = view.completion
    local menu = input and compute(view, input)
    if menu then
        menu.index, menu.input = 1, input
        if old and old.input == input then
            local same = #old.items == #menu.items
            for i, item in ipairs(menu.items) do
                if old.chosen and item.name == old.items[old.index].name then
                    menu.index, menu.chosen = i, true
                end
                if not old.items[i] or old.items[i].name ~= item.name then same = false end
            end
            if same then return end
        end
    end
    view.completion = menu
    if not menu then
        view.completion_path, view.completion_children, view.completion_skills = nil, nil, nil
        if not old then return end
    end
    if not old or not menu then
        for _, key in ipairs(keys) do
            assert(view.window:set_shortcut(key, {}, menu and 'suggest_' .. key or nil, view.ids.composer))
        end
    end
    draw(view)
end

function M.handle(view, event)
    local key = (event.action or ''):match('^suggest_(.+)$')
    if view.busy or view.history_prompt or view.zoomed_image then
        M.update(view)
        return false
    end
    if event.type == 'change' and event.id == view.ids.composer then
        M.update(view, view.composer:get_text())
        return true
    end
    local menu = view.completion
    if not menu then
        if view.search_input and (event.type == 'click' or event.action == 'send_prompt') then M.update(view) end
        return false
    end
    if not key then
        if event.type == 'click' or event.action == 'send_prompt' then M.update(view) end
        return false
    end
    local editor = view.composer
    if key == 'escape' or editor:get_text() ~= menu.input then
        M.update(view)
    elseif key == 'up' or key == 'down' then
        menu.chosen = true
        menu.index = (menu.index - 1 + (key == 'up' and -1 or 1)) % #menu.items + 1
        select_item(view)
    else
        local item = menu.items[key == 'pick' and tonumber(event.node_id) or menu.index]
        if not item then return true end
        local value = complete.apply(menu, item)
        assert(editor:focus())
        assert(editor:set_edit_selection(0, #menu.input))
        assert(editor:replace_selection(value))
        M.update(view, value)
    end
    return true
end

return M
