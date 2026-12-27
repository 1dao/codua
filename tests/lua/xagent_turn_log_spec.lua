package.path = 'scripts/?.lua;' .. package.path
local spec = dofile('tests/lua/spec_helper.lua')
local lines = {}
local env = setmetatable({io = {open = function()
    return {
        write = function(_, line) lines[#lines + 1] = line; return true end,
        close = function() return true end,
    }
end}}, {__index = _G})
local log = assert(loadfile('scripts/xagent/core/turn_log.lua', 't', env))()
local provider = {stream_message = function(_, _, cb)
    cb.on_error('timeout secret-fixture')
end}
env.require = function(name)
    if name == 'xagent.core.turn_log' then return log end
    if name == 'xagent.llm.provider' then return provider end
    return require(name)
end
local loop = assert(loadfile('scripts/xagent/core/loop.lua', 't', env))()

spec.describe('turn log', function()
    spec.it('records cancellation before requesting a model', function()
        loop.run({messages = {}, should_stop = function() return true end})
        spec.equal(#lines, 1)
        spec.truthy(lines[1]:find('event=stop reason=cancelled'))
    end)
    spec.it('records timeout without exposing provider text', function()
        coroutine.wrap(function()
            loop.run({messages = {}, cfg = {}, session = {id = 'fixture'}})
        end)()
        spec.truthy(lines[#lines]:find('event=stop reason=error error=timeout'))
        spec.truthy(not table.concat(lines):find('secret', 1, true))
    end)
end)

return {__init = function()
    if spec.finish() > 0 then os.exit(1) end
    xthread.stop(0)
end}
