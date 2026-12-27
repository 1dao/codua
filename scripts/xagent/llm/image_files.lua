-- Resolve image uploads for the wire request. Session history keeps its original
-- blocks so provider switches and inline fallback can still use the image.
local json = require('xutils')
local async = dofile('scripts/core/share/xasync.lua')
local http = dofile('scripts/core/share/xhttp_client.lua')
local common = require('xagent.llm.common')
local M = {}

local TTL = 86400
local uploads = setmetatable({}, { __mode = 'k' })
local extensions = {
    ['image/png'] = 'png', ['image/jpeg'] = 'jpg',
    ['image/gif'] = 'gif', ['image/webp'] = 'webp',
}

local function upload_target(kind, cfg, codec)
    if type(cfg.api_key) ~= 'string' or cfg.api_key == '' or cfg.auth_type
        or cfg.auth_style == 'anthropic_oauth' then return end
    if kind == 'responses' and codec.endpoint(cfg.base_url) == 'https://api.openai.com/v1/responses' then
        return 'https://api.openai.com/v1/files', { Authorization = 'Bearer ' .. cfg.api_key }, {
            purpose = 'vision', ['expires_after[anchor]'] = 'created_at', ['expires_after[seconds]'] = TTL,
        }
    end
    local base = (cfg.base_url or 'https://api.anthropic.com'):gsub('/+$', '')
    if kind == 'anthropic' and base == 'https://api.anthropic.com' then
        local headers = { ['anthropic-version'] = '2026-10-21' }
        if cfg.auth_style == 'bearer' then headers.Authorization = 'Bearer ' .. cfg.api_key
        else headers['x-api-key'] = cfg.api_key end
        return base .. '/v1/files', headers, { expires_in_seconds = TTL }
    end
end

local function upload(source, cfg, url, headers, fields)
    local media_type = source.media_type or 'image/png'
    local ext = extensions[media_type]
    if not ext or type(source.data) ~= 'string' then return end
    local bytes = json.base64_decode(source.data)
    if not bytes or bytes == '' then return end

    local boundary = 'codua-image-upload'
    while bytes:find(boundary, 1, true) do boundary = boundary .. '-' end
    local parts = {}
    for name, value in pairs(fields) do
        parts[#parts + 1] = '--' .. boundary .. '\r\nContent-Disposition: form-data; name="'
            .. name .. '"\r\n\r\n' .. value .. '\r\n'
    end
    parts[#parts + 1] = '--' .. boundary .. '\r\nContent-Disposition: form-data; name="file"; filename="image.'
        .. ext .. '"\r\nContent-Type: ' .. media_type .. '\r\n\r\n' .. bytes .. '\r\n--' .. boundary .. '--\r\n'
    headers['Content-Type'] = 'multipart/form-data; boundary=' .. boundary
    local err, response = async.await(function(done)
        http.request({ method = 'POST', url = url, headers = headers, body = table.concat(parts),
            max_redirects = 0, timeout_ms = 60000, proxy = cfg.proxy, verify = cfg.verify, ca_file = cfg.ca_file }, done)
    end)
    if err or not response or response.status < 200 or response.status >= 300 then return end
    local ok, result = pcall(json.json_unpack, response.body)
    if ok and type(result) == 'table' and type(result.id) == 'string' and result.id ~= '' then return result.id end
end

local function file_for(source, scope, cfg, url, headers, fields)
    local scoped = uploads[source]
    if not scoped then scoped = {}; uploads[source] = scoped end
    local entry = scoped[scope]
    if entry and entry.waiters then
        async.await(function(done) entry.waiters[#entry.waiters + 1] = done end)
        return entry
    end
    if entry and entry.expires > os.time() then return entry end

    local started = os.time()
    entry = { waiters = {} }
    scoped[scope] = entry
    local ok, id = pcall(upload, source, cfg, url, headers, fields)
    entry.id = ok and id or nil
    -- Keep inline images inline after a failed upload to preserve the prompt prefix.
    entry.expires = entry.id and started + TTL or math.huge
    local waiters = entry.waiters
    entry.waiters = nil
    for _, done in ipairs(waiters) do done() end
    return entry
end

local function rewrite_images(blocks, visit)
    if type(blocks) ~= 'table' then return blocks end
    local out = blocks
    for i, block in ipairs(blocks) do
        local replacement = block
        if not visit and block.type == 'image' then
            replacement = {type='text', text='[Image unavailable: this model rejected image input. Do not infer its contents.]'}
        elseif block.type == 'image' and type(block.source) == 'table' and block.source.type == 'base64' then
            local source = visit(block.source)
            if source then
                replacement = {}; for k, v in pairs(block) do replacement[k] = v end
                replacement.source = source
            end
        elseif block.type == 'tool_result' or (not visit and block.role == 'user') then
            local content = rewrite_images(block.content, visit)
            if content ~= block.content then
                replacement = {}; for k, v in pairs(block) do replacement[k] = v end
                replacement.content = content
            end
        end
        if replacement ~= block then
            if out == blocks then out = table.move(blocks, 1, #blocks, 1, {}) end
            out[i] = replacement
        end
    end
    return out
end

function M.vision_rejected(err)
    if type(err) ~= 'string' then return false end
    local status = err:match('^HTTP (%d+)')
    if status and status ~= '400' and status ~= '422' then return false end
    local msg = err:lower():gsub('[_%-]', ' '):gsub("doesn't", 'does not'):gsub('%s+', ' ')
    if msg:find('image format') or msg:find('image type') or msg:find('image size')
        or msg:find('image resolution') or msg:find('image dimensions') or msg:find('image generation')
        or msg:find('mime') or msg:find('图片格式') or msg:find('图片大小') then return false end
    for _, phrase in ipairs({
        'does not support image', 'does not support vision', 'does not support multimodal',
        'image input is not supported', 'image inputs are not supported', 'images are not supported',
        'image input not supported', 'image input is unsupported', 'vision is not supported',
        'does not accept images', 'does not accept image input', 'text only model',
        'image url is only supported by certain models', 'only supports text input',
        '模型不支持图片', '模型不支持图像', '模型不支持视觉', '模型不支持多模态',
    }) do
        if msg:find(phrase, 1, true) then return true end
    end
    return false
end

-- No upload visitor: replace images only in the outbound copy.
function M.text_only(messages)
    return rewrite_images(messages)
end

function M.stream(kind, codec, cfg, params, cb)
    local url, headers, fields = upload_target(kind, cfg, codec)
    if not url then return common.stream_message(codec, cfg, params, cb) end

    local run = coroutine.wrap(function()
        local scope = url .. '\0' .. json.sha256(cfg.api_key)
        local messages, referenced = nil, {}
        for i, message in ipairs(params.messages or {}) do
            if message.role == 'user' then
                local content = rewrite_images(message.content, function(source)
                    local entry = file_for(source, scope, cfg, url, headers, fields)
                    if not entry.id then return end
                    referenced[entry] = entry.id
                    return { type = 'file', file_id = entry.id }
                end)
                if content ~= message.content then
                    messages = messages or table.move(params.messages, 1, #params.messages, 1, {})
                    local replacement = {}; for k, v in pairs(message) do replacement[k] = v end
                    replacement.content = content
                    messages[i] = replacement
                end
            end
        end
        if not messages then return common.stream_message(codec, cfg, params, cb) end

        local request = {}; for k, v in pairs(params) do request[k] = v end
        request.messages = messages
        request.image_files = true
        local request_cb = setmetatable({ on_error = function(message)
            local lower = message:lower()
            if (lower:match('^http 400:') or lower:match('^http 404:'))
                and (lower:find('file_id', 1, true) or lower:match('%f[%a]file%f[%A]')) then
                for entry, id in pairs(referenced) do
                    if entry.id == id then entry.id, entry.expires = nil, math.huge end
                end
                return common.stream_message(codec, cfg, params, cb)
            end
            if cb and cb.on_error then cb.on_error(message) end
        end }, { __index = cb })
        return common.stream_message(codec, cfg, request, request_cb)
    end)
    return run()
end

return M
