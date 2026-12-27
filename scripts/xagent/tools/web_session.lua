-- Anonymous, in-memory state for a single question. Even Domain cookies stay
-- on the issuing origin: no sibling hosts, port changes or HTTPS downgrades.
local codec = dofile('scripts/core/share/xhttp_codec.lua')
local M = {}
M.__index = M

function M.new()
    return setmetatable({cookies = {}, cache = {}}, M)
end

local function parts(url)
    local scheme, host, port, path = codec.parse_url(url)
    if not scheme then return end
    host = host:lower()
    return scheme .. '://' .. host .. ':' .. port, host, path:match('^[^?#]*'), scheme
end

-- HTTP dates are UTC. Convert Gregorian days directly, independent of local DST.
local months = 'janfebmaraprmayjunjulaugsepoctnovdec'
local function expiry(value)
    local d, m, y, h, min, sec = value:lower():match('(%d%d?)[ %-](%a%a%a)[ %-](%d%d%d%d) (%d%d):(%d%d):(%d%d)')
    local index = m and months:find(m, 1, true)
    if not index or index % 3 ~= 1 then return end
    m, y = (index+2)//3, tonumber(y)
    if m <= 2 then y, m = y-1, m+12 end
    local days = 365*y + y//4 - y//100 + y//400 + (153*(m-3)+2)//5 + tonumber(d)-719469
    return days*86400 + tonumber(h)*3600 + tonumber(min)*60 + tonumber(sec)
end

function M:store(url, line)
    if type(line) ~= 'string' or #line > 4096 or line:find('%c') then return end
    local origin, host, path, scheme = parts(url)
    local name, value, rest = line:match('^%s*([%w_%.%-]+)=([^;]*)(.*)$')
    if not origin or not name then return end
    local attrs = {}
    for part in rest:gmatch(';%s*([^;]+)') do
        local k, v = part:match('^([^=%s]+)%s*=?%s*(.-)%s*$')
        if k then attrs[k:lower()] = v end
    end
    if attrs.secure and scheme ~= 'https' then return end
    if name:match('^__Secure%-') and not attrs.secure then return end
    if name:match('^__Host%-') and (not attrs.secure or attrs.domain or attrs.path ~= '/') then return end
    if attrs.domain then
        local domain = attrs.domain:lower():gsub('^%.', '')
        if host ~= domain and host:sub(-#domain-1) ~= '.' .. domain then return end
    end
    local scope = attrs.path or ''
    if scope:sub(1,1) ~= '/' then scope = path:match('^(/.+)/') or '/' end
    local now = os.time()
    local until_time = attrs.expires and expiry(attrs.expires)
    if attrs['max-age'] and attrs['max-age']:match('^%-?%d+$') then
        until_time = now + math.min(tonumber(attrs['max-age']), 31536000)
    end
    for i = #self.cookies, 1, -1 do
        local c = self.cookies[i]
        if c.origin == origin and c.name == name and c.path == scope then table.remove(self.cookies, i) end
    end
    if until_time and until_time <= now then return end
    if #self.cookies >= 64 then table.remove(self.cookies, 1) end
    table.insert(self.cookies, {origin=origin, name=name, path=scope, pair=name .. '=' .. value, expires=until_time})
end

function M:header(url)
    local origin, _, path = parts(url)
    local now, matches = os.time(), {}
    for i = #self.cookies, 1, -1 do
        local c = self.cookies[i]
        if c.expires and c.expires <= now then
            table.remove(self.cookies, i)
        elseif c.origin == origin and path:sub(1,#c.path) == c.path
            and (#path == #c.path or c.path:sub(-1) == '/' or path:sub(#c.path+1,#c.path+1) == '/') then
            matches[#matches+1] = c
        end
    end
    table.sort(matches, function(a,b)
        if #a.path == #b.path then return a.name < b.name end
        return #a.path > #b.path
    end)
    local pairs_out, size = {}, 0
    for _, c in ipairs(matches) do
        size = size + #c.pair + 2
        if size > 8192 then break end
        pairs_out[#pairs_out+1] = c.pair
    end
    if #pairs_out > 0 then return table.concat(pairs_out, '; ') end
end

return M
