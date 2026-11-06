-- Explicit user preferences are upserted by stable key, separately from
-- inferred project lessons. Atomic replacement avoids half-written JSON.
local fs = dofile('scripts/core/share/xfs.lua')
local xutils = require('xutils')
local M = {}
local MAX_BYTES = 65536

function M.path(cwd, scope)
    local root = scope == 'global' and fs.home() or (cwd or '.')
    -- Native mkdir_p walks every separator. A doubled separator after a drive
    -- makes it attempt to create C:\ itself, which Windows rejects. Normalize
    -- before both reading and writing, retaining the leading UNC pair.
    root = root:gsub('\\', '/')
    local unc = root:sub(1, 2) == '//'
    root = root:gsub('/+', '/')
    if unc then root = '/' .. root end
    return root:gsub('/+$', '') .. '/.xagent/memory/preferences.json'
end

local function valid_key(key)
    return type(key) == 'string' and #key <= 96 and key:match('^[a-z0-9][a-z0-9_.%-]*$')
end

local function valid_text(value, limit)
    return type(value) == 'string' and #value <= limit and value:find('%S') and utf8.len(value) ~= nil
end

local function valid_entry(entry)
    if type(entry) ~= 'table' or not valid_text(entry.name, 128) or not valid_text(entry.content, 2048)
       or (entry.type ~= 'user' and entry.type ~= 'feedback') or type(entry.updated_at) ~= 'number' then return false end
    local size = #entry.name + #entry.content
    if entry.topics ~= nil then
        if type(entry.topics) ~= 'table' or #entry.topics > 16 then return false end
        for key, topic in pairs(entry.topics) do
            if type(key) ~= 'number' or key % 1 ~= 0 or key < 1 or key > #entry.topics or not valid_text(topic, 96) then return false end
            size = size + #topic + 2
        end
    end
    -- A single saved preference must fit, intact, in the default context budget.
    return size <= 3000
end

local function read(file)
    local handle, err, code = io.open(file, 'rb')
    if not handle then
        if code == 2 then return {version=1, entries={}} end
        return nil, 'Cannot read preferences: ' .. tostring(err)
    end
    local raw, read_err = handle:read(MAX_BYTES + 1)
    handle:close()
    if not raw or #raw > MAX_BYTES then return nil, read_err or 'Preference store exceeds 64 KiB' end
    local ok, doc = pcall(xutils.json_unpack, raw)
    if not ok or type(doc) ~= 'table' or doc.version ~= 1 or type(doc.entries) ~= 'table' then
        return nil, 'Invalid preference store; repair it before writing'
    end
    local count = 0
    for key, entry in pairs(doc.entries) do
        count = count + 1
        if count > 128 or not valid_key(key) or not valid_entry(entry) then return nil, 'Invalid preference entry or too many preferences' end
    end
    return doc
end

function M.write(input, cwd)
    local scope = input.scope or 'project'
    if scope ~= 'project' and scope ~= 'global' then return nil, 'scope must be project or global' end
    if not valid_key(input.key) then return nil, 'user/feedback memories require a stable key (lowercase letters, digits, dots, underscores or hyphens)' end
    local entry = {name=input.name, content=input.content, type=input.type, topics=input.topics, updated_at=os.time()}
    if not valid_entry(entry) then return nil, 'Invalid preference: name <= 128 bytes, content <= 2048 bytes, at most 16 topic aliases of <= 96 bytes, total payload <= 3000 bytes' end
    local file = M.path(cwd, scope)
    local doc, err = read(file)
    if not doc then return nil, err end
    local previous = doc.entries[input.key]
    -- Corrections may change the wording without repeating the trigger aliases.
    if entry.topics == nil and previous then entry.topics = previous.topics end
    if not valid_entry(entry) then return nil, 'Updated preference plus existing topic aliases exceeds the entry size limit' end
    doc.entries[input.key] = entry
    local count = 0
    for _ in pairs(doc.entries) do count = count + 1 end
    if count > 128 then return nil, 'Preference store has more than 128 keys' end
    local encoded = xutils.json_pack(doc)
    if not encoded or #encoded > MAX_BYTES then return nil, 'Preference store exceeds 64 KiB' end
    local dir = file:match('^(.*)[/\\][^/\\]+$')
    local made, make_err = xutils.mkdir_p(dir)
    if not made then return nil, make_err end
    local temporary, temp_err = xutils.temp_file(dir)
    if not temporary then return nil, temp_err end
    local handle, open_err = io.open(temporary, 'wb')
    if not handle then os.remove(temporary); return nil, open_err end
    local written, write_err = handle:write(encoded)
    local closed, close_err = handle:close()
    local moved, move_err
    if written and closed then moved, move_err = xutils.replace_file(temporary, file) end
    if not moved then os.remove(temporary); return nil, write_err or close_err or move_err end
    return file, previous and 'updated' or 'saved'
end

-- Merge before relevance scoring: a superseded global value must never return
-- just because it has more keyword overlap with the new task.
function M.active(cwd)
    local merged = {}
    for _, scope in ipairs({'global', 'project'}) do
        local doc, err = read(M.path(cwd, scope))
        if not doc then return nil, err end
        for key, entry in pairs(doc.entries) do
            local item = {key=key, name=entry.name, content=entry.content, topics=entry.topics,
                updated_at=entry.updated_at, scope=scope}
            merged[key] = item
        end
    end
    local result = {}
    for _, item in pairs(merged) do result[#result + 1] = item end
    table.sort(result, function(a,b)
        if a.updated_at ~= b.updated_at then return a.updated_at < b.updated_at end
        return a.key < b.key
    end)
    return result
end

return M
