local ignore = require('xagent.codeindex.ignore')
local M = {}
local ignored = {node_modules = true, __pycache__ = true}
local limit = 50

function M.new(root)
    return {root = root, rules = ignore.load(root), dirs = {''}, next_dir = 1, files = {}}
end

-- Walk a few directories per UI tick. Explicit paths still use direct listing.
function M.advance(index, list_dir, now)
    local deadline = now() + 4
    local before = #index.files
    for _ = 1, 32 do
        local dir = index.dirs[index.next_dir]
        if not dir then break end
        index.next_dir = index.next_dir + 1
        for _, entry in ipairs(list_dir(index.root .. '/' .. dir) or {}) do
            local name = entry.name
            local path = dir .. name
            if name:sub(1, 1) ~= '.' and not ignore.matches(index.rules, path, name, entry.dir) then
                if entry.dir then
                    if not ignored[name] and not entry.link and #path < 1024 then
                        index.dirs[#index.dirs + 1] = path .. '/'
                    end
                else
                    index.files[#index.files + 1] = {name = path, label = name, key = name:lower(),
                        desc = dir:sub(1, -2)}
                end
            end
        end
        if now() >= deadline then break end
    end
    return #index.files ~= before
end

function M.search(index, query, direct)
    local q = query:lower()
    -- While scanning, only rank newly discovered files for the same query.
    if index.query ~= q then
        index.query, index.ranked, index.groups = q, 0, {{}, {}, {}}
    end
    local groups = index.groups
    groups[4] = {}
    for _, item in ipairs(direct or {}) do
        if item.is_dir then groups[4][#groups[4] + 1] = item end
    end
    for i = index.ranked + 1, #index.files do
        local file = index.files[i]
        local pos = file.key:find(q, 1, true)
        if pos then
            local rank = file.key == q and 1 or pos == 1 and 2 or 3
            local group = groups[rank]
            group[#group + 1] = file
        end
    end
    index.ranked = #index.files
    local items = {}
    for _, group in ipairs(groups) do
        table.sort(group, function(a, b)
            if #a.label ~= #b.label then return #a.label < #b.label end
            return a.name < b.name
        end)
        for i = #group, limit + 1, -1 do group[i] = nil end
        for _, item in ipairs(group) do
            items[#items + 1] = item
            if #items == limit then return items end
        end
    end
    return items
end

return M
