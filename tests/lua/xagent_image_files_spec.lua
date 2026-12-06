package.path = 'scripts/?.lua;' .. package.path
local spec = dofile('tests/lua/spec_helper.lua')
local json = require('xutils')
local responses = require('xagent.llm.responses')
local anthropic = require('xagent.llm.anthropic')

local function fixture()
    local uploads, requests = {}, {}
    local transport = { request = function(opts, done)
        uploads[#uploads + 1] = { opts = opts, done = done }
    end }
    local common = { stream_message = function(codec, cfg, params, cb)
        local req = codec.build_request(cfg, params)
        requests[#requests + 1] = { body = json.json_unpack(req.body), headers = req.headers, cb = cb }
    end }
    local env = setmetatable({
        dofile = function(path)
            if path == 'scripts/core/share/xhttp_client.lua' then return transport end
            return dofile(path)
        end,
        require = function(name)
            if name == 'xagent.llm.common' then return common end
            return require(name)
        end,
    }, { __index = _G })
    local images = assert(loadfile('scripts/xagent/llm/image_files.lua', 't', env))()
    local bytes = 'PNG\0\255\r\n'
    local image = { type = 'image', source = {
        type = 'base64', media_type = 'image/png', data = json.base64_encode(bytes),
    } }
    return images, uploads, requests, { messages = {{ role = 'user', content = { image } }} }, bytes
end

local function complete(upload, id)
    upload.done(nil, { status = 200, body = json.json_pack({ id = id }) })
end

spec.describe('Provider image uploads', function()
    spec.it('uploads binary data once and shares the ID across concurrent and later Responses requests', function()
        local images, uploads, requests, params, bytes = fixture()
        local cfg = { api_key = 'fake-key', proxy = 'socks5://example.test:1080' }
        images.stream('responses', responses, cfg, params)
        images.stream('responses', responses, cfg, params)
        spec.equal(#uploads, 1)
        spec.equal(#requests, 0)
        local opts = uploads[1].opts
        spec.equal(opts.url, 'https://api.openai.com/v1/files')
        spec.equal(opts.proxy, cfg.proxy)
        spec.equal(opts.headers.Authorization, 'Bearer fake-key')
        spec.contains(opts.body, 'name="purpose"\r\n\r\nvision')
        spec.contains(opts.body, 'Content-Type: image/png\r\n\r\n' .. bytes)
        complete(uploads[1], 'file-openai')
        params.messages[2] = { role = 'user', content = 'Read the earlier image again' }
        images.stream('responses', responses, cfg, params)
        spec.equal(#uploads, 1)
        spec.equal(#requests, 3)
        for _, req in ipairs(requests) do
            local part = req.body.input[1].content[1]
            spec.equal(part.file_id, 'file-openai')
            spec.nil_value(part.image_url)
        end
        spec.equal(params.messages[1].content[1].source.type, 'base64')

        images.stream('responses', responses, { api_key = 'other-key' }, params)
        spec.equal(#uploads, 2)
        complete(uploads[2], 'file-other')
        spec.equal(requests[4].body.input[1].content[1].file_id, 'file-other')
    end)

    spec.it('uses Claude file sources including tool output and falls back if a file disappears', function()
        local images, uploads, requests, params = fixture()
        local content = params.messages[1].content
        params.messages[1].content = {{ type = 'tool_result', tool_use_id = 'tool', content = content }}
        local cfg = { api_key = 'fake-key' }
        images.stream('anthropic', anthropic, cfg, params)
        spec.equal(uploads[1].opts.url, 'https://api.anthropic.com/v1/files')
        spec.equal(uploads[1].opts.headers['x-api-key'], 'fake-key')
        spec.contains(uploads[1].opts.body, 'name="expires_in_seconds"\r\n\r\n86400')
        complete(uploads[1], 'file_claude')
        local req = requests[1]
        local function source(request)
            return request.body.messages[1].content[1].content[1].source
        end
        spec.equal(req.headers['anthropic-beta'], 'files-api-2025-04-14')
        spec.equal(source(req).type, 'file')
        spec.equal(source(req).file_id, 'file_claude')
        req.cb.on_error('HTTP 404: file not found')
        spec.equal(source(requests[2]).type, 'base64')
        spec.nil_value(requests[2].headers['anthropic-beta'])
        images.stream('anthropic', anthropic, cfg, params)
        spec.equal(source(requests[3]).type, 'base64')
        spec.equal(#uploads, 1)
    end)

    spec.it('uses inline images after an upload failure and on gateways and subscription endpoints', function()
        local images, uploads, requests, params = fixture()
        local cfg = { api_key = 'fake-key' }
        images.stream('responses', responses, cfg, params)
        uploads[1].done('timeout')
        images.stream('responses', responses, cfg, params)
        images.stream('responses', responses, { api_key = 'fake-key', base_url = 'https://gateway.example' }, params)
        images.stream('responses', responses, { api_key = 'fake-key', auth_type = 'chatgpt' }, params)
        spec.equal(#uploads, 1)
        spec.equal(#requests, 4)
        for _, req in ipairs(requests) do
            spec.contains(req.body.input[1].content[1].image_url, 'data:image/png;base64,')
        end
    end)
end)

os.exit(spec.finish() == 0 and 0 or 1)
