-- Responses wire codec. Internal history stays in the agent's block format.
local json = require('xutils')
local common = require('xagent.llm.common')
local image_files = require('xagent.llm.image_files')
local function_schema = require('xagent.llm.function_schema')
local M = {}
local chains = setmetatable({}, { __mode = 'k' })

function M.endpoint(base)
    base = (base or 'https://api.openai.com/v1'):gsub('/+$', '')
    if base:match('/responses$') then return base end
    if base:match('/v%d+$') then return base .. '/responses' end
    return base .. '/v1/responses'
end

local function blocks(value)
    if type(value) == 'string' then return {{ type = 'text', text = value }} end
    return type(value) == 'table' and value or {}
end

local function text_of(value)
    if type(value) == 'string' then return value end
    local out = {}
    for _, b in ipairs(blocks(value)) do
        if b.type == 'text' then out[#out + 1] = b.text or '' end
    end
    return table.concat(out, '\n')
end

local function image_part(b)
    local s = b.source or {}
    if s.type == 'file' then return { type = 'input_image', file_id = s.file_id } end
    local url = s.type == 'url' and s.url
        or (s.type == 'base64' and ('data:' .. (s.media_type or 'image/png') .. ';base64,' .. (s.data or '')))
    if url then return { type = 'input_image', image_url = url } end
end

function M.convert_messages(messages)
    local out = {}
    for _, msg in ipairs(messages or {}) do
        local parts = {}
        local function flush()
            if #parts > 0 then
                out[#out + 1] = { role = msg.role, content = parts }
                parts = {}
            end
        end
        for _, b in ipairs(blocks(msg.content)) do
            if b.type == 'text' then
                parts[#parts + 1] = { type = msg.role == 'assistant' and 'output_text' or 'input_text', text = b.text or '' }
            elseif b.type == 'image' and msg.role == 'user' then
                local p = image_part(b); if p then parts[#parts + 1] = p end
            elseif b.type == 'tool_use' then
                flush()
                out[#out + 1] = { type = 'function_call', call_id = b.id, name = b.name,
                    arguments = json.json_pack(b.input or {}) }
            elseif b.type == 'tool_result' then
                flush()
                out[#out + 1] = { type = 'function_call_output', call_id = b.tool_use_id,
                    output = text_of(b.content) }
                for _, p in ipairs(blocks(b.content)) do
                    if p.type == 'image' then
                        local img = image_part(p)
                        if img then out[#out + 1] = { role = 'user', content = {img} } end
                    end
                end
            elseif b.type == 'thinking' and type(b.responses_item) == 'table' then
                flush()
                out[#out + 1] = b.responses_item
            end
        end
        flush()
    end
    return out
end

function M.build_request(cfg, params)
    local codex = cfg.auth_type == 'chatgpt'
    -- Tagged so an empty history still encodes as "input":[]. Arrays decoded
    -- from JSON (reasoning.summary, content, tool schemas) carry the tag already.
    local input = setmetatable(M.convert_messages(params.messages), json.json_array_mt)
    local body = { model = params.model or cfg.model, input = input,
        instructions = text_of(params.system), stream = true, store = false,
        include = { 'reasoning.encrypted_content' } }
    if params.store_response and not codex then
        body.store = true
        body.previous_response_id = params.previous_response_id
    end
    if not codex then body.max_output_tokens = params.max_tokens or cfg.max_tokens or 4096 end
    if cfg.reasoning_effort and cfg.reasoning_effort ~= '' then body.reasoning = { effort = cfg.reasoning_effort } end
    if params.tools and #params.tools > 0 then
        body.tools = {}
        local supports_strict = function_schema.supports_strict(cfg, body.model)
        for _, t in ipairs(params.tools) do
            local parameters, strict = function_schema.parameters(t, supports_strict)
            body.tools[#body.tools + 1] = { type = 'function', name = t.name, description = t.description,
                parameters = parameters, strict = strict }
        end
        body.parallel_tool_calls = true
    end
    local choice = params.tool_choice
    if type(choice) == 'table' then
        if choice.type == 'tool' then body.tool_choice = { type = 'function', name = choice.name }
        elseif choice.type == 'any' then body.tool_choice = 'required'
        else body.tool_choice = choice.type end
    end
    local headers = { ['Content-Type'] = 'application/json', Accept = 'text/event-stream',
        Authorization = 'Bearer ' .. tostring(cfg.api_key or '') }
    if cfg.account_id then headers['ChatGPT-Account-Id'] = cfg.account_id end
    return { url = codex and 'https://chatgpt.com/backend-api/codex/responses' or M.endpoint(cfg.base_url),
        headers = headers, body = assert(common.json_encode(body)) }
end

function M.new_decoder(cb)
    cb = cb or {}
    local self = { slots = {}, closed = false }
    local function fail(message)
        if self.closed then return end
        self.closed = true
        if cb.on_error then cb.on_error(message) end
    end
    local function slot(index)
        index = tonumber(index) or 0
        if not self.slots[index] then self.slots[index] = { texts = {}, args = '' } end
        return self.slots[index]
    end
    local function item(index, value)
        local s = slot(index)
        s.item = value
        if value.type == 'function_call' and not s.started then
            s.started = true
            if cb.on_tool_use_start then cb.on_tool_use_start(value.call_id, value.name) end
        end
        return s
    end
    local function complete(r, incomplete)
        -- Final output is authoritative; also handles servers that omit deltas.
        for i, value in ipairs(r.output or {}) do item(i - 1, value) end
        local content, keys, tools = {}, {}, false
        for k in pairs(self.slots) do keys[#keys + 1] = k end
        table.sort(keys)
        for _, k in ipairs(keys) do
            local s = self.slots[k]
            local v = s.item or {}
            if v.type == 'function_call' then
                if type(v.call_id) ~= 'string' or v.call_id == '' or type(v.name) ~= 'string' or v.name == '' then
                    return fail('Responses returned an invalid tool call')
                end
                tools = true
                content[#content + 1] = { type = 'tool_use', id = v.call_id, name = v.name,
                    input = common.parse_tool_input((v.arguments and v.arguments ~= '') and v.arguments or s.args, v.name) }
            elseif v.type == 'reasoning' then
                local summary = {}
                for _, p in ipairs(v.summary or {}) do summary[#summary + 1] = p.text or '' end
                content[#content + 1] = { type = 'thinking', thinking = table.concat(summary, '\n'),
                    responses_item = v }
            else
                local parts = v.content or {}
                if #parts == 0 then
                    local indices = {}; for n in pairs(s.texts) do indices[#indices + 1] = n end
                    table.sort(indices)
                    for _, n in ipairs(indices) do parts[#parts + 1] = { text = s.texts[n] } end
                end
                for n, p in ipairs(parts) do
                    local text = p.text or p.refusal or ''
                    content[#content + 1] = { type = 'text', text = text }
                    local streamed = s.texts[n - 1] or ''
                    if #text > #streamed and text:sub(1, #streamed) == streamed and cb.on_text then
                        cb.on_text(text:sub(#streamed + 1))
                    end
                end
            end
        end
        local u = r.usage or {}
        local cached = (u.input_tokens_details or {}).cached_tokens or 0
        self.closed = true
        if cb.on_done then cb.on_done({ message = { role = 'assistant', content = content }, id = r.id,
            stop_reason = incomplete and 'max_tokens' or (tools and 'tool_use' or 'end_turn'),
            usage_missing = not r.usage or nil,
            usage = { input_tokens = math.max(0, (u.input_tokens or 0) - cached), output_tokens = u.output_tokens or 0,
                cache_read_input_tokens = cached > 0 and cached or nil } }) end
    end
    function self:on_sse(event, data)
        if self.closed or data == '[DONE]' then return end
        local ok, e = pcall(json.json_unpack, data or '')
        if not ok or type(e) ~= 'table' then return fail('Invalid Responses stream JSON') end
        local kind = e.type or event
        if cb.on_response_start and type(kind) == 'string' and kind:match('^response%.')
            and kind ~= 'response.failed' and kind ~= 'response.incomplete' and kind ~= 'response.error' then
            cb.on_response_start()
        end
        if kind == 'response.output_item.added' or kind == 'response.output_item.done' then
            if type(e.item) == 'table' then item(e.output_index, e.item) end
        elseif kind == 'response.output_text.delta' or kind == 'response.refusal.delta' then
            local s, n = slot(e.output_index), e.content_index or 0
            s.texts[n] = (s.texts[n] or '') .. (e.delta or '')
            if cb.on_text then cb.on_text(e.delta or '') end
        elseif kind == 'response.function_call_arguments.delta' then
            local s = slot(e.output_index); s.args = s.args .. (e.delta or '')
            if s.item and cb.on_tool_input then cb.on_tool_input(s.item.call_id, e.delta or '') end
        elseif kind == 'response.function_call_arguments.done' then
            local s = slot(e.output_index); s.args = e.arguments or s.args
            if s.item then s.item.arguments = s.args end
        elseif kind == 'response.completed' then complete(e.response or {})
        elseif kind == 'response.incomplete' then
            local r = e.response or {}
            if (r.incomplete_details or {}).reason == 'max_output_tokens' then complete(r, true)
            else fail('Responses incomplete: ' .. tostring((r.incomplete_details or {}).reason)) end
        elseif kind == 'response.failed' or kind == 'error' then
            local err = e.error or (e.response or {}).error or e
            fail(type(err) == 'table' and (err.message or 'Responses request failed') or tostring(err))
        end
    end
    function self:finish()
        if not self.closed then fail('Responses stream ended before completion; tool calls were not executed') end
    end
    return self
end

function M.stream_message(cfg, params, cb)
    local history = params.messages
    if cfg.auth_type == 'chatgpt' and params.continue_response and history then
        return require('xagent.llm.responses_websocket').stream(M, cfg, params, cb)
    end
    if cfg.responses_store ~= true or not params.continue_response or not history or cfg.auth_type
        or M.endpoint(cfg.base_url) ~= 'https://api.openai.com/v1/responses' then
        return image_files.stream('responses', M, cfg, params, cb)
    end

    local model = params.model or cfg.model
    local account = json.sha256(cfg.api_key or '')
    local snapshot = table.move(history, 1, #history, 1, {})
    local previous = chains[history]
    if previous and previous.model == model and previous.account == account and #snapshot > #previous.prefix then
        -- Compaction replaces changed messages even when it reuses the history array.
        for i, message in ipairs(previous.prefix) do
            if snapshot[i] ~= message then previous = nil; break end
        end
    else
        previous = nil
    end

    local function send(parent)
        local request = {}; for k, v in pairs(params) do request[k] = v end
        request.store_response = true
        request.previous_response_id = parent and parent.id
        request.messages = parent and table.move(snapshot, #parent.prefix + 1, #snapshot, 1, {}) or snapshot
        local callbacks = setmetatable({
            on_done = function(result)
                if result.stop_reason ~= 'max_tokens' and type(result.id) == 'string' and result.id ~= '' then
                    local prefix = table.move(snapshot, 1, #snapshot, 1, {})
                    prefix[#prefix + 1] = result.message
                    chains[history] = { prefix = prefix, id = result.id, model = model, account = account }
                end
                if cb and cb.on_done then cb.on_done(result) end
            end,
            on_error = function(message)
                local lower = message:lower()
                if parent and (lower:match('^http 400:') or lower:match('^http 404:'))
                    and (lower:find('previous_response', 1, true) or lower:find(parent.id:lower(), 1, true)) then
                    if chains[history] == parent then chains[history] = nil end
                    return send(nil)
                end
                if cb and cb.on_error then cb.on_error(message) end
            end,
        }, { __index = cb })
        return image_files.stream('responses', M, cfg, request, callbacks)
    end

    return send(previous)
end
return M
