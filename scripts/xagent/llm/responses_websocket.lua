-- One Responses WebSocket per active chat. Response IDs are valid only on
-- the connection that produced them, so a new connection starts with replay.
local json = require('xutils')
local common = require('xagent.llm.common')
local api_log = require('xagent.llm.api_log')
local websocket = require('xagent.llm.websocket')
local M = {}

local sessions = setmetatable({}, { __mode = 'k' })
local SSE_COOLDOWN_MS = 60000

local function stop_timer(session)
    if session.timer then session.timer:del(); session.timer = nil end
end

local function close(session)
    stop_timer(session)
    if session.socket then session.socket:close(); session.socket = nil end
    session.prefix, session.response_id = nil, nil
end

local function timeout(session, seconds, fn)
    stop_timer(session)
    if xtimer and xtimer.inited() then
        session.timer = xtimer.add(seconds * 1000, function()
            session.timer = nil
            fn()
        end, 1)
    end
end

local function matching_prefix(prefix, messages)
    if not prefix or #prefix >= #messages then return false end
    -- The agent replaces edited or compacted messages instead of mutating them.
    for i, message in ipairs(prefix) do
        if messages[i] ~= message then return false end
    end
    return true
end

function M.stream(codec, cfg, params, cb)
    cb = cb or {}
    local history = params.messages
    local model = params.model or cfg.model
    local identity = json.sha256(cfg.api_key or '')
    local session = sessions[history]
    if session and session.pending then return common.stream_message(codec, cfg, params, cb) end
    if session and (session.identity ~= identity or session.account ~= cfg.account_id or session.model ~= model
        or session.proxy ~= cfg.proxy or session.verify ~= cfg.verify or session.ca_file ~= cfg.ca_file) then
        close(session)
        session = nil
    end
    if not session then
        session = { identity = identity, account = cfg.account_id, model = model,
            proxy = cfg.proxy, verify = cfg.verify, ca_file = cfg.ca_file }
        sessions[history] = session
    end
    if session.sse_until and xtimer.now_ms() < session.sse_until then
        return common.stream_message(codec, cfg, params, cb)
    end
    session.sse_until = nil
    local snapshot = table.move(history, 1, #history, 1, {})

    local function attempt()
        local parent = session.socket and matching_prefix(session.prefix, snapshot) and session.response_id or nil
        local request = {}; for k, v in pairs(params) do request[k] = v end
        request.messages = parent and table.move(snapshot, #session.prefix + 1, #snapshot, 1, {}) or snapshot
        local built, req = pcall(codec.build_request, cfg, request)
        if not built then
            if cb.on_error then cb.on_error(tostring(req)) end
            return
        end
        local body = json.json_unpack(req.body)
        body.type, body.previous_response_id = 'response.create', parent
        local payload = assert(common.json_encode(body))
        local headers = { Authorization = req.headers.Authorization, ['ChatGPT-Account-Id'] = cfg.account_id,
            ['OpenAI-Beta'] = 'responses_websockets=2026-02-06' }
        local rec = api_log.begin({ session_id = params.session_id, model = model, url = req.url:gsub('^https:', 'wss:'),
            method = 'WebSocket', body = payload, headers = headers })
        local pending = { output = false }
        session.pending = pending

        function pending.fail(message, recover)
            if session.pending ~= pending then return end
            session.pending = nil
            close(session)
            local status = tonumber(message:match('^HTTP (%d+):'))
            if status and not rec.status then api_log.set_status(rec, status) end
            api_log.fail(rec, { error = message })
            if recover and not pending.output and status ~= 401 then
                if parent then return attempt() end
                -- A proxy that refuses upgrade should not delay every tool response.
                session.sse_until = xtimer.now_ms() + SSE_COOLDOWN_MS
                return common.stream_message(codec, cfg, params, cb)
            end
            if cb.on_error then cb.on_error(message) end
        end

        local decoder = codec.new_decoder({
            on_text = function(text)
                pending.output = true
                if cb.on_text then cb.on_text(text) end
            end,
            on_tool_use_start = function(id, name)
                pending.output = true
                if cb.on_tool_use_start then cb.on_tool_use_start(id, name) end
            end,
            on_tool_input = cb.on_tool_input,
            on_error = function(message) pending.fail(message, false) end,
            on_done = function(result)
                session.pending = nil
                if result.stop_reason ~= 'max_tokens' and type(result.id) == 'string' and result.id ~= '' then
                    session.prefix = snapshot
                    session.prefix[#snapshot + 1] = result.message
                    session.response_id = result.id
                else
                    session.prefix, session.response_id = nil, nil
                end
                timeout(session, 300, function() close(session) end)
                api_log.finish(rec, result)
                if cb.on_done then cb.on_done(result) end
            end,
        }, cfg)

        function pending.receive(text)
            api_log.append_raw(rec, text .. '\n')
            local ok, event = pcall(json.json_unpack, text)
            if not ok or type(event) ~= 'table' then return pending.fail('Invalid Responses WebSocket event', true) end
            if event.type == 'error' then
                local detail = type(event.error) == 'table' and event.error or event
                local status = tonumber(event.status or event.status_code)
                local message = tostring(detail.message or 'Responses WebSocket request failed')
                if status then message = 'HTTP ' .. status .. ': ' .. message end
                local reconnect = detail.code == 'previous_response_not_found'
                    or detail.code == 'websocket_connection_limit_reached'
                return pending.fail(message, reconnect)
            end
            timeout(session, 180, function() pending.fail('Responses WebSocket stream timed out', true) end)
            decoder:on_sse(event.type, text)
        end

        local function send(socket)
            session.socket = socket
            api_log.set_status(rec, 101)
            timeout(session, 180, function() pending.fail('Responses WebSocket stream timed out', true) end)
            local sent, err = socket:send(payload)
            if not sent then pending.fail('WebSocket send failed: ' .. tostring(err), true) end
        end
        if session.socket then return send(session.socket) end
        websocket.connect({ url = req.url, headers = headers, proxy = cfg.proxy,
            verify = cfg.verify, ca_file = cfg.ca_file }, {
            on_open = send,
            on_message = function(text)
                if session.pending then session.pending.receive(text) end
            end,
            on_error = function(message)
                if session.pending then session.pending.fail(message, true) else close(session) end
            end,
        })
    end

    return attempt()
end

return M
