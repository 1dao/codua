local bootstrap = require('xagent.mcp.bootstrap')
local mcp_config = require('xagent.mcp.config')
local connections = require('xagent.mcp.registry')
local registry = require('xagent.tools.registry')
local subprocess = require('xagent.proc.subprocess')
local proxy = dofile('scripts/core/share/xproxy.lua')
local path = dofile('scripts/core/share/xpath.lua')
local xutils = require('xutils')

local M = {}
local Tools = {}
Tools.__index = Tools

local function workspace_key(cwd)
    if path.is_windows then return (path.normalize_windows_separators(cwd):gsub('/+$', '')):lower() end
    return cwd
end

function M.new(interactive)
    local builtin = {}
    if interactive then builtin[#builtin + 1] = require('xagent.tools.ask_user_question') end
    for _, module in ipairs({'read', 'write', 'edit', 'ls', 'glob', 'grep', 'code_explore', 'bash',
            'multi_edit', 'web_fetch', 'web_search', 'memory_write', 'memory_search', 'memory_read', 'memory_forget', 'skill'}) do
        builtin[#builtin + 1] = require('xagent.tools.' .. module)
    end
    builtin[#builtin + 1] = require('xagent.tools.todo_write').tool
    for _, tool in ipairs(require('xagent.tools.file_ops').tools()) do builtin[#builtin + 1] = tool end
    return setmetatable({builtin = builtin, workspaces = {}}, Tools)
end

function Tools:start(workspace, cwd, verify)
    workspace.connecting = true
    local co = coroutine.create(function()
        repeat
            workspace.reload, workspace.stale = nil, nil
            local ok, result = pcall(bootstrap.bootstrap, cwd, {
                verify = verify, connections = workspace.connections, tools = workspace.registry,
            })
            workspace.summary = ok and result or {errors = {'无法加载 MCP 服务器。'}}
            if workspace.reload then verify = workspace.reload.verify end
        until not workspace.reload
        workspace.connecting = false
    end)
    assert(coroutine.resume(co))
end

function Tools:ensure_workspace(cwd, verify)
    local key = workspace_key(cwd)
    local workspace = self.workspaces[key]
    if not workspace then
        workspace = {connections = connections.new(), registry = registry.new()}
        for _, tool in ipairs(self.builtin) do workspace.registry.register(tool) end
        self.workspaces[key] = workspace
        self:start(workspace, cwd, verify)
    elseif workspace.stale then
        if workspace.connecting then
            -- Let the current handshake finish before replacing its connections.
            workspace.reload = {verify = verify}
        else
            self:start(workspace, cwd, verify)
        end
    end
    return workspace
end

function Tools:prune(cwd, turns)
    local selected = workspace_key(cwd)
    local retained = {}
    for _, turn in pairs(turns) do retained[turn.workspace] = true end
    for key, workspace in pairs(self.workspaces) do
        if key ~= selected and not workspace.connecting and not retained[workspace] then
            bootstrap.shutdown(workspace.connections, false)
            self.workspaces[key] = nil
        end
    end
end

function Tools:reset()
    for _, workspace in pairs(self.workspaces) do bootstrap.shutdown(workspace.connections) end
    self.workspaces = {}
end

function Tools:shutdown()
    self:reset()
    subprocess.shutdown()
end

local connection_label = {
    connected = '已连接', pending = '连接中', unsupported = '运行时不支持',
    failed = '连接失败', closed = '已断开',
}

function Tools:catalog(cwd, compact)
    local servers, errors = mcp_config.load(cwd)
    local workspace = self.workspaces[workspace_key(cwd)]
    if workspace and workspace.summary then errors = workspace.summary.errors end
    local pending = workspace and workspace.connecting
    local fields = {'ok', pending and 'connecting' or 'ready'}
    local names = {}
    for name in pairs(servers) do names[#names + 1] = name end
    table.sort(names)
    for _, name in ipairs(names) do
        local cfg = servers[name]
        local item = workspace and workspace.connections.get(name)
        local status = item and item.connection.status
        local scope = cfg.scope == 'project' and '项目' or '用户'
        local caption = string.format('%s · %s · %s · %s', name, cfg.type, scope,
            status and (connection_label[status] or status) or '尚未加载')
        if item and #item.tools > 0 then caption = caption .. ' · ' .. #item.tools .. ' 个工具' end
        if compact then
            caption = string.format('%s · %s · %d 工具', name, cfg.type, item and #item.tools or 0)
            if status ~= 'connected' then
                caption = caption .. ' · ' .. (status and (connection_label[status] or status)
                    or (pending and '等待连接' or '尚未加载'))
            end
        end
        fields[#fields + 1] = 'mcp'
        fields[#fields + 1] = name
        fields[#fields + 1] = caption
        for _, tool in ipairs(item and item.tools or {}) do
            fields[#fields + 1] = 'remote'
            fields[#fields + 1] = name
            fields[#fields + 1] = tool.name
        end
        if item and item.connection.error then
            fields[#fields + 1] = 'remote'
            fields[#fields + 1] = name
            fields[#fields + 1] = item.connection.error
        end
    end
    for _, tool in ipairs(self.builtin) do
        fields[#fields + 1] = 'builtin'
        fields[#fields + 1] = tool.name
        fields[#fields + 1] = tool.description or ''
    end
    for _, error in ipairs(errors or {}) do
        fields[#fields + 1] = 'error'
        fields[#fields + 1] = ''
        fields[#fields + 1] = error
    end
    return fields
end

local function unpack_table(value)
    if not value or value == '' then return nil end
    local ok, decoded = pcall(xutils.json_unpack, value)
    if ok and type(decoded) == 'table' then return decoded end
    return false
end

function Tools:request(fields, state)
    local action, name = fields[1], fields[2]
    local cwd = state.cwd()
    if action == 'tools' then return self:catalog(cwd, name == 'compact') end
    local servers = mcp_config.load(cwd)
    local cfg = servers[name]
    if action == 'mcp-read' then
        if not cfg then return {'error', '服务器已变更，请刷新。'} end
        return {'ok', name, cfg.type, cfg.command or proxy.redact(cfg.url) or '',
            cfg.args and xutils.json_pack(cfg.args) or '[]', cfg.scope,
            (cfg.env or cfg.headers) and '1' or '0'}
    end
    if state.busy() then return {'error', '请在当前请求结束后重试。'} end
    local success, err
    if action == 'mcp-delete' then
        if not cfg or cfg.scope ~= 'user' then return {'error', '请在工作区的 .mcp.json 中编辑项目配置。'} end
        success, err = mcp_config.remove_user_server(name)
    elseif action == 'mcp-save' then
        local updated, kind, address = fields[3], fields[4], fields[5]
        if (name ~= '' and not cfg) or (cfg and cfg.scope ~= 'user') or
            (name ~= updated and servers[updated]) then return {'error', '服务器名称已存在或配置已变更。'} end
        local args, variables = unpack_table(fields[6]), unpack_table(fields[7])
        if args == false or variables == false then return {'error', '参数或变量需使用有效的 JSON。'} end
        if kind == 'stdio' and args and getmetatable(args) ~= xutils.json_array_mt then
            return {'error', '命令参数需要是 JSON 数组。'}
        end
        if kind ~= 'stdio' and (not address or not address:match('^https?://[^%s/]+')) then
            return {'error', '请输入 HTTP(S) 服务地址。'}
        end
        local doc, raw_servers = mcp_config.read_user()
        if not doc then return {'error', raw_servers} end
        local old = raw_servers[name]
        local raw = {}
        for k, v in next, old or {} do raw[k] = v end
        raw.type = kind
        if kind == 'stdio' then
            raw.command, raw.args, raw.env = address, args, variables or raw.env
            raw.url, raw.headers = nil, nil
        else
            -- A masked URL displayed by the host can be saved without overwriting stored credentials.
            raw.url = old and old.url and proxy.redact(old.url) == address and old.url or address
            raw.headers = variables or raw.headers
            raw.command, raw.args, raw.env = nil, nil, nil
        end
        success, err = mcp_config.save_user_server(updated, raw, name ~= '' and name or nil)
    elseif action == 'mcp-reload' then
        success = true
    end
    if not success then return {'error', err or '无法更新 MCP 配置。'} end
    local selected = state.profiles[tonumber(fields[8]) or 1]
    local verify = selected and selected.verify
    for _, workspace in pairs(self.workspaces) do workspace.stale = true end
    self:ensure_workspace(cwd, verify)
    return self:catalog(cwd)
end

return M
