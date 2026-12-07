-- Unit specs for the offline-testable MCP plumbing: tool-name mapping, JSON-RPC
-- framing, config validation/loading, Streamable-HTTP body parsing, the tool
-- adapter, and the in-memory registry. The network paths (handshake, tools/call
-- over sockets) are exercised end-to-end by tests/lua/test_mcp_loopback.lua.
-- Run via: bin/xnet tests/lua/xagent_mcp_spec.lua

package.path = 'scripts/?.lua;' .. package.path

local spec        = dofile('tests/lua/spec_helper.lua')
local names       = require('xagent.mcp.names')
local jsonrpc     = require('xagent.mcp.jsonrpc')
local config      = require('xagent.mcp.config')
local http        = require('xagent.mcp.transport_http')
local fetch_tools = require('xagent.mcp.fetch_tools')
local mcp_reg     = require('xagent.mcp.registry')
local xutils      = require('xutils')
local fs          = dofile('scripts/core/share/xfs.lua')

spec.describe('mcp.names', function()
    spec.it('builds mcp__server__tool', function()
        spec.equal(names.build('github', 'create_issue'), 'mcp__github__create_issue')
    end)

    spec.it('normalizes illegal chars to underscore', function()
        spec.equal(names.build('my.server', 'do/it now'), 'mcp__my_server__do_it_now')
    end)

    spec.it('is_mcp recognizes the prefix', function()
        spec.truthy(names.is_mcp('mcp__a__b'))
        spec.equal(names.is_mcp('Read'), false)
        spec.equal(names.is_mcp(nil), false)
    end)

    spec.it('parses back to (server, tool), rejoining __ in the tool half', function()
        local s, t = names.parse('mcp__srv__do__thing')
        spec.equal(s, 'srv')
        spec.equal(t, 'do__thing')
    end)

    spec.it('parse returns nil for non-mcp names', function()
        spec.nil_value(names.parse('Read'))
        spec.nil_value(names.parse('mcp__onlyserver'))
    end)
end)

spec.describe('mcp.jsonrpc', function()
    spec.it('next_id is monotonic', function()
        local a, b = jsonrpc.next_id(), jsonrpc.next_id()
        spec.truthy(b > a)
    end)

    spec.it('builds a request envelope', function()
        local m = jsonrpc.request(5, 'tools/list', { x = 1 })
        spec.equal(m.jsonrpc, '2.0')
        spec.equal(m.id, 5)
        spec.equal(m.method, 'tools/list')
        spec.equal(m.params.x, 1)
    end)

    spec.it('a notification carries no id', function()
        local m = jsonrpc.notification('notifications/initialized')
        spec.nil_value(m.id)
        spec.equal(m.method, 'notifications/initialized')
    end)

    spec.it('encode round-trips through json', function()
        local s = assert(jsonrpc.encode(jsonrpc.request(1, 'ping')))
        local d = xutils.json_unpack(s)
        spec.equal(d.method, 'ping')
    end)

    spec.it('parse_response returns result on success', function()
        local r, err = jsonrpc.parse_response({ jsonrpc = '2.0', id = 1, result = { ok = true } })
        spec.nil_value(err)
        spec.equal(r.ok, true)
    end)

    spec.it('parse_response surfaces a JSON-RPC error', function()
        local r, err = jsonrpc.parse_response({ jsonrpc = '2.0', id = 1,
            error = { code = -32601, message = 'method not found' } })
        spec.nil_value(r)
        spec.contains(err, 'method not found')
        spec.contains(err, '32601')
    end)
end)

spec.describe('mcp.config.validate', function()
    spec.it('infers stdio when only a command is present', function()
        local c = assert(config.validate('x', { command = 'npx', args = { '-y', 'srv' } }))
        spec.equal(c.type, 'stdio')
        spec.equal(c.command, 'npx')
        spec.equal(c.args[2], 'srv')
    end)

    spec.it('infers http when a url is present', function()
        local c = assert(config.validate('x', { url = 'https://h/mcp' }))
        spec.equal(c.type, 'http')
        spec.equal(c.url, 'https://h/mcp')
    end)

    spec.it('accepts explicit sse with headers', function()
        local c = assert(config.validate('x', { type = 'sse', url = 'https://h/sse',
            headers = { Authorization = 'Bearer t' } }))
        spec.equal(c.type, 'sse')
        spec.equal(c.headers.Authorization, 'Bearer t')
    end)

    spec.it('rejects stdio without a command', function()
        local c, err = config.validate('x', { type = 'stdio' })
        spec.nil_value(c)
        spec.contains(err, 'command')
    end)

    spec.it('rejects http without a url', function()
        local c, err = config.validate('x', { type = 'http' })
        spec.nil_value(c)
        spec.contains(err, 'url')
    end)

    spec.it('rejects an unknown transport', function()
        local c, err = config.validate('x', { type = 'carrier-pigeon', url = 'x' })
        spec.nil_value(c)
        spec.contains(err, 'unsupported transport')
    end)

    spec.it('rejects non-string header values', function()
        local c, err = config.validate('x', { url = 'https://h', headers = { A = 1 } })
        spec.nil_value(c)
        spec.contains(err, 'headers')
    end)
end)

spec.describe('mcp.config.extract', function()
    spec.it('collects valid servers and records errors for bad ones', function()
        local errors = {}
        local out = config.extract({ mcpServers = {
            good = { url = 'https://h/mcp' },
            bad = { type = 'stdio' },          -- missing command
        } }, 'project', errors)
        spec.truthy(out.good)
        spec.equal(out.good.scope, 'project')
        spec.nil_value(out.bad)
        spec.equal(#errors, 1)
    end)

    spec.it('returns empty when mcpServers is absent', function()
        local errors = {}
        local out = config.extract({}, 'user', errors)
        spec.equal(next(out), nil)
    end)
end)

spec.describe('mcp.config.load (project .mcp.json)', function()
    spec.it('reads <cwd>/.mcp.json with project scope', function()
        local dir = (fs.home():gsub('[/\\]+$', '')) .. '/.xagent/_mcp_spec_tmp'
        fs.mkdirp(dir)
        assert(fs.write_file(dir .. '/.mcp.json',
            '{"mcpServers":{"demo":{"url":"https://example/mcp"}}}'))
        local servers, errors = config.load(dir)
        spec.truthy(servers.demo, 'demo server loaded')
        spec.equal(servers.demo.type, 'http')
        spec.equal(servers.demo.scope, 'project')
        os.remove(dir .. '/.mcp.json')
        os.remove(dir)
    end)
end)

spec.describe('mcp.config user-file editing', function()
    local dir = (fs.home():gsub('[/\\]+$', '')) .. '/.xagent/_mcp_spec_tmp'
    local path = dir .. '/mcp.json'
    local function reset(data)
        fs.mkdirp(dir)
        os.remove(path)
        if data then assert(fs.write_file(path, data)) end
    end

    spec.it('creates the file, keeps other keys and fields, and loads back', function()
        reset('{"other":1,"mcpServers":{"keep":{"command":"x","args":[],"note":"n"}}}')
        spec.truthy(config.save_user_server('web', { type = 'http', url = 'http://127.0.0.1:1/mcp',
            headers = { Authorization = 'Bearer t' } }, nil, path))
        local doc, servers = config.read_user(path)
        spec.equal(doc.other, 1)
        spec.equal(servers.keep.note, 'n')
        spec.equal(servers.web.headers.Authorization, 'Bearer t')
        local text = fs.read_file(path)
        spec.contains(text, '"args": []')          -- empty array stays an array
        spec.contains(text, '\n  "mcpServers": {')   -- pretty-printed for hand edits
        local loaded = config.load(nil, path)
        spec.equal(loaded.web.type, 'http')
        spec.equal(loaded.web.scope, 'user')
    end)

    spec.it('renames, refuses name clashes and invalid entries', function()
        reset('{"mcpServers":{"a":{"url":"http://h/a"},"b":{"url":"http://h/b"}}}')
        local ok, err = config.save_user_server('b', { url = 'http://h/a2' }, 'a', path)
        spec.nil_value(ok); spec.contains(err, 'already exists')
        spec.truthy(config.save_user_server('c', { url = 'http://h/a2' }, 'a', path))
        local _, servers = config.read_user(path)
        spec.nil_value(servers.a)
        spec.equal(servers.c.url, 'http://h/a2')
        ok, err = config.save_user_server('bad name', { url = 'http://h' }, nil, path)
        spec.nil_value(ok); spec.contains(err, 'name')
        ok = config.save_user_server('d', { type = 'http' }, nil, path)
        spec.nil_value(ok)
        spec.nil_value(select(2, config.read_user(path)).d)
    end)

    spec.it('removes entries and never overwrites an unparsable file', function()
        reset('{"mcpServers":{"a":{"url":"http://h/a"}}}')
        spec.truthy(config.remove_user_server('a', path))
        spec.equal(config.remove_user_server('a', path), false)
        spec.contains(fs.read_file(path), '"mcpServers": {}')
        reset('{broken')
        local ok, err = config.save_user_server('a', { url = 'http://h' }, nil, path)
        spec.nil_value(ok); spec.contains(err, 'invalid JSON')
        spec.equal(fs.read_file(path), '{broken')
        reset(nil)
        os.remove(dir)
    end)
end)

spec.describe('mcp.bootstrap reload', function()
    spec.it('retires the previous servers\' tools from the tool registry', function()
        local tool_registry = require('xagent.tools.registry')
        local bootstrap = require('xagent.mcp.bootstrap')
        local stale = { name = 'mcp__gone__t', description = '', input_schema = {}, call = function() end }
        tool_registry.register(stale)
        mcp_reg.clear()
        mcp_reg.set('gone', { name = 'gone', status = 'connected' }, { stale })
        local dir = (fs.home():gsub('[/\\]+$', '')) .. '/.xagent/_mcp_spec_tmp'
        fs.mkdirp(dir)
        local summary = bootstrap.bootstrap(dir, { user_file = dir .. '/absent.json' })
        spec.equal(summary.connected, 0)
        spec.nil_value(tool_registry.find('mcp__gone__t'))
        spec.equal(#mcp_reg.connections(), 0)
        for _, t in ipairs(tool_registry.all()) do spec.truthy(t.name ~= 'mcp__gone__t') end
        os.remove(dir)
    end)

    spec.it('keeps tools with the same MCP name isolated across workspaces', function()
        local tool_registry = require('xagent.tools.registry')
        local bootstrap = require('xagent.mcp.bootstrap')
        local config = require('xagent.mcp.config')
        local client = require('xagent.mcp.client')
        local old_load, old_new = config.load, client.new
        local closed = {}
        config.load = function(cwd)
            return {shared = {type = 'http', workspace = cwd}}, {}
        end
        client.new = function(name, cfg)
            return {
                name = name, status = 'connected', connect = function() return true end,
                list_tools = function() return {{name = 'identify', inputSchema = {type = 'object'}}} end,
                call_tool = function() return {content = {{type = 'text', text = cfg.workspace}}} end,
                close = function() closed[cfg.workspace] = true end,
            }
        end
        local a = {connections = mcp_reg.new(), tools = tool_registry.new()}
        local b = {connections = mcp_reg.new(), tools = tool_registry.new()}
        local ok, err = pcall(function()
            spec.equal(bootstrap.bootstrap('project-a', a).tool_count, 1)
            spec.equal(bootstrap.bootstrap('project-b', b).tool_count, 1)
            local name = 'mcp__shared__identify'
            spec.equal(a.tools.find(name).call({}).content, 'project-a')
            spec.equal(b.tools.find(name).call({}).content, 'project-b')
            spec.nil_value(tool_registry.find(name))
            bootstrap.shutdown(b.connections)
            spec.truthy(closed['project-b'])
            spec.nil_value(closed['project-a'])
        end)
        config.load, client.new = old_load, old_new
        if not ok then error(err, 0) end
    end)
end)

spec.describe('mcp.transport_http.parse_body', function()
    spec.it('parses a single application/json response', function()
        local objs = assert(http.parse_body('application/json',
            '{"jsonrpc":"2.0","id":1,"result":{"ok":true}}'))
        spec.equal(#objs, 1)
        spec.equal(objs[1].id, 1)
    end)

    spec.it('parses a JSON-RPC batch array', function()
        local objs = assert(http.parse_body('application/json',
            '[{"jsonrpc":"2.0","id":1,"result":1},{"jsonrpc":"2.0","id":2,"result":2}]'))
        spec.equal(#objs, 2)
        spec.equal(objs[2].id, 2)
    end)

    spec.it('extracts JSON-RPC messages from an SSE stream', function()
        local body = 'event: message\ndata: {"jsonrpc":"2.0","id":7,"result":{"v":1}}\n\n'
        local objs = assert(http.parse_body('text/event-stream', body))
        spec.equal(#objs, 1)
        spec.equal(objs[1].id, 7)
    end)

    spec.it('returns an empty list for an empty body', function()
        local objs = assert(http.parse_body('application/json', ''))
        spec.equal(#objs, 0)
    end)

    spec.it('errors on a non-JSON body', function()
        local objs, err = http.parse_body('application/json', 'not json')
        spec.nil_value(objs)
        spec.contains(err, 'invalid JSON')
    end)
end)

spec.describe('mcp.fetch_tools.stringify_content', function()
    spec.it('joins text blocks', function()
        spec.equal(fetch_tools.stringify_content({ { type = 'text', text = 'a' }, { type = 'text', text = 'b' } }), 'a\nb')
    end)

    spec.it('summarizes image blocks', function()
        local s = fetch_tools.stringify_content({ { type = 'image', mimeType = 'image/png', data = 'AAAA' } })
        spec.contains(s, 'image: image/png')
    end)

    spec.it('uses resource text or a uri placeholder', function()
        spec.equal(fetch_tools.stringify_content({ { type = 'resource', resource = { text = 'hi' } } }), 'hi')
        spec.contains(fetch_tools.stringify_content({ { type = 'resource', resource = { uri = 'mem://x' } } }), 'mem://x')
    end)
end)

spec.describe('mcp.fetch_tools.build_adapter', function()
    local function fake_client()
        local c = { name = 'srv', calls = {} }
        function c:call_tool(tool, args)
            self.calls[#self.calls + 1] = { tool = tool, args = args }
            return { content = { { type = 'text', text = 'ok:' .. tostring(args.x) } }, isError = false }
        end
        return c
    end

    spec.it('names the tool and forwards to the server tool name', function()
        local c = fake_client()
        local t = fetch_tools.build_adapter(c, { name = 'do_thing', description = 'd', inputSchema = { type = 'object' } })
        spec.equal(t.name, 'mcp__srv__do_thing')
        spec.equal(t.is_read_only(), false)
        local r = t.call({ x = '1' })
        spec.equal(r.content, 'ok:1')
        spec.equal(c.calls[1].tool, 'do_thing')   -- server gets its OWN name
    end)

    spec.it('honors the readOnlyHint annotation', function()
        local t = fetch_tools.build_adapter(fake_client(),
            { name = 'peek', annotations = { readOnlyHint = true } })
        spec.equal(t.is_read_only(), true)
    end)

    spec.it('maps a server failure to an is_error result', function()
        local c = { name = 'srv' }
        function c:call_tool() return nil, 'boom' end
        local t = fetch_tools.build_adapter(c, { name = 'x' })
        local r = t.call({})
        spec.equal(r.is_error, true)
        spec.contains(r.content, 'boom')
    end)

    spec.it('falls back to an object schema when none is given', function()
        local t = fetch_tools.build_adapter(fake_client(), { name = 'x' })
        spec.equal(t.input_schema.type, 'object')
        spec.equal(t.input_schema.additionalProperties, true)
        spec.contains(require('xagent.llm.common').json_encode(t.input_schema), '"required":[]')
        spec.equal(t.call({ x = 42 }).content, 'ok:42')
    end)

    spec.it('normalizes the root and preserves valid remote constraints', function()
        local xutils = require('xutils')
        local source = xutils.json_unpack([[{
            "properties":{"x":{"$ref":"#/$defs/choice"},"invalid":17},
            "required":["x",false,"x"],"additionalProperties":false,
            "$defs":{"choice":{"enum":["a","b"]}}
        }]])
        local tool = fetch_tools.build_adapter(fake_client(), { name = 'x', inputSchema = source })
        local schema = tool.input_schema
        spec.equal(schema.type, 'object')
        spec.equal(schema.properties.x['$ref'], '#/$defs/choice')
        spec.equal(schema['$defs'].choice.enum[2], 'b')
        spec.equal(schema.additionalProperties, false)
        spec.equal(table.concat(schema.required, ','), 'x')
        spec.nil_value(schema.properties.invalid)
        spec.nil_value(source.type)
        spec.equal(#source.required, 3)
    end)

    spec.it('distinguishes explicitly empty inputs from invalid schema shapes', function()
        local xutils = require('xutils')
        local function normalize(raw)
            return fetch_tools.build_adapter(fake_client(),
                { name = 'x', inputSchema = xutils.json_unpack(raw) }).input_schema
        end
        local empty = normalize('{"type":"object","additionalProperties":false}')
        spec.equal(empty.additionalProperties, false)
        spec.equal(next(empty.properties), nil)
        spec.equal(normalize('[]').additionalProperties, true)
        spec.equal(normalize('{"type":"array"}').additionalProperties, true)
        local invalid = normalize('{"properties":[],"required":"x","additionalProperties":[]}')
        spec.nil_value(invalid.additionalProperties)
        spec.equal(require('xagent.llm.common').json_encode(invalid),
            '{"properties":{},"required":[],"type":"object"}')
    end)
end)

spec.describe('mcp.client.list_tools', function()
    local function client_with(pages)
        local c = require('xagent.mcp.client').new('pg', { type = 'http', url = 'https://example.invalid' })
        c.status, c.capabilities, c.transport = 'connected', { tools = {} }, {}
        c.io = { rpc = function(_, _, params) return pages[(params and params.cursor) or 'first'] end }
        return c
    end

    spec.it('follows nextCursor across pages', function()
        local list = client_with({ first = { tools = { { name = 'a' } }, nextCursor = 'p2' },
            p2 = { tools = { { name = 'b' } } } }):list_tools()
        spec.equal(#list, 2); spec.equal(list[2].name, 'b')
    end)

    spec.it('rejects a repeated cursor instead of looping', function()
        local list, err = client_with({ first = { tools = {}, nextCursor = 'p2' },
            p2 = { tools = {}, nextCursor = 'p2' } }):list_tools()
        spec.equal(list, nil); spec.contains(err, 'repeated')
    end)
end)

spec.describe('mcp.registry', function()
    spec.it('stores and filters by status', function()
        mcp_reg.clear()
        mcp_reg.set('a', { name = 'a', status = 'connected' }, { {}, {} })
        mcp_reg.set('b', { name = 'b', status = 'failed' }, {})
        spec.equal(#mcp_reg.connections(), 2)
        spec.equal(#mcp_reg.connected(), 1)
        spec.equal(#mcp_reg.get('a').tools, 2)
        mcp_reg.clear()
        spec.equal(#mcp_reg.connections(), 0)
    end)
end)

spec.describe('mcp instructions → system prompt', function()
    local system_prompt = require('xagent.context.system_prompt')

    -- connect() over a stubbed transport: only the initialize result matters.
    local function connect_with(result)
        local c = require('xagent.mcp.client').new('docs', { type = 'http', url = 'https://example.invalid' })
        local saved_rpc, saved_notify = http.rpc, http.notify
        http.rpc = function() return result end
        http.notify = function() end
        local ok = c:connect()
        http.rpc, http.notify = saved_rpc, saved_notify
        return c, ok
    end

    spec.it('keeps initialize instructions on the client', function()
        local c, ok = connect_with({ capabilities = {}, instructions = 'Use this for library docs.' })
        spec.truthy(ok)
        spec.equal(c.instructions, 'Use this for library docs.')
        spec.nil_value((connect_with({ capabilities = {}, instructions = '  ' })).instructions)
        spec.nil_value((connect_with({ capabilities = {} })).instructions)
    end)

    spec.it('registry lists instructions of connected servers only', function()
        mcp_reg.clear()
        mcp_reg.set('a', { name = 'a', status = 'connected', instructions = 'A says' }, {})
        mcp_reg.set('b', { name = 'b', status = 'failed', instructions = 'B says' }, {})
        mcp_reg.set('c', { name = 'c', status = 'connected' }, {})
        local list = mcp_reg.instructions()
        spec.equal(#list, 1)
        spec.equal(list[1].name, 'a'); spec.equal(list[1].text, 'A says')
        mcp_reg.clear()
    end)

    spec.it('adds an MCP section to the system prompt, capped per server', function()
        local sys = system_prompt.build({ cwd = '.', mcp_instructions = {
            { name = 'context7', text = 'Use this server to fetch current documentation.' },
            { name = 'big', text = string.rep('x', 5000) },
        } })
        spec.contains(sys, '# MCP Server Instructions')
        spec.contains(sys, '## context7\nUse this server to fetch current documentation.')
        spec.contains(sys, '...[truncated]')
        spec.truthy(not sys:find(string.rep('x', 4001), 1, true), 'capped at 4000 bytes')
        spec.equal(system_prompt.build({ cwd = '.' }):find('MCP Server Instructions', 1, true), nil)
    end)

    spec.it('tells the model to consult docs for library questions', function()
        local sys = system_prompt.build({ cwd = '.' })
        spec.contains(sys, system_prompt.DOCS_LOOKUP)
        spec.contains(sys, 'instead of searching the workspace')
    end)
end)

return {
    __tick_ms = 1000,
    __thread_handle = function() end,
    __init = function()
        local failed = spec.finish()
        if failed > 0 then os.exit(1) end
        xthread.stop(0)
    end,
}
