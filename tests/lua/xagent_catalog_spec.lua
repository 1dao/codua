package.path = 'scripts/?.lua;' .. package.path
local spec = dofile('tests/lua/spec_helper.lua')
local x = require('xutils')
local fs = dofile('scripts/core/share/xfs.lua')
local preferences = require('xagent.context.preferences')
local catalog = require('xagent.context.catalog')
local memory = require('xagent.context.memory')
local dir = assert(x.temp_file(x.cwd()))
assert(os.remove(dir))
local original = preferences.path
preferences.path = function(cwd, scope)
    return original(scope == 'global' and dir or cwd, 'project')
end
local file = dir .. '/.xagent/memory/catalog.json'
local config = dir .. '/lib/.git/config'
local modules = dir .. '/.gitmodules'
spec.describe('Cross-project catalogue', function()
    spec.it('matches submodules across workspaces and skips stale origins', function()
        assert(x.mkdir_p(dir .. '/lib/.git'))
        assert(fs.write_file(modules, '[submodule "lib"]\n path = lib\n'))
        assert(fs.write_file(config, '[remote "origin"]\n url = https://user:secret@example.org/team/widget.git?token=private\n'))
        assert(catalog.register(dir))
        local raw = assert(fs.read_file(file))
        spec.nil_value(raw:find('secret'))
        spec.nil_value(raw:find('private'))
        spec.contains(memory.prepare('BASE',dir .. '/other','使用 https://example.org/team/widget.git'), '/lib')
        spec.contains(catalog.search('找一下widget', 1024), 'example.org/team/widget')
        spec.nil_value(catalog.search('unrelated', 1024))
        assert(os.remove(config))
        spec.nil_value(catalog.search('widget', 1024))
    end)
    spec.it('updates, retrieves and forgets a keyed reference', function()
        local write = require('xagent.tools.memory_write')
        local input = {type='reference', scope='global', key='widget.build', name='widget', content='old'}
        assert(not write.call(input, {}).is_error)
        input.content = 'new build steps'
        assert(not write.call(input, {}).is_error)
        local result = require('xagent.tools.memory_search').call({query='widget'}, {cwd=dir .. '/other'})
        spec.contains(result.content, input.content)
        spec.contains(require('xagent.tools.memory_read').call({key=input.key}).content, input.content)
        spec.nil_value(result.content:find('old'))
        assert(not require('xagent.tools.memory_forget').call({key=input.key}).is_error)
        spec.nil_value(catalog.search('widget', 1024))
    end)
    spec.it('preserves a malformed catalog', function()
        assert(fs.write_file(file, '{broken'))
        spec.nil_value(catalog.update('a','b','c'))
        spec.equal(fs.read_file(file), '{broken')
    end)
end)
preferences.path = original
for _, p in ipairs({config,modules,file,dir .. '/lib/.git',dir .. '/lib',dir .. '/.xagent/memory',dir .. '/.xagent',dir}) do
    if not os.remove(p) and package.config:sub(1,1) == '\\' then
        os.execute('rmdir "' .. p:gsub('/', '\\') .. '" 2>nul')
    end
end
return {__init=function()
    if spec.finish() > 0 then os.exit(1) end
    xthread.stop(0)
end}
