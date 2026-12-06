local M = {}

local protocols = {
    {label = '自动识别', value = ''},
    {label = 'OpenAI (Chat Completions)', value = 'openai'},
    {label = 'OpenAI (Responses)', value = 'responses'},
    {label = 'Anthropic (Messages)', value = 'anthropic'},
}
local transports = {
    {label = 'HTTP', value = 'http'},
    {label = 'SSE', value = 'sse'},
    {label = 'stdio', value = 'stdio'},
}

local function show(window, form, operation, save)
    local result, err = window:show_form(form, save)
    if result == 'accepted' then return 'saved' end
    if result == 'alternate' then return operation end
    if err then return nil, '无法打开配置窗口。' end
end

function M.edit_model(window, values, operation, has_token, account, save)
    local remove, restore = operation == 'delete', operation == 'restore'
    local token_label = has_token and 'Token（留空保留现有凭据）' or 'Token（可选）'
    local title = operation == 'add' and '新增模型' or '编辑模型'
    local fields = {
        {label = '显示名称（可选）', value = values[1]},
        {label = '服务地址', value = values[2]},
        {label = '模型 ID', value = values[3]},
        {label = '协议', value = values[4], options = protocols},
        {label = token_label, value = values[5], password = true},
        {label = '代理（留空继承，direct 直连）', value = values[6]},
    }
    if account then
        title = title .. ' · ' .. account.label
        fields = {fields[1], fields[3], fields[6]}
    end
    return show(window, {
        title = title,
        accept = '保存',
        cancel = '取消',
        alternate = remove and '删除模型' or restore and '恢复配置' or nil,
        confirm_alternate = remove and '删除此模型配置？' or restore and '恢复配置文件中的模型设置？' or nil,
        fields = fields,
    }, operation, save)
end

function M.login_proxy(window, account, save)
    return show(window, {
        title = '登录 ' .. account.label,
        accept = '打开浏览器',
        cancel = '取消',
        fields = {{label = '代理（留空继承，direct 直连）', value = ''}},
    }, nil, save)
end

function M.login_code(window, account, save)
    return show(window, {
        title = account.label .. ' 授权',
        accept = '提交授权码',
        cancel = '取消登录',
        fields = {{label = '粘贴浏览器返回的完整授权码（code#state）', value = '', password = true}},
    }, nil, save)
end

function M.confirm_logout(window, account)
    return show(window, {
        title = '退出 ' .. account.label .. ' 的所有账号？',
        accept = '退出登录',
        cancel = '取消',
        fields = {},
    })
end

function M.edit_mcp(window, values, operation, has_secrets, save)
    local adding = operation == 'add'
    local secrets_label = has_secrets and '环境变量 / 请求头（留空保留）' or '环境变量 / 请求头 JSON'
    return show(window, {
        title = adding and '新增 MCP 服务器' or '编辑 MCP 服务器',
        accept = '保存并加载',
        cancel = '取消',
        alternate = not adding and '删除服务器' or nil,
        confirm_alternate = not adding and '删除此 MCP 服务器？' or nil,
        fields = {
            {label = '名称', value = values[1]},
            {label = '传输方式', value = values[2], options = transports},
            {label = '服务地址或命令', value = values[3]},
            {label = '命令参数 JSON', value = values[4]},
            {label = secrets_label, value = values[5], password = true},
        },
    }, operation, save)
end

return M
