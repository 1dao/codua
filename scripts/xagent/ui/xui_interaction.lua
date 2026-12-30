-- One visible card. Its draft and page belong to the waiting turn.
local questions = require('xagent.tools.ask_user_question')
local json = require('xutils')
local Card = {}
Card.__index = Card

function Card.new(view)
    local self = setmetatable({view = view}, Card)
    local window = view.window
    self.panel = assert(window:find('interaction'))
    for _, id in ipairs({'title', 'back', 'options', 'reply', 'skip', 'send'}) do
        self[id] = assert(window:find('card_' .. id))
    end
    -- Keep keyboard focus in the answer field, without a second frame around the list.
    assert(self.options:set_focus_enabled(false))
    assert(window:set_shortcut('enter', {}, 'card.enter', 'card_reply'))
    assert(window:set_shortcut('escape', {}, 'card.close', 'card_reply'))
    -- Leave unmodified digits available for paths, versions and other typed answers.
    for i = 1, 6 do
        assert(window:set_shortcut(tostring(i), {'primary'}, 'card.pick' .. i, 'card_reply'))
    end
    return self
end

function Card:layout()
    local view = self.view
    local _, y, width = view.content:bounds()
    local _, top = view.composer_panel:bounds()
    local lift = #view.images > 0 and 68 or 0
    local bottom = top - y - lift - 8
    if self.width ~= width then self.extra = 0 end
    local height = math.min(self.height + self.extra, math.max(128, bottom - 20))
    if self.width == width and self.bottom == bottom and self.actual == height then return end
    self.width, self.bottom, self.actual = width, bottom, height
    assert(self.panel:set_bounds(0, bottom - height, math.max(1, width), height))
    assert(view.transcript_panel:set_layout_insets({bottom = height + lift}))
end

local function summary(tool)
    local input = tool.input
    local target = input.file_path or input.path or input.command or input.url or input.query or input.pattern
    local verb = ({Read = '读取', Write = '写入', Edit = '修改', LS = '列出目录', Bash = '执行命令'})[tool.name]
    return '是否允许' .. (verb or '调用 ' .. tool.name) ..
        (type(target) == 'string' and ' ' .. target or '') .. '？'
end

local function selected_index(answer, label)
    for i, value in ipairs(answer.selected) do
        if value == label then return i end
    end
end

function Card:refresh()
    local p = self.pending
    local text = self.reply:get_text()
    if p.tool then
        assert(self.send:set_enabled(not text:find('%S')))
    else
        local a = self.answer
        a.text = text
        if text:find('%S') then a.skipped = nil end
        assert(self.send:set_enabled(#a.selected > 0 or text:find('%S') ~= nil))
    end
end

function Card:render(preserve)
    local p = self.pending
    local rows = {}
    if p.tool then
        assert(self.title:set_text('需要授权 · ' .. p.tool.name .. '   输入说明后可拒绝并回复'))
        assert(self.back:set_visible(true))
        assert(self.back:set_text(p.expanded and '收起参数' or '查看参数'))
        rows[1] = {id = 'prompt', label = summary(p.tool)}
        if p.expanded then rows[2] = {id = 'params', label = assert(json.json_pack(p.tool.input))} end
        assert(self.skip:set_text('拒绝'))
        assert(self.send:set_text('允许一次'))
    else
        local q = p.questions[p.index]
        local a = p.answers[q.id] or {selected = {}, text = ''}
        p.answers[q.id], self.answer = a, a
        local count = #q.options
        local kind = count == 0 and '自由回答' or q.multi_select and '多选' or '单选'
        local page = #p.questions > 1 and ('  %d/%d'):format(p.index, #p.questions) or ''
        assert(self.title:set_text('问题' .. page .. '  ·  ' .. kind))
        assert(self.back:set_visible(p.index > 1))
        assert(self.back:set_text('上一题'))
        rows[1] = {id = 'prompt', label = q.question}
        local muted = self.view.native_menu.theme == 'dark' and '#BBAEB6' or '#68757D'
        for i, option in ipairs(q.options) do
            local mark = selected_index(a, option.label) and '✓' or tostring(i)
            local detail = option.description or ''
            local name = mark .. '     ' .. option.label
            local label = name .. (detail ~= '' and '    ' .. detail or '')
            rows[i + 1] = {id = tostring(i), label = label,
                colors = detail ~= '' and {{#name, #label, muted}} or nil}
        end
        assert(self.skip:set_text('跳过'))
        assert(self.send:set_text(p.index == #p.questions and '发送' or '下一题'))
    end
    rows[1].bold = {{0, #rows[1].label}}
    -- Reserve one line per row first. Measure wrapping after the tree becomes visible.
    self.height, self.extra = 98 + 34 * #rows, 0
    self:layout()
    assert(self.options:set_rich_nodes(rows, preserve and 'preserve' or 'top'))
    if not preserve then assert(self.reply:set_text(p.tool and (p.note or '') or self.answer.text)) end
    self:refresh()
end

function Card:show(p, finished)
    if self.pending == p then
        if p then
            self:layout()
            local _, overflow = self.options:scroll_position()
            if overflow and overflow > 0 and self.actual < self.bottom - 20 then
                self.extra = self.extra + math.ceil(overflow)
                self:layout()
            end
        end
        return
    end
    if self.pending then
        if self.pending.tool then self.pending.note = self.reply:get_text()
        elseif not finished then self:refresh() end
        assert(self.panel:set_visible(false))
        assert(self.view.transcript_panel:set_layout_insets({bottom = #self.view.images > 0 and 56 or 0}))
    end
    self.pending, self.answer, self.width = p, nil, nil
    if p then
        self:render()
        assert(self.panel:set_visible(true))
        self.reply:focus()
    end
end

function Card:finish(reply)
    local pending = self.pending
    self:show(nil, true)
    self.view.composer:focus()
    pending.resolve(reply)
end

function Card:handle(event)
    local action = (event.action or ''):match('^card%.(.+)$')
    local p = self.pending
    if not p then return false end
    if event.type == 'change' and event.id == 'card_reply' then self:refresh(); return true end
    if not action then return false end
    if action == 'close' then
        self:finish({cancelled = true})
    elseif p.tool then
        if action == 'back' then
            p.expanded = not p.expanded
            self:render(true)
        elseif action == 'skip' or (action == 'enter' and self.reply:get_text():find('%S')) then
            p.tool.feedback = self.reply:get_text()
            self:finish({allowed = false})
        elseif action == 'send' and event.type == 'click' and not self.reply:get_text():find('%S') then
            self:finish({allowed = true})
        end
    else
        self:refresh()
        local q, a = p.questions[p.index], self.answer
        local index = tonumber(action == 'choose' and event.node_id or action:match('^pick(%d)$'))
        if action == 'back' and p.index > 1 then
            p.index = p.index - 1
            self:render()
            self.reply:focus()
            return true
        elseif index and q.options[index] then
            local label = q.options[index].label
            a.skipped = nil
            if q.multi_select then
                local n = selected_index(a, label)
                if n then table.remove(a.selected, n) else table.insert(a.selected, label) end
                self:render(true)
                self.reply:focus()
                return true
            end
            a.selected, a.text = {label}, ''
        elseif action == 'skip' then
            p.answers[q.id] = {skipped = true, selected = {}, text = ''}
        elseif action == 'send' or action == 'enter' then
            if not q.multi_select and a.text:find('%S') then a.selected = {} end
            a.skipped = nil
        else return true end
        local valid, err = questions.validate_answers({questions = {q}}, p.answers)
        if not valid then assert(self.title:set_text(err)); return true end
        if p.index < #p.questions then
            p.index = p.index + 1
            self:render()
            self.reply:focus()
        else
            self:finish({answers = p.answers})
        end
    end
    return true
end

return Card
