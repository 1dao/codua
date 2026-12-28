-- Root .gitignore, the common subset: `name`, `*.ext`, `dir/`, `/anchored`,
-- `a/b` (anchored), `**`. Negations are ignored (keep the file listed).
local function load_ignore(root)
    local rules = {}
    local f = io.open(root .. '/.gitignore', 'rb')
    if not f then return rules end
    for raw in f:lines() do
        local line = raw:gsub('\r$', ''):gsub('%s+$', '')
        if line ~= '' and not line:match('^#') and not line:match('^!') then
            local dir_only = line:sub(-1) == '/'
            if dir_only then line = line:sub(1, -2) end
            local anchored = line:sub(1, 1) == '/' or line:find('/', 1, true) ~= nil
            line = line:gsub('^/', '')
            local pat = line:gsub('[%^%$%(%)%%%.%[%]%+%-]', '%%%0')
                :gsub('%*%*/', '\1'):gsub('%*%*', '\2'):gsub('%*', '[^/]*'):gsub('%?', '[^/]')
                :gsub('\1', '.-'):gsub('\2', '.*')
            rules[#rules + 1] = { pat = '^' .. pat .. '$', dir_only = dir_only, anchored = anchored }
        end
    end
    f:close()
    return rules
end

local function ignored(rules, rel, name, is_dir)
    for _, r in ipairs(rules) do
        if (is_dir or not r.dir_only) and (r.anchored and rel or name):find(r.pat) then return true end
    end
    return false
end

return {load = load_ignore, matches = ignored}
