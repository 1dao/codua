package.path = 'scripts/?.lua;' .. package.path
local spec = dofile('tests/lua/spec_helper.lua')
local session = require('xagent.session.session')
local fetch = require('xagent.tools.web_fetch')

local function run(state, messages, response)
    local requests, events = {}, {}
    local provider = {stream_message = function(_, params, cb)
        requests[#requests + 1] = params
        local err = response and response(#requests, cb)
        if err then cb.on_error(err) else
            cb.on_done({message={role='assistant', content={{type='text', text='ok'}}},
                stop_reason='end_turn', usage={}})
        end
    end}
    local env = setmetatable({require=function(name)
        if name == 'xagent.llm.provider' then return provider end
        return require(name)
    end}, {__index=_G})
    local loop = assert(loadfile('scripts/xagent/core/loop.lua', 't', env))()
    local result = coroutine.wrap(function()
        return loop.run({session=state, cfg={}, messages=messages, tools={fetch},
            on_event=function(ev) events[ev.type] = true end})
    end)()
    return result.stop_reason, requests, events
end

local function picture()
    return {{role='user', content={{type='text', text='read'}, {type='image',
        source={type='base64', media_type='image/png', data='fixture'}}}}}
end

spec.describe('model vision support', function()
    local rejection = 'HTTP 400: This model does not support image inputs'
    spec.it('tries vision first, retries text once and restores images on switching', function()
        local cfg, history = {model='a'}, picture()
        local state = session.new({cfg=cfg})
        local reason, calls, events = run(state, history, function(n) if n == 1 then return rejection end end)
        spec.equal(reason, 'end_turn')
        spec.equal(#calls, 2)
        spec.truthy(events.vision_rejected)
        spec.equal(calls[1].messages[1].content[2].type, 'image')
        spec.equal(calls[2].messages[1].content[2].type, 'text')
        spec.equal(calls[1].tools, calls[2].tools)
        spec.truthy(fetch.input_schema.properties.view_image)
        state:set_model(cfg)
        spec.truthy(state.vision_disabled)
        spec.truthy(not session.new({cfg=cfg}).vision_disabled)
        local _, next_calls = run(state, picture())
        spec.equal(next_calls[1].messages[1].content[2].type, 'text')
        state:set_model({model='b'})
        state:set_model(cfg)
        local _, restored = run(state, history)
        spec.equal(restored[1].messages[1].content[2].type, 'image')
    end)
    spec.it('blocks image downloads without changing the tool definition', function()
        local called = false
        local ctx = {tool_registry = {find = function()
            return {call = function() called = true end}
        end}}
        local blocks = {{type='tool_use', name='WebFetch', id='i', input={view_image=true}}}
        local results = require('xagent.core.tools_run').run(blocks, ctx, nil, nil, nil, true)
        spec.truthy(results[1].is_error)
        spec.truthy(not called)
    end)
    spec.it('propagates a failed retry and never loops', function()
        local reason, calls = run({}, picture(), function() return rejection end)
        spec.equal(reason, 'error')
        spec.equal(#calls, 2)
    end)
    spec.it('ignores unrelated failures and errors on text-only requests', function()
        for _, err in ipairs({'HTTP 429: rate limit', 'timeout', 'HTTP 400: invalid image format',
            'HTTP 400: model does not support image size', 'HTTP 413: image too large'}) do
            local state = {}
            local reason, calls = run(state, picture(), function() return err end)
            spec.equal(reason, 'error')
            spec.equal(#calls, 1)
            spec.truthy(not state.vision_disabled)
        end
        local state = {}
        run(state, {{role='user',content='hello'}}, function() return rejection end)
        spec.truthy(not state.vision_disabled)
        run(state, picture(), function(_, cb) cb.on_text('partial'); return rejection end)
        spec.truthy(not state.vision_disabled)
    end)
end)

return {__init=function()
    local failed = spec.finish()
    if failed > 0 then os.exit(1) end
    xthread.stop(0)
end}
