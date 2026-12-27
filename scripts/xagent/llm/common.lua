-- xagent/llm/common.lua — pieces shared by every wire-protocol adapter.
--
-- Each adapter (anthropic.lua, openai.lua) is a "codec": build_request(cfg,
-- params) -> { url, headers, body } and new_decoder(cb) -> { on_sse, finish }.
-- The decoder always reports an Anthropic-shaped result (content blocks,
-- stop_reason 'end_turn'|'tool_use'|'max_tokens', usage.input_tokens/...),
-- which is the one internal format the loop, session and tools understand.
-- This module owns what doesn't depend on the protocol: the retry policy, the
-- API-log bookkeeping, and turning an accumulated tool-argument string into an
-- input table.

local stream = dofile('scripts/core/share/xhttp_stream.lua')
local xutils = require('xutils')
local api_log = require('xagent.llm.api_log')

local M = {}

local pending = {}
function M.cancel_stopped()
    -- Closing a stream may synchronously resume its owner and change pending.
    local stopped = {}
    for abort, should_stop in pairs(pending) do
        if should_stop() then stopped[#stopped + 1] = abort end
    end
    for _, abort in ipairs(stopped) do abort('cancelled') end
end

-- ── canonical request JSON ─────────────────────────────────────────────────
-- json_pack emits object keys in Lua hash order, and LuaJIT seeds its string
-- hash per process: the same tools schema or history block serializes with a
-- different key order after every restart, so the provider's prompt cache
-- (keyed on the exact prefix) misses the whole conversation on the first
-- request. Encode request bodies with object keys sorted instead. Leaves still
-- go through json_pack, so numbers/strings are byte-identical to before and
-- invalid UTF-8 still fails the encode (nil) exactly as json_pack does. Table
-- shape follows json_pack: consecutive integer keys 1..n (n > 0) are an
-- array, anything else an object; json_null is null. An empty table is {}
-- unless it carries xutils.json_array_mt, which json_unpack sets on every
-- decoded array, so a decoded [] re-encodes as [] (older runtimes lack the tag).
local json_null = xutils.json_null
local json_array_mt = xutils.json_array_mt

local function encode(v, out)
    if v == json_null then out[#out + 1] = 'null'; return true end
    if type(v) ~= 'table' then
        local s = xutils.json_pack(v)
        if not s then return false end
        out[#out + 1] = s
        return true
    end
    local n, count, array = #v, 0, true
    for k in pairs(v) do
        count = count + 1
        if type(k) ~= 'number' or k < 1 or k > n or k % 1 ~= 0 then array = false end
    end
    if array and count == n
        and (n > 0 or (json_array_mt ~= nil and getmetatable(v) == json_array_mt)) then
        out[#out + 1] = '['
        for i = 1, n do
            if i > 1 then out[#out + 1] = ',' end
            if not encode(v[i], out) then return false end
        end
        out[#out + 1] = ']'
        return true
    end
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = tostring(k) end
    table.sort(keys)
    local lookup = {}
    for k, val in pairs(v) do lookup[tostring(k)] = val end
    out[#out + 1] = '{'
    for i, k in ipairs(keys) do
        if i > 1 then out[#out + 1] = ',' end
        local ks = xutils.json_pack(k)
        if not ks then return false end
        out[#out + 1] = ks
        out[#out + 1] = ':'
        if not encode(lookup[k], out) then return false end
    end
    out[#out + 1] = '}'
    return true
end

-- json_encode(value) -> string | nil. Deterministic json_pack (sorted keys).
function M.json_encode(value)
    local out = {}
    if not encode(value, out) then return nil end
    return table.concat(out)
end

-- Parse a tool call's accumulated JSON arguments. On failure, DON'T swallow the
-- reason: json_unpack returns (nil, "json unpack error at <pos>: <msg>"); a
-- raised error comes back as parsed. Keep both _raw and _error so tools_run can
-- surface the real cause to the model instead of a misleading "X is required"
-- (which the model just blindly retries → infinite loop).
function M.parse_tool_input(acc, tool_name)
    if acc == nil or acc == '' then return {} end
    local ok, parsed, perr = pcall(xutils.json_unpack, acc)
    if ok and type(parsed) == 'table' then return parsed end
    local reason = (not ok) and tostring(parsed) or tostring(perr or 'invalid json')
    -- Diagnostic dump (latest failure) for root-causing: the offending byte
    -- region around err.pos reveals invalid UTF-8 vs. an unescaped control char
    -- vs. truncation.
    pcall(function()
        local f = io.open('tool_json_fail.txt', 'wb')
        if not f then return end
        f:write('tool: ', tostring(tool_name), '\n')
        f:write('error: ', reason, '\n')
        f:write('acc_len: ', tostring(#acc), '\n')
        local pos = tonumber(reason:match('at (%d+)'))
        if pos and pos >= 1 then
            local a = math.max(1, pos - 80)
            local z = math.min(#acc, pos + 80)
            f:write('context[', a, '..', z, ']:\n', acc:sub(a, z), '\n')
            f:write('hex around pos ', pos, ':\n')
            for k = math.max(1, pos - 16), math.min(#acc, pos + 16) do
                f:write(string.format('%02X ', acc:byte(k)))
            end
            f:write('\n')
        end
        f:write('--- full acc ---\n', acc, '\n')
        f:close()
    end)
    return { _raw = acc, _error = reason }
end

-- Both Anthropic and OpenAI wrap HTTP errors as { error = { message = ... } };
-- Gemini wraps that object in an array; some gateways put message at the top level.
function M.format_http_error(status, body)
    local msg = body or ''
    local ok, parsed = pcall(xutils.json_unpack, body or '')
    if ok and type(parsed) == 'table' and type(parsed[1]) == 'table' and parsed.error == nil then
        parsed = parsed[1]
    end
    if ok and type(parsed) == 'table' then
        local detail = type(parsed.error) == 'table' and parsed.error or parsed
        if type(detail.message) == 'string' and detail.message:find('%S') then msg = detail.message end
    end
    if #tostring(msg) > 500 then msg = tostring(msg):sub(1, 500) .. '...' end
    return string.format('HTTP %s: %s', tostring(status), msg)
end

-- ── one streaming request, with retry on transient failures ────────────────
-- stream_message(codec, cfg, params, cb)
--   cb = { on_text(delta), on_tool_use_start(id, name), on_tool_input(id, frag),
--          on_done(result), on_error(msg) }
--   params = { messages, system?, tools?, model?, max_tokens?, tool_choice? }
-- After visible output, only replay interrupted streams for consumers
-- that can discard provisional text and tool starts via on_stream_retry.
-- A 4xx (other than 429) is a real client error and is surfaced immediately.
function M.stream_message(codec, cfg, params, cb)
    cb = cb or {}
    local max_retries = tonumber(cfg.max_retries) or 2

    local attempt
    attempt = function(n)
        local ok, req = pcall(codec.build_request, cfg, params)
        if not ok then
            if cb.on_error then cb.on_error(tostring(req)) end
            return
        end

        -- Record this HTTP attempt (in-memory, for the GUI's "API 记录" panel).
        -- Each attempt is its own entry, so retried/dropped requests show up too.
        local rec = api_log.begin({
            session_id = params.session_id,
            model = params.model or cfg.model, url = req.url, method = 'POST',
            body = req.body, headers = req.headers,
        })

        local got_content = false
        local close_reason, events = nil, 0
        local timer = require('xtimer')
        if not timer.inited() then timer.init(16) end
        local conn, watchdog, finished, abort
        local last_data, timeout_seconds = os.time(), 300
        local function finish()
            if finished then return false end
            finished = true
            if abort then pending[abort] = nil end
            if watchdog then watchdog:del() end
            return true
        end
        local function retry_or_fail(msg, transient)
            if not finish() then return end
            if type(msg) == 'string' and msg:find('^no response from model:') then
                local reason = tostring(close_reason or ''):match('^[%w_%-]+$') or 'closed'
                msg = ('no response from model: %s, %d body bytes, %d SSE events (%s)'):format(
                    rec.status and ('HTTP ' .. rec.status) or 'no HTTP headers',
                    rec.raw_bytes, events, reason)
                -- A gateway may return a JSON error instead of an SSE stream.
                if rec.status == 200 and events == 0 and rec.raw_bytes > 0 and rec.raw_bytes <= 65536 then
                    local ok, obj = pcall(xutils.json_unpack, table.concat(rec._raw))
                    local err = ok and type(obj) == 'table' and obj.error
                    if type(err) == 'table' then err = err.message end
                    if type(err) == 'string' and err:find('%S') then
                        msg = 'Model error (HTTP 200): ' .. err:sub(1, 500)
                    end
                end
            end
            api_log.fail(rec, { error = msg })
            -- MiniMax can report a server error inside an otherwise valid SSE stream.
            local interrupted = type(msg) == 'string' and
                (msg:match('^connection error:') or msg:find('stream ended before', 1, true)
                    or msg:match('%(5%d%d%)%s*$') or msg:match('^HTTP 5%d%d:'))
            if transient and n < max_retries and (not got_content or (interrupted and cb.on_stream_retry))
                and not (params.should_stop and params.should_stop()) then
                if cb.on_stream_retry then cb.on_stream_retry(n + 1, got_content, msg) end
                attempt(n + 1)            -- immediate re-attempt (fresh connection)
            elseif cb.on_error then
                cb.on_error(msg)
            end
        end

        -- Headers and keepalives don't establish that the model has resumed.
        -- Reasoning may precede visible output and must not change replay eligibility.
        local waiting = n > 0 and cb.on_stream_resumed
        local function resumed()
            if not waiting or finished then return end
            waiting = nil
            cb.on_stream_resumed()
        end
        local decoder = codec.new_decoder({
            on_response_start = waiting and resumed or nil,
            on_text = function(t) got_content = true; if cb.on_text then cb.on_text(t) end end,
            on_tool_use_start = function(id, name)
                got_content = true
                if cb.on_tool_use_start then cb.on_tool_use_start(id, name) end
            end,
            on_tool_input = cb.on_tool_input,
            on_done = function(r)
                if not finish() then return end
                api_log.finish(rec, r)
                if cb.on_done then cb.on_done(r) end
            end,
            -- decoder errors include the "connection closed before any data"
            -- case (got_any=false) and in-stream error events — both transient.
            on_error = function(m) retry_or_fail(m, true) end,
        }, cfg)

        -- A stalled HTTP stream can stay connected indefinitely. Mark it
        -- finished before close(), which can synchronously call on_done.
        abort = function(msg)
            if not finish() then return end
            api_log.fail(rec, { error = msg })
            if conn then conn:close(msg) end
            if cb.on_error then cb.on_error(msg) end
        end
        local poll_ms = params.should_stop and 50 or 500
        local function check_stream()
            watchdog = nil
            if finished then return end
            local cancelled = params.should_stop and params.should_stop()
            if not cancelled and os.time() - last_data < timeout_seconds then
                watchdog = timer.add(poll_ms, check_stream, 1)
                return
            end
            abort(cancelled and 'cancelled' or
                ('Model stream timed out after %d seconds without data'):format(timeout_seconds))
        end
        conn = stream.request({
            url = req.url, method = 'POST', headers = req.headers, body = req.body,
            verify = cfg.verify, ca_file = cfg.ca_file, proxy = cfg.proxy,
        }, {
            on_headers = function(status) if not finished then api_log.set_status(rec, status) end end,
            on_body = function(chunk) if not finished then api_log.append_raw(rec, chunk) end end,
            on_sse = function(event, data)
                if finished then return end
                events = events + 1
                last_data, timeout_seconds = os.time(), 180
                decoder:on_sse(event, data)
            end,
            on_done = function(reason)
                if finished then return end
                close_reason = reason
                decoder:finish()
            end,
            on_error = function(err) retry_or_fail('connection error: ' .. tostring(err), true) end,
            on_http_error = function(status, body)
                if finished then return end
                local transient = (status == 429 or status >= 500)
                api_log.set_status(rec, status)
                retry_or_fail(M.format_http_error(status, body), transient)
            end,
        })
        if not finished then
            watchdog = timer.add(poll_ms, check_stream, 1)
            pending[abort] = params.should_stop
        end
    end

    attempt(0)
end

return M
