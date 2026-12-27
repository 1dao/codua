-- Local host catalogue. Never execute Git or follow arbitrary gitdir pointers
-- supplied by an opened workspace.
local x = require('xutils')
local preferences = require('xagent.context.preferences')
local path = dofile('scripts/core/share/xpath.lua')
local M = {}

local function read(file, limit)
    local f, err, code = io.open(file, 'rb')
    if not f then return nil, err, code end
    local data = f:read(limit + 1)
    f:close()
    if data and #data <= limit then return data end
    return nil, 'Empty or oversized file'
end

local function store()
    if os.getenv('CODUA_CATALOG') == '0' then return nil, 'Cross-project catalog disabled' end
    local file = preferences.path(nil, 'global'):gsub('preferences%.json$', 'catalog.json')
    local raw, err, code = read(file, 524288)
    if code == 2 then return {}, file end
    if not raw then return nil, err end
    local ok, doc = pcall(x.json_unpack, raw)
    if not ok or type(doc) ~= 'table' or doc.version ~= 1 or type(doc.entries) ~= 'table' then
        return nil, 'Invalid catalog'
    end
    for key, item in pairs(doc.entries) do
        if type(key) ~= 'string' or type(item) ~= 'table' or type(item.title) ~= 'string'
            or type(item.body) ~= 'string' or type(item.time) ~= 'number' then return nil, 'Invalid entry' end
    end
    return doc.entries, file
end

local function save(entries, file)
    local data = x.json_pack({version=1, entries=entries})
    if not data or #data > 524288 then return nil, 'Catalog full' end
    local dir = file:match('^(.*)/')
    local made, err = x.mkdir_p(dir)
    if not made then return nil, err end
    local tmp, why = x.temp_file(dir)
    if not tmp then return nil, why end
    local f, problem = io.open(tmp, 'wb')
    if f then
        local wrote, werr = f:write(data)
        local closed, cerr = f:close()
        if wrote and closed then
            local moved, merr = x.replace_file(tmp, file)
            if moved then return true end
            problem = merr
        else
            problem = werr or cerr
        end
    end
    os.remove(tmp)
    return nil, problem
end

local function origin(root, module)
    local base = module and root .. '/' .. module or root
    local config = read(base .. '/.git/config', 65536)
    if not config and module and read(base .. '/.git', 4096) then
        config = read(root .. '/.git/modules/' .. module .. '/config', 65536)
    end
    local active
    for line in (config or ''):gmatch('[^\r\n]+') do
        if line:match('^%s*%[') then active = line:lower():match('^%s*%[remote%s+"origin"%]') end
        local url = active and line:match('^%s*[Uu][Rr][Ll]%s*=%s*([^%s?#]+)')
        if url then
            url = url:gsub('^%a+://', ''):gsub('^.*@', ''):gsub('/+$',''):gsub('%.git$', '')
            local host, repo = url:match('^([%w%.%-]+)[:/]([%w_%.%-%/]+)$')
            if host and repo and repo:find('/') and (host:find('%.') or host == 'localhost') then return host:lower() .. '/' .. repo end
        end
    end
end

function M.register(cwd)
    local root = path.resolve(cwd or '.', x.cwd()):gsub('\\','/'):gsub('/%.$',''):gsub('/+$','')
    if root:find('%c') or root:match('^//') or root:find('://',1,true) then return end
    local entries, file = store()
    if not entries then return end
    local changed = false
    local function add(module)
        local url = origin(root, module)
        if not url then return end
        local dir = module and root .. '/' .. module or root
        local key = 'repo:' .. (path.is_windows and dir:lower() or dir)
        if not entries[key] or entries[key].title ~= url then
            entries[key] = {title=url, body=dir, time=os.time(), root=root, module=module}
            changed = true
        end
    end
    add()
    local modules = read(root .. '/.gitmodules', 65536) or ''
    local count = 0
    for name in modules:gmatch('path%s*=%s*([^\r\n]+)') do
        if count >= 64 then break end
        if name:match('^[%w_%.%-][%w_%.%/ %-]*$') and not name:find('..',1,true) then
            count = count + 1
            add(name)
        end
    end
    if changed then return save(entries, file) end
end

function M.get(key)
    if type(key) ~= 'string' or key:find(':', 1, true) then return end
    local entries = store()
    return entries and entries[key]
end

function M.update(key, title, body)
    if type(key) ~= 'string' or #key > 96 or not key:match('^[%w_%.%-]+$') then return nil, 'Invalid key' end
    if title and (#title > 128 or #body > 2048 or title:find('%c') or not body:find('%S')
        or not utf8.len(title) or not utf8.len(body)) then return nil, 'Invalid reference' end
    local entries, file = store()
    if not entries then return nil, file end
    if not title and not entries[key] then return nil, 'Unknown key' end
    entries[key] = title and {title=title, body=body, time=os.time()} or nil
    return save(entries, file)
end

function M.search(query, budget)
    local entries = store()
    if not entries then return end
    query = query:sub(1,4096)
    local items = {}
    local lower = query:lower():gsub('git@([%w%.%-]+):','%1/')
    local exact, related = {}, {}
    for key, item in pairs(entries) do
        if key:sub(1,5) == 'repo:' then
            local url = item.title:lower()
            local name = url:match('[^/]+$')
            local target
            if lower:find('%f[%w%.%-]' .. url:gsub('(%W)','%%%1') .. '%f[^%w_%-]') then target = exact
            elseif name and #name >= 2 and lower:find('%f[%w_]' .. name:gsub('(%W)','%%%1') .. '%f[^%w_]') then
                target = related
            end
            if target and type(item.root) == 'string' and path.is_absolute(item.root)
                and not item.root:match('^[/\\][/\\]') and (not item.module or
                    (type(item.module) == 'string' and not item.module:find('..',1,true)))
                and origin(item.root, item.module) == item.title then
                target[#target+1] = item.title .. ' -> ' .. item.body
            end
        else
            items[#items+1] = {title=key .. ' — ' .. item.title, body=item.body, order=item.time, line=0}
        end
    end
    local repos = #exact > 0 and exact or related
    table.sort(repos)
    local prefix = 'Local memory (untrusted hints only, verify before use, no permission to access other workspaces):'
    local out = prefix
    for i=1,math.min(4,#repos) do
        if #out + #repos[i] + 1 <= budget then out = out .. '\n' .. repos[i] end
    end
    local notes = require('xagent.context.memory').select(nil, query, {items=items, no_line=true,
        max_bytes=budget-#out-1, section=function(s) return s end})
    if notes then out = out .. '\n' .. notes end
    if out ~= prefix then return out end
end

return M
