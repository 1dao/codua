local fs = dofile('scripts/core/share/xfs.lua')
local xpath = dofile('scripts/core/share/xpath.lua')
local xutils = require('xutils')
local M = {}

-- Share the desktop GUI's preference without changing the process directory.
local directory = fs.home():gsub('[/\\]+$', '') .. '/.xagent'
local file = directory .. '/cwd'

function M.is_workspace(path)
    local stat = xpath.is_absolute(path) and not path:find('[%z%c]') and xutils.stat(path)
    return stat and stat.type == 'directory'
end

function M.load_last(filename)
    local path = fs.read_file(filename or file)
    if path then path = path:gsub('[\r\n]+$', '') end
    return M.is_workspace(path) and path or xutils.cwd()
end

function M.save_last(path, filename)
    if not M.is_workspace(path) then return end
    if not xutils.mkdir_p(filename and xpath.dirname(filename) or directory) then return end
    return fs.write_file(filename or file, path)
end

-- Build one level of the workspace tree from xutils.list_dir entries.
local windows = package.config:sub(1, 1) == '\\'

local function ordered(left, right)
    if left.directory ~= right.directory then return left.directory end
    if left.key ~= right.key then return left.key < right.key end
    return left.name < right.name
end

function M.rows(directory, entries, parent, display_name)
    local rows, paths, folders, sorted = {}, {}, {}, {}
    display_name = display_name or function(name) return name end
    local function add(id, label, path, is_directory)
        rows[#rows + 1] = {id = id, label = display_name(label):gsub('[\r\n]', ' ')}
        if is_directory then
            paths[id] = {directory = path}
            folders[#folders + 1] = id
        else
            paths[id] = {file = path}
        end
    end
    if parent then add('parent', '..', parent, true) end
    for _, entry in ipairs(entries or {}) do
        if entry.name ~= '.' and entry.name ~= '..' then
            sorted[#sorted + 1] = {name = entry.name, key = entry.name:lower(), directory = not not entry.dir}
        end
    end
    table.sort(sorted, ordered)
    local tail = directory:sub(-1)
    local prefix = (tail == '/' or windows and tail == '\\') and directory or (directory .. '/')
    for _, entry in ipairs(sorted) do
        local path = prefix .. entry.name
        add(path, entry.name, path, entry.directory)
    end
    return rows, paths, folders
end

return M
