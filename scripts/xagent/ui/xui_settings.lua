local proxy = dofile('scripts/core/share/xproxy.lua')
local config = require('xagent.config')
local text = dofile('scripts/core/share/xtext.lua')
local api_log = require('xagent.ui.xui_api_log')

local M = {}
local limit = 64 * 1024

local function encode(fields)
    for i, value in ipairs(fields) do
        local string_value = tostring(value)
        if not utf8.len(string_value) then string_value = text.valid_utf8(string_value) end
        fields[i] = string_value:gsub('%z', '�')
    end
    return table.concat(fields, '\0')
end

local function decode(body)
    local fields = {}
    for value in ((body or '') .. '\0'):gmatch('([^%z]*)%z') do fields[#fields + 1] = value end
    return fields
end

local function profile_catalog(profiles, key)
    local fields = {'ok', '1'}
    for i, profile in ipairs(profiles) do
        if key == (profile.key or tostring(i)) then fields[2] = tostring(i) end
        for _, value in ipairs({profile.name or profile.model or '模型', profile.key or tostring(i)}) do
            fields[#fields + 1] = value
        end
    end
    return fields
end

local function models(fields, state)
    local action, key = fields[1], fields[2]
    local profiles = state.profiles
    if action == 'models' then return profile_catalog(profiles, key) end
    local selected
    for i, profile in ipairs(profiles) do
        if (profile.key or tostring(i)) == key then selected = profile; break end
    end
    if not selected and action ~= 'model-add' then return {'error', '模型已变更，请刷新后重试。'} end
    if action == 'model-login-proxy' then
        return {'ok', selected.proxy_own or ''}
    end
    if action == 'model-read' or action == 'model-form' then
        local remove = selected.source == 'json' and 'delete' or selected.overridden and 'restore' or ''
        if action == 'model-form' then
            local format = selected.api_format
            if format == config.infer_api_format(selected.base_url) then format = '' end
            return {'ok', selected.name_own or '', selected.base_url or '', selected.model or '',
                format or '', '', proxy.redact(selected.proxy_own) or '', remove,
                (selected.api_key and selected.api_key ~= '') and '1' or '0', selected.auth_type or ''}
        end
        return {'ok', selected.name or '', selected.base_url or '', selected.model or '',
            selected.api_format or '', selected.auth_style or '', selected.auth_type or '',
            selected.source == 'json' and '自定义' or '配置文件', remove,
            proxy.redact(selected.proxy_own) or '', (selected.api_key and selected.api_key ~= '') and '1' or '0'}
    end
    if state.busy() then return {'error', '请在本轮回复结束后修改模型设置。'} end

    local success
    if action == 'model-delete' and selected.source == 'json' then
        success = config.delete_user_model(selected.json_index)
    elseif action == 'model-restore' and selected.overridden then
        success = config.clear_cfg_override(selected.key)
    elseif action == 'model-save' or action == 'model-add' then
        local edits = {name = fields[3], base_url = fields[4], model = fields[5],
            api_format = fields[6], api_key = fields[7], proxy = fields[8] ~= '' and fields[8] or nil}
        local auth_type = fields[11]
        if auth_type == 'chatgpt' or auth_type == 'claude' then
            local account = require('xagent.auth.' .. auth_type)
            local ok, credential = pcall(account.account)
            if not ok or not credential then return {'error', '请先登录 ' .. account.label .. '。'} end
            local resolved = config.resolve_proxy(edits.proxy)
            if resolved and edits.proxy ~= (selected and proxy.redact(selected.proxy_own)) and not proxy.parse(resolved) then
                return {'error', '代理地址格式错误。'}
            end
            edits.base_url = account.endpoint
            edits.api_format = auth_type == 'chatgpt' and 'responses' or 'anthropic'
            edits.api_key = nil
        end
        local old_auth = selected and selected.auth_type == 'claude' and 'claude' or ''
        if auth_type == 'claude' and old_auth ~= 'claude' then
            edits.auth_type = 'claude'
        elseif (auth_type == 'token' or auth_type == 'chatgpt') and old_auth == 'claude' then
            edits.auth_type = ''
        end
        if not edits.base_url or not edits.base_url:match('^https?://[^/%s?#]+') or
            edits.base_url:find('%s') or not edits.model or not edits.model:find('%S') then
            return {'error', '请填写 HTTP(S) 服务地址和模型名称。'}
        end
        local format = edits.api_format
        if format and format ~= '' and format ~= 'anthropic' and format ~= 'openai' and format ~= 'responses' then
            return {'error', '协议可填写 anthropic、openai 或 responses。'}
        end
        if selected and fields[10] == 'form' then
            local own_name = selected.name_own or ''
            if edits.name == own_name and own_name == selected.model then edits.name = edits.model end
            if edits.name == own_name then edits.name = nil end
            if edits.proxy == (proxy.redact(selected.proxy_own) or '') then
                edits.proxy = nil
            elseif fields[8] == '' and (selected.proxy_own or '') ~= '' then
                edits.proxy = ''
            end
            local inferred = config.infer_api_format(selected.base_url)
            if (format == '' and selected.api_format ~= inferred) or
                (edits.base_url ~= selected.base_url and format == '') then
                edits.api_format = config.infer_api_format(edits.base_url)
            elseif format == '' or format == selected.api_format then
                edits.api_format = nil
            end
            if edits.base_url == selected.base_url then edits.base_url = nil end
            if edits.model == selected.model then edits.model = nil end
            if edits.api_key == '' then edits.api_key = nil end
        end
        if selected and fields[10] == 'form' and next(edits) == nil then
            success = true
        elseif action == 'model-add' then
            success = config.add_user_model(edits)
        elseif selected.source == 'json' then
            success = config.update_user_model(selected.json_index, edits)
        else
            success = config.set_cfg_override(selected.key, edits)
        end
    end
    if not success then return {'error', '无法保存模型设置。'} end
    state.profiles = config.load_profiles()
    local active_key = fields[9]
    if action == 'model-add' then active_key = state.profiles[#state.profiles].key end
    return profile_catalog(state.profiles, active_key)
end

local function dispatch(fields, state)
    if fields[1] == 'tools' or fields[1]:match('^mcp%-') then
        return state.tools:request(fields, state)
    end
    if fields[1] == 'logs' or fields[1]:match('^log%-') then
        local session = state.current and state.current.session
        if not session or not session.id then
            if fields[1] == 'logs' then return {'ok', 'ready'} end
            return {'error', '未选择会话。'}
        end
        return api_log.request(fields, session.id)
    end
    return models(fields, state)
end

function M.request(state, fields)
    local ok, result = pcall(dispatch, fields, state)
    return ok and result or {'error', '无法处理 xui 设置请求。'}
end

function M.handle(state, body)
    if #body > limit then return encode({'error', 'xui 设置请求过大。'}) end
    local fields = decode(body)
    if fields[1] == 'model-login-proxy' then return encode({'error', '无法处理 xui 设置请求。'}) end
    return encode(M.request(state, fields))
end

return M
