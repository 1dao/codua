local fs = dofile('scripts/core/share/xfs.lua')
local M = {}

-- Provider errors may include credentials, request bodies or server HTML.
local function classify(err)
    local msg = tostring(err):lower()
    local status = msg:match('http%s*(%d%d%d)')
    if status then return 'http_' .. status end
    local provider_status = msg:match('%((5%d%d)%)%s*$')
    if provider_status then return 'provider_' .. provider_status end
    if msg:find('timeout') or msg:find('timed out') then return 'timeout' end
    if msg:find('connection') then return 'connection' end
    if msg:find('eof') then return 'eof' end
    if msg:find('context') then return 'context' end
    return msg:match('([%w_]+%.lua:%d+)') or 'unknown'
end

local function append(session, turn, event, reason, err)
    local dir = fs.home():gsub('[/\\]+$', '') .. '/.xagent/logs'
    local line = string.format('%s session=%s model=%s turn=%d event=%s reason=%s error=%s\n',
        os.date('%Y-%m-%d %H:%M:%S'), session.id or '-', (session.cfg or {}).model or '-',
        turn, event, reason or '-', err and classify(err) or '-')
    local path = dir .. '/turn.log'
    local file = io.open(path, 'ab')
    if not file then
        fs.mkdirp(dir)
        file = assert(io.open(path, 'ab'))
    end
    local ok, message = file:write(line)
    local closed = file:close()
    assert(ok and closed, message)
end

function M.write(session, turn, event, reason, err)
    if not pcall(append, session, turn, event, reason, err) then
        print('[xagent] failed to append turn.log')
    end
end

return M
