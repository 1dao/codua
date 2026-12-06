local M = {}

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

function M.edit_token(window, has_token, save)
    return show(window, {
        title = '设置 Token',
        accept = '确定',
        cancel = '取消',
        fields = {{label = has_token and 'Token（留空保留现有凭据）' or 'Token', value = '', password = true}},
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

function M.confirm(window, title, accept)
    return show(window, {
        title = title,
        accept = accept,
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
