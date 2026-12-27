-- Resolve once per user turn, before skills, memory or tool results are attached.
local xutils = require('xutils')
local prompt = require('xagent.context.system_prompt')
local async = dofile('scripts/core/share/xasync.lua')
local M = {}

local builtin = {coding={id='coding'}, general={id='general'}}
local follow = {['继续']=true, ['继续吧']=true, ['可以']=true, ['好的']=true,
    ['详细点']=true, ['展开说说']=true, continue=true, yes=true}
local function valid(s, limit)
    return type(s) == 'string' and #s <= limit and s:find('%S') and utf8.len(s) and not s:find('%c')
end

local function role_id(value)
    if type(value) ~= 'string' then return end
    local id = value:lower():match('^%s*([a-z][a-z0-9_]+)%s*$')
    if not id or #id > 40 or id == 'auto' then return end
    local aliases = {translation_expert='translator', professional_translator='translator',
        language_translator='translator', translation='translator', general_assistant='general'}
    return aliases[id] or id
end

local function normalize(r)
    if type(r) ~= 'table' or not valid(r.id, 40) or not r.id:match('^[a-z][a-z0-9_]+$')
        or builtin[r.id] or not valid(r.description, 140) or type(r.prompt) ~= 'string'
        or not valid(r.prompt:gsub('[\r\n\t]', ' '), 6000)
        or type(r.keywords) ~= 'table' or #r.keywords < 1 or #r.keywords > 8 then return end
    local keys = {}
    for i = 1, #r.keywords do
        local k = r.keywords[i]
        if not valid(k, 48) or utf8.len(k) < 2 then return end
        keys[i] = k:lower()
    end
    return {id=r.id, description=r.description, keywords=keys, prompt=r.prompt}
end

local function decode(raw)
    local ok, value = pcall(xutils.json_unpack, raw)
    if ok and type(value) == 'table' then return value end
end

local function load_roles(dir)
    local roles, count = {}, 0
    for _, entry in ipairs(xutils.scan_dir(dir) or {}) do
        local id = (entry.rel or ''):match('^role_([a-z][a-z0-9_]*)%.json$')
        if id and count < 64 then
            local f = io.open(dir .. '/' .. entry.rel, 'rb')
            if f then
                local data = f:read(8193)
                f:close()
                local r = data and #data <= 8192 and normalize(decode(data))
                if r and r.id == id then
                    roles[id] = r
                    count = count + 1
                end
            end
        end
    end
    return roles, count
end

local function save(dir, role)
    local path = dir .. '/role_' .. role.id .. '.json'
    local existing = io.open(path, 'rb')
    if existing then existing:close(); return false end
    if not xutils.mkdir_p(dir) then return false end
    local temp = xutils.temp_file(dir)
    if not temp then return false end
    local f = io.open(temp, 'wb')
    if f then
        local written = f:write(xutils.json_pack(role))
        if f:close() and written and xutils.replace_file(temp, path) then return true end
    end
    os.remove(temp)
    return false
end

local function matches(q, keys)
    for _, k in ipairs(keys) do
        if k:match('^[a-z0-9]+$') then
            if q:find('%f[%w]' .. k .. '%f[%W]') then return true end
        elseif q:find(k, 1, true) then return true end
    end
end

local function request_once(cfg, instruction, stop, limit, session_id)
    -- Use the provider's stream idle timeout, including for slow reasoning models.
    return async.await(function(resolve)
        require('xagent.llm.provider').stream_message(cfg, {
            messages = {{role='user', content=instruction}},
            max_tokens = limit,
            session_id = session_id,
            should_stop = stop,
        }, {on_done=resolve, on_error=function() resolve(nil) end})
    end)
end

local function simple_request(cfg, instruction, stop, limit, session_id)
    local tokens = require('xagent.context.tokens')
    local loop = require('xagent.core.loop')
    local usage, reply = {}
    while true do
        if stop and stop() then return nil, usage end
        reply = request_once(cfg, instruction, stop, limit, session_id)
        if not reply then return nil, usage end
        tokens.add_usage(usage, reply.usage)
        if reply.stop_reason ~= 'max_tokens' then break end
        local next_limit = loop.next_output_limit(limit)
        if next_limit <= limit then return nil, usage end
        limit = next_limit
    end
    local content = reply.message and reply.message.content
    if type(content) == 'table' then
        local parts = {}
        for _, b in ipairs(content) do
            if b.type == 'text' then parts[#parts+1] = b.text end
        end
        content = table.concat(parts)
    end
    if type(content) ~= 'string' or not content:find('%S') then
        return nil, usage
    end
    return content:match('^%s*(.-)%s*$'), usage
end

local function classify(request, query)
    local answer, usage = request([[Classify the user's primary task. Return only one lowercase English snake_case role ID. Do not answer the request.
For any software engineering task return exactly coding, regardless of language, framework or specialty. This includes architecture, programming, debugging, reviews, testing, builds, deployment and database development. Never invent a specialized coding role.
Use translator for translation, even when the source mentions software. Use general for casual conversation. Otherwise choose a reusable professional role.

]] .. query, 1024)
    return role_id(answer), usage
end

-- Keep generation independent of the user's question and the local catalog.
local function generate(request, id)
    return request('Write a reusable system prompt for the professional role "' .. id
        .. '". Cover responsibilities, methods, quality checks and output conventions. '
        .. 'Keep it independent of projects, tools and permissions. Return only the prompt text, under 400 words.', 2048)
end

local keywords = {
    translator={'翻译','译成','译为','translate','translation'},
    financial_analyst={'股票','财报','估值','valuation'},
    writer={'写作','撰写','文案','writing'},
}

function M.split(query)
    local id, body = query:match('^/role%s+([a-z0-9_]+)%s+(.+)$')
    return body or query, id
end

function M.select(q, previous, dir, request, stop, forced)
    local key = q:lower():match('^%s*(.-)%s*$')
    local manual = role_id(forced) or forced
    if builtin[manual] then return builtin[manual] end
    if manual then
        local roles = load_roles(dir)
        return roles[manual] or builtin.general
    end
    if previous and follow[key] then return previous end
    if key:match('^记住') or key:match('^remember ') then return previous or builtin.general end
    local roles, count = load_roles(dir)
    local translation = key:match('^翻译') or key:match('^请翻译') or key:match('^translate%f[%W]')
    if translation and roles.translator then return roles.translator end
    if not translation and matches(key, {'代码','编程','编译','调试','重构','程序员','仓库','修复bug','实现一下',
        'lua','git','python','javascript','typescript','c++','bug','code','debug','.lua'}) then return builtin.coding end
    if key == '你好' or key == 'hello' or key == 'hi' then return builtin.general end
    local hit
    for _, role in pairs(roles) do
        if not translation and matches(key, role.keywords) then
            if hit then hit = nil; break end
            hit = role
        end
    end
    if hit then return hit end
    if #q > 4096 or key == '' then return previous or builtin.coding end
    local id, usage = classify(request, q)
    local fallback = previous or builtin.general
    if stop and stop() then return fallback, usage end
    if translation and id == 'general' then id = 'translator' end
    if not id then return fallback, usage end
    local known = builtin[id] or roles[id]
    if known then return known, usage end
    if count >= 64 then return fallback, usage end

    local body, cost = generate(request, id)
    usage = require('xagent.context.tokens').add_usage(usage or {}, cost)
    if stop and stop() then return fallback, usage end
    local role = normalize({id=id, description=id:gsub('_', ' '),
        keywords=keywords[id] or {(id:gsub('_', ' '))}, prompt=body})
    if not role then return fallback, usage end
    if not save(dir, role) then io.stderr:write('Role not saved: ', role.id, '\n') end
    return role, usage
end

function M.directory()
    local home = os.getenv('USERPROFILE') or os.getenv('HOME')
    if home and home ~= '' then return home:gsub('\\','/'):gsub('/+$','') .. '/.xagent/roles' end
end

function M.list()
    local dir = M.directory()
    local roles = dir and load_roles(dir) or {}
    roles.coding, roles.general = builtin.coding, builtin.general
    return roles
end

function M.command(session, rest)
    rest = role_id(rest) or rest
    local roles = M.list()
    if rest == 'auto' then
        session.role_override = nil
    elseif roles[rest] then
        session.role_override = rest
    end
    local ids = {}
    for id in pairs(roles) do ids[#ids + 1] = id end
    table.sort(ids)
    return '当前模式 ' .. (session.role_override or 'auto')
        .. ' · 上次使用 ' .. (session.active_role and session.active_role.id or '-')
        .. ' · /role auto 或 /role <id> · ' .. table.concat(ids, ', ')
end

function M.prepare(system, cfg, query, previous, stop, forced, session_id)
    local dir = M.directory()
    if not dir or not prompt.is_desktop(system) or (stop and stop()) then return system end
    local ok, role, usage = pcall(M.select, query, previous, dir,
        function(instruction, limit) return simple_request(cfg, instruction, stop, limit, session_id) end, stop, forced)
    if not ok then return system, builtin.coding end
    return prompt.for_role(system, role), role, usage
end

return M
