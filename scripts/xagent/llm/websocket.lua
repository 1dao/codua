-- Callback-based WebSocket client on the same TLS and proxy stack as SSE.
local xutils = require('xutils')
local http = dofile('scripts/core/share/xhttp_codec.lua')
local parse_head = dofile('scripts/core/share/xhttp_stream.lua')._parse_head
local proxy_client = dofile('scripts/core/share/xproxy.lua')
local random_bytes = dofile('scripts/core/share/xoauth.lua').random_bytes

-- The pinned core codec uses a core-relative dependency. Codua runs from
-- the parent checkout and only vendors the HTTP helpers it uses directly.
local ws = assert(loadfile('core/scripts/core/share/xwebsocket.lua', 't', setmetatable({
    dofile = function(path) return dofile('core/' .. path) end,
}, { __index = _G })))()

local M = {}
local MAX_MESSAGE = 32 * 1024 * 1024

function M.connect(opts, cb)
    local self = { closed = false }
    local conn, tunnel, timer
    local buffer, fragments, fragment_bytes = '', nil, 0

    function self:close()
        if self.closed then return end
        self.closed = true
        if timer then timer:del(); timer = nil end
        local transport = conn or tunnel
        if transport and not transport:is_closed() then transport:close('websocket_closed') end
    end

    local function fail(message)
        if self.closed then return end
        self:close()
        cb.on_error(message)
    end

    local function send(opcode, data)
        if self.closed or not self.ready then return nil, 'WebSocket is closed' end
        local key, err = random_bytes(4)
        if not key then return nil, err end
        return conn:send_raw(ws.encode(opcode, data, { mask = true, mask_key = key }))
    end

    function self:send(text) return send(ws.OP_TEXT, text) end

    local scheme, host, port, path = http.parse_url(opts.url)
    if scheme ~= 'https' and scheme ~= 'http' then
        fail('invalid WebSocket endpoint')
        return self
    end
    local proxy, err = proxy_client.parse(opts.proxy)
    local nonce, random_err = random_bytes(16)
    if err or not nonce then fail(err or random_err); return self end
    local key = xutils.base64_encode(nonce)
    local default_port = scheme == 'https' and 443 or 80
    local authority = host:find(':', 1, true) and '[' .. host .. ']' or host
    if port ~= default_port then authority = authority .. ':' .. port end
    local handshake = { 'GET ' .. path .. ' HTTP/1.1', 'Host: ' .. authority,
        'Upgrade: websocket', 'Connection: Upgrade', 'Sec-WebSocket-Version: 13', 'Sec-WebSocket-Key: ' .. key }
    for name, value in pairs(opts.headers or {}) do
        handshake[#handshake + 1] = http.clean_header(name) .. ': ' .. http.clean_header(value)
    end

    local handler = {}
    function handler.on_connect(c)
        conn = c
        local ok, send_err = c:send_raw(table.concat(handshake, '\r\n') .. '\r\n\r\n')
        if not ok then fail('WebSocket handshake send failed: ' .. tostring(send_err)) end
    end

    local function process_frame(frame)
        if frame.masked or frame.rsv ~= 0 then return fail('Invalid WebSocket frame flags') end
        local opcode, payload = frame.opcode, frame.payload
        if opcode >= 8 and (not frame.fin or #payload > 125) then return fail('Invalid WebSocket control frame') end
        if opcode == ws.OP_PING then
            local ok, send_err = send(ws.OP_PONG, payload)
            if not ok then fail(tostring(send_err)) end
        elseif opcode == ws.OP_CLOSE then
            send(ws.OP_CLOSE, payload)
            fail('WebSocket closed by server')
        elseif opcode == ws.OP_TEXT and not fragments then
            if frame.fin then cb.on_message(payload)
            else fragments, fragment_bytes = {payload}, #payload end
        elseif opcode == ws.OP_CONT and fragments then
            fragment_bytes = fragment_bytes + #payload
            if fragment_bytes > MAX_MESSAGE then return fail('WebSocket message too large') end
            fragments[#fragments + 1] = payload
            if frame.fin then
                local text = table.concat(fragments)
                fragments = nil
                cb.on_message(text)
            end
        elseif opcode ~= ws.OP_PONG then
            fail('Unexpected WebSocket opcode ' .. opcode)
        end
    end

    local function on_data(_, data)
        if self.closed then return #data end
        buffer = buffer .. data
        if not self.ready then
            local sep = buffer:find('\r\n\r\n', 1, true)
            if (sep or #buffer) > 65536 then fail('WebSocket handshake headers too large'); return #data end
            if not sep then return #data end
            local status, headers = parse_head(buffer:sub(1, sep - 1))
            buffer = buffer:sub(sep + 4)
            if status ~= 101 then fail('HTTP ' .. status .. ': WebSocket upgrade rejected'); return #data end
            local connection = ',' .. (headers.connection or ''):lower():gsub('%s+', '') .. ','
            if (headers.upgrade or ''):lower() ~= 'websocket' or not connection:find(',upgrade,', 1, true)
                or headers['sec-websocket-accept'] ~= ws.accept_key(key) then
                fail('Invalid WebSocket upgrade response')
                return #data
            end
            if timer then timer:del(); timer = nil end
            self.ready = true
            cb.on_open(self)
        end
        local pos = 1
        while not self.closed and pos <= #buffer do
            local frame, next_pos, frame_err = ws.decode(buffer, pos, { max_frame_size = MAX_MESSAGE })
            if not frame then
                if frame_err ~= 'incomplete' then fail('Invalid WebSocket frame: ' .. tostring(frame_err)) end
                break
            end
            pos = next_pos
            process_frame(frame)
        end
        buffer = buffer:sub(pos)
        return #data
    end
    handler.on_packet, handler.on_recv = on_data, on_data
    function handler.on_close(_, reason) fail('WebSocket connection closed: ' .. tostring(reason)) end

    local tls = { tls = scheme == 'https', host = host, port = port,
        server_name = host, verify = opts.verify ~= false, ca_file = opts.ca_file }
    if xtimer and not xtimer.inited() then xtimer.init(16) end
    if xtimer and xtimer.inited() then
        timer = xtimer.add(15000, function() timer = nil; fail('WebSocket handshake timed out') end, 1)
    end
    if proxy then
        tunnel = proxy_client.open_tunnel(proxy, host, port, {
            on_ready = function(tconn, extra)
                local attached, attach_err = proxy_client.attach(tconn, extra, handler, tls)
                if attached then conn = attached else fail(attach_err) end
            end,
            on_error = fail,
        })
    elseif tls.tls then
        if xnet.connect_tls then conn, err = xnet.connect_tls(host, port, handler, tls)
        else err = 'TLS unavailable' end
    else
        conn, err = xnet.connect(host, port, handler)
    end
    if not conn and not tunnel and not self.closed then fail('WebSocket connect failed: ' .. tostring(err)) end
    return self
end

return M
