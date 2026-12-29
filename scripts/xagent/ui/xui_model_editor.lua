local config = require('xagent.config')
local forms = require('xagent.ui.xui_settings_forms')
local login = require('xagent.auth.login')
local open_url = require('xagent.ui.open_url')
local proxy = dofile('scripts/core/share/xproxy.lua')
local xutils = require('xutils')

local M = {}
local Editor = {}
Editor.__index = Editor

local types = {'token', 'chatgpt', 'claude'}
local accounts = {
    chatgpt = require('xagent.auth.chatgpt'),
    claude = require('xagent.auth.claude'),
}
local protocols = {'', 'openai', 'responses', 'anthropic'}
local operations = {
    delete = {'删除模型', '删除此模型配置？'},
    restore = {'恢复配置', '恢复配置文件中的模型设置？'},
}

local function index_of(items, value)
    for i, item in ipairs(items) do if item == value then return i end end
    return 1
end

local function trim(value)
    return value:match('^%s*(.-)%s*$')
end

function M.new(menu)
    return setmetatable({menu = menu, window = menu.window}, Editor)
end

function Editor:widget(name)
    return assert(self.window:find('model_' .. name))
end

function Editor:get(name)
    return trim(assert(self:widget(name):get_text()))
end

function Editor:set(name, value)
    assert(self:widget(name):set_text(value))
end

function Editor:layout()
    if not self.draft then return end
    local _, _, width, height = self:widget('editor'):bounds()
    if width <= 24 or height <= 0 or (self.width == width and self.height == height) then return end
    local form_width = math.min(520, width - 24)
    assert(self:widget('form'):set_bounds((width - form_width) / 2, math.max(0, (height - 366) / 2),
        form_width, 366))
    self.width, self.height = width, height
end

function Editor:refresh_account(message)
    local account = accounts[self.draft.auth_type]
    if not account then return end
    local ok, credential = pcall(account.account)
    local logged_in = ok and credential ~= nil
    local running = login.running(account)
    self:set('login', (running and '取消 ' or logged_in and '重新登录 ' or '登录 ') .. account.label)
    self:set('logout', '退出 ' .. account.label)
    assert(self:widget('logout'):set_enabled(not running and (logged_in or not ok)))
    self:set('status', message or (logged_in and (account.label .. ' 已登录') or (account.label .. ' 未登录')))
end

function Editor:select_type(auth_type)
    local draft = self.draft
    if draft.auth_type == 'token' then draft.token_url = self:get('url') end
    if draft.auth_type ~= auth_type then login.cancel() end
    draft.auth_type = auth_type
    local account = accounts[auth_type]
    assert(self:widget('token_controls'):set_visible(not account))
    assert(self:widget('oauth_controls'):set_visible(account ~= nil))
    assert(self:widget('url'):set_enabled(not account))
    self:set('url', account and account.endpoint or draft.token_url)
    self:set('status', '')
    self:refresh_account()
end

function Editor:open(key)
    local menu = self.menu
    if menu.view.busy or menu.view.request then
        menu:set_description('请在本轮回复结束后修改模型设置。')
        return
    end
    local values, operation, has_token, auth_type = {'', 'https://', '', '', '', ''}, 'add', false, 'token'
    if key then
        local reply = menu.request({'model-form', key})
        if reply[1] ~= 'ok' then menu:set_description(reply[2]); return end
        values, operation, has_token = {table.unpack(reply, 2, 7)}, reply[8], reply[9] == '1'
        auth_type = accounts[reply[10]] and reply[10] or 'token'
    end
    self.draft = {key = key, operation = operation, token = '', has_token = has_token,
        proxy_display = values[6], token_url = auth_type == 'token' and values[2] or 'https://'}
    self:set('title', key and '编辑模型' or '新增模型')
    self:set('name', values[1])
    self:set('id', values[3])
    self:set('proxy', values[6])
    self:set('token', has_token and '已设置 · 更换 Token…' or '设置 Token…')
    assert(self:widget('protocol'):set_value(index_of(protocols, values[4])))
    assert(self:widget('auth'):set_value(index_of(types, auth_type)))
    local alternate = operations[operation]
    assert(self:widget('alternate'):set_visible(alternate ~= nil))
    if alternate then self:set('alternate', alternate[1]) end
    self:select_type(auth_type)
    assert(self.window:push_shortcuts())
    assert(self.menu.view.body:set_visible(false))
    assert(self:widget('editor'):set_visible(true))
    assert(self.window:set_shortcut('escape', {}, 'model.cancel'))
    self.width, self.height = nil, nil
    self:layout()
    assert(self:widget('editor'):scroll_to(0))
    self:widget('name'):focus()
end

function Editor:close()
    if not self.draft then return end
    login.cancel()
    self.draft = nil
    assert(self:widget('editor'):set_visible(false))
    assert(self.menu.view.body:set_visible(true))
    assert(self.menu.tree:set_selection(nil))
    assert(self.window:pop_shortcuts())
end

function Editor:login_account(account)
    if login.running(account) then
        login.cancel()
        self:refresh_account('已取消 ' .. account.label .. ' 登录。')
        return
    end
    local own_proxy = self:get('proxy')
    if own_proxy == self.draft.proxy_display and self.draft.key then
        local reply = self.menu.request({'model-login-proxy', self.draft.key})
        if reply[1] ~= 'ok' then self:set('status', reply[2]); return end
        own_proxy = reply[2]
    end
    local resolved = config.resolve_proxy(own_proxy, xutils.get_config('XAGENT_PROXY'))
    if resolved and not proxy.parse(resolved) then self:set('status', '代理地址格式错误。'); return end
    local ok, url = pcall(login.start, {
        auth = account,
        proxy = resolved,
        make_default = account == accounts.chatgpt,
        on_done = function(success)
            self:refresh_account(success and (account.label .. ' 已登录')
                or (account.label .. ' 登录失败或超时，请重试。'))
        end,
    })
    if not ok then self:set('status', '无法启动 ' .. account.label .. ' 登录。'); return end
    if not open_url.open(url) then login.cancel(); self:refresh_account('无法打开浏览器。'); return end
    self:refresh_account('请在浏览器完成 ' .. account.label .. ' 登录。')
    if not account.manual then return end

    local code
    local outcome, err = forms.login_code(self.window, account, function(fields)
        code = trim(fields[1])
        if not code:match('^[^#%s]+#[^%s]+$') then return '请粘贴完整授权码（code#state）。' end
    end)
    login.tick()
    if not login.running(account) then return end
    if outcome ~= 'saved' then
        login.cancel()
        self:refresh_account(err or '已取消 Claude 登录。')
        return
    end
    self:refresh_account('正在验证 Claude 授权码…')
    if not pcall(login.finish, code) then
        login.cancel()
        self:refresh_account('无法提交 Claude 授权码，请重新登录。')
    end
end

function Editor:save(alternate)
    local menu, draft = self.menu, self.draft
    local active_key = menu:active_model_key()
    local result
    if alternate then
        local labels = operations[draft.operation]
        if not labels or forms.confirm(self.window, labels[2], labels[1]) ~= 'saved' then return end
        result = menu.request({'model-' .. draft.operation, draft.key, '', '', '', '', '', '', active_key})
    else
        result = menu.request({draft.key and 'model-save' or 'model-add', draft.key or '',
            self:get('name'), self:get('url'), self:get('id'),
            protocols[self:widget('protocol'):get_value()] or '', draft.auth_type == 'token' and draft.token or '',
            self:get('proxy'), active_key, 'form', draft.auth_type})
    end
    if result[1] ~= 'ok' then self:set('status', result[2]); return end
    self:close()
    menu.view:update_models(result)
    menu:show(2)
end

function Editor:handle(event)
    local draft = self.draft
    if not draft then return false end
    local account = accounts[draft.auth_type]
    if event.type == 'change' and event.id == 'model_auth' and types[event.value] then
        self:select_type(types[event.value])
    elseif event.action == 'model.cancel' then
        self:close()
    elseif event.action == 'model.save' or event.action == 'model.alternate' then
        self:save(event.action == 'model.alternate')
    elseif event.action == 'model.token' and not account then
        local result, err = forms.edit_token(self.window, draft.has_token, function(fields)
            draft.token = trim(fields[1])
        end)
        if err then self:set('status', err) end
        if result == 'saved' then
            self:set('token', (draft.token ~= '' or draft.has_token) and '已设置 · 更换 Token…' or '设置 Token…')
        end
    elseif event.action == 'model.login' and account then
        self:login_account(account)
    elseif event.action == 'model.logout' and account and not login.running(account) then
        if forms.confirm(self.window, '退出 ' .. account.label .. ' 的所有账号？', '退出登录') == 'saved' then
            local ok = pcall(account.logout)
            self:refresh_account(account.label .. (ok and ' 已退出。' or ' 退出失败。'))
        end
    end
    return true
end

return M
