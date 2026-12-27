-- No external network or credentials. Serve a challenge then a valid document at one URL.
package.path = 'scripts/?.lua;' .. package.path
local fetch = require('xagent.tools.web_fetch')
local research = require('xagent.tools.web_research')
local host, port = '127.0.0.1', 18236
local server, requests = nil, 0
local buffers = {}
local visits = {}

local function on_packet(conn, data)
    buffers[conn] = (buffers[conn] or '') .. data
    if not buffers[conn]:find('\r\n\r\n', 1, true) then return #data end
    requests = requests + 1
    local path = buffers[conn]:match('GET (%S+)')
    visits[path] = (visits[path] or 0) + 1
    local cookie = buffers[conn]:match('\r\nCookie: ([^\r]+)')
    local status, extra = '200 OK', ''
    local body = requests == 1 and '<title>安全验证码-独立验证</title>'
        or '<main>' .. string.rep('noise ', 4000) .. '本科录取率</main>'
    if path == '/start' then
        status, body = '302 Found', ''
        extra = 'Location: /session\r\nSet-Cookie: a=1; Path=/\r\nSet-Cookie: b=2; Path=/session\r\n'
    elseif path == '/session' then
        body = '<main>' .. (cookie or 'anonymous') .. '</main>'
        if cookie == 'b=2; a=1' then
            body, extra = '<script>init()</script>', 'Set-Cookie: a=3; Path=/\r\n'
        end
    elseif path == '/rotate' then
        body = '<script>init()</script>'
        extra = 'Set-Cookie: counter=' .. visits[path] .. '; Path=/\r\n'
    elseif path == '/reset' then
        body, extra = '<main>OK</main>', 'Set-Cookie: a=; Max-Age=0; Path=/\r\n'
    end
    conn:send_raw('HTTP/1.1 ' .. status .. '\r\n' .. extra .. 'Content-Type: text/html; charset=utf-8\r\nContent-Length: '
        .. #body .. '\r\nConnection: close\r\n\r\n' .. body)
    conn:close('done')
    return #data
end

local function check()
    local input = { url = 'http://' .. host .. ':' .. port .. '/page', prompt = '本科录取率' }
    local turn = research.new()
    local blocked = fetch.call(input, nil, turn)
    assert(blocked.is_error and blocked.content:find('[blocked]', 1, true), blocked.content)
    local article = fetch.call(input, nil, turn)
    assert(not article.is_error and article.content:find('本科录取率', 1, true), article.content:sub(1, 200))
    input.offset = 0
    local raw = fetch.call(input, nil, turn)
    assert(not raw.is_error and raw.content:find('truncated', 1, true))
    assert(requests == 2, 'challenge must not be cached; valid body should be reused')
    local runner = require('xagent.core.tools_run')
    local web = require('xagent.tools.web_content')
    local function read(path, offset, state)
        return fetch.call({url='http://' .. host .. ':' .. port .. path, offset=offset}, nil, state or turn)
    end
    local result = read('/start')
    assert(result.content:find('b=2; a=3', 1, true), result.content:sub(1,200))
    assert(visits['/session'] == 2 and visits['/start'] == 1)
    assert(read('/session', 0).content:find('b=2; a=3', 1, true) and visits['/session'] == 2)
    assert(read('/session', nil, research.new()).content:find('anonymous') and visits['/session'] == 3)
    assert(not read('/reset').is_error)
    assert(read('/session').content:find('b=2', 1, true) and visits['/session'] == 4)
    assert(read('/rotate').is_error and visits['/rotate'] == 2)
    local state = research.new()
    local ctx = { tool_registry = { find = function(name)
        if name == 'WebFetch' then return fetch end
        return { call = function() return { content = 'other tool' } end }
    end } }
    local calls = {
        { type = 'tool_use', name = 'WebFetch', input = input, id = 'a' },
        { type = 'tool_use', name = 'WebFetch', input = input, id = 'b' },
        { type = 'tool_use', name = 'Read', input = {}, id = 'c' },
    }
    local results = runner.run(calls, ctx, nil, nil, state)
    web.checkpoint(state, calls, results)
    assert(#results == 3 and not results[1].is_error, results[1].content)
    assert(results[2].tool_use_id == 'b' and results[2].content:find('Research limit'))
    assert(results[3].content == 'other tool' and state.rounds == 1 and state.idle == 0)
    assert(not runner.run({calls[1]}, ctx, nil, nil, research.new())[1].is_error)
end

return {
    __tick_ms = 5,
    __thread_handle = function() end,
    __init = function()
        assert(xnet.init())
        server = assert(xnet.listen(host, port, {
            on_connect = function(conn) conn:set_framing({type = 'raw', max_packet = 65536}) end,
            on_packet = on_packet,
            on_close = function(conn) buffers[conn] = nil end,
        }))
        coroutine.wrap(function()
            local ok, err = pcall(check)
            print(ok and 'WebFetch loopback PASS' or tostring(err))
            xthread.stop(ok and 0 or 1)
        end)()
    end,
    __uninit = function()
        if server then server:close('done') end
        xnet.uninit()
    end,
}
