package.path = 'scripts/?.lua;' .. package.path
local spec = dofile('tests/lua/spec_helper.lua')
local roles = require('xagent.context.roles')
local sp = require('xagent.context.system_prompt')
local provider = require('xagent.llm.provider')
local dir = '_xa_roles_' .. tostring(os.time())
local generated = 'Translate faithfully.\nPreserve terminology.'
local sys = sp.build({cwd='.', project_md='keep-this-rule'})

spec.describe('role selection', function()
    spec.it('filters schemas and blocks unadvertised calls even with a custom registry', function()
        local context = require('xagent.context.role_context')
        local all = {{name='Read'}, {name='WebSearch'}, {name='WebFetch'}, {name='MemoryWrite'},
            {name='AskUserQuestion'}, {name='mcp__server__run'}}
        local general, allowed = context.tools({id='general'}, all)
        spec.equal(#general,4)
        spec.truthy(allowed.MemoryWrite and allowed.WebSearch and allowed.WebFetch and allowed.AskUserQuestion)
        local research, permitted = context.tools({id='analyst'}, all)
        spec.equal(#research,3)
        spec.nil_value(permitted.MemoryWrite)
        local writer, none = context.tools({id='writer'}, all)
        spec.equal(#writer,0)
        local results = require('xagent.core.tools_run').run({{type='tool_use',name='Read',id='x'}},
            {allowed_tools=none, tool_registry={find=function() error('unexpected lookup') end}})
        spec.truthy(results[1].is_error)
        spec.equal(context.tools({id='coding'},all),all)
        spec.equal(context.tools(nil,all),all)
    end)

    spec.it('merges interrupted turns after filtering without changing the saved history', function()
        local image = {type='image', source={type='base64', media_type='image/png', data='YWJj'}}
        local messages = {
            {role='user',content='first'},
            {role='assistant',content={{type='tool_use',name='Read',id='r',input={}}}},
            {role='user',content={{type='tool_result',tool_use_id='r',content='private-result'}}},
            {role='user',content='retry'},
            {role='assistant',content={{type='text',text='before'},{type='tool_use',id='s'}}},
            {role='user',content={{type='tool_result',tool_use_id='s'},{type='text',text='  '}}},
            {role='assistant',content='after'},
            {role='user',content={{type='text',text='caption'},image}},
            {role='assistant',content=''},
            {role='user',content='follow-up'},
        }
        local history = require('xagent.context.role_context').history(messages)
        local wire = require('xagent.llm.openai').convert_messages(history)
        spec.equal(#wire,3)
        spec.equal(wire[1].role,'user')
        spec.equal(wire[1].content,'first\n\nretry')
        spec.equal(wire[2].role,'assistant')
        spec.equal(wire[2].content,'before\n\nafter')
        spec.equal(wire[3].content[1].text,'caption')
        spec.equal(wire[3].content[2].type,'image_url')
        spec.equal(wire[3].content[3].text,'follow-up')
        spec.equal(messages[1].content,'first')
        spec.equal(messages[3].content[1].content,'private-result')
        spec.equal(messages[5].content[1].text,'before')
        spec.equal(#messages[8].content,2)
    end)

    spec.it('keeps translation requests free of workspace data and restores coding history', function()
        local session = require('xagent.session.session')
        local tools = {{name='Read',description='local read',input_schema={type='object'}}}
        local base = sp.build({cwd='private-dir', project_md='private-rule', learned_memory='private-memory',
            mcp_instructions={{name='example',text='private-mcp'}}})
        local s = session.new({cfg={},system=base,cwd=dir,tools=tools})
        s.messages = {
            {role='user',content={{type='text',text='previous question'},
                {type='text',text='<system-reminder>private-skill</system-reminder>'}}},
            {role='assistant',content={{type='tool_use',id='r',name='Read',input={}}}},
            {role='user',content={{type='tool_result',tool_use_id='r',content='private-result'}}},
            {role='assistant',content='previous answer'},
        }
        local original, directory = provider.stream_message, roles.directory
        roles.directory = function() return dir end
        local bodies = {}
        provider.stream_message = function(_,p,cb)
            bodies[#bodies+1] = require('xagent.llm.openai').build_request({
                model='test',base_url='https://example.invalid/v1'},p).body
            cb.on_done({message={role='assistant',content='answer'},stop_reason='end_turn',usage={}})
        end
        local ok, err = pcall(function()
            coroutine.wrap(function()
                s.active_role = {id='translator',prompt=generated}
                s:add_user('继续'):run()
                roles.command(s,'coding')
                s:add_user('review'):run()
            end)()
            spec.equal(#bodies,2)
            spec.nil_value(require('xutils').json_unpack(bodies[1]).tools)
            spec.contains(bodies[1],'Preserve terminology')
            spec.contains(bodies[1],'previous answer')
            spec.nil_value(bodies[1]:find('private-',1,true))
            spec.contains(bodies[2],'private-result')
            spec.contains(bodies[2],'private-rule')
            spec.contains(bodies[2],'private-mcp')
            spec.contains(bodies[2],'private-skill')
            spec.equal(require('xutils').json_unpack(bodies[2]).tools[1]['function'].name,'Read')
            spec.equal(#s.messages,8)
        end)
        provider.stream_message, roles.directory = original, directory
        assert(ok,err)
    end)

    spec.it('retries truncated role requests, accounts for each attempt and discards partial prompts', function()
        local original, directory = provider.stream_message, roles.directory
        local calls, cancelled, mode, attempts = {}, false, 'success', {}
        roles.directory = function() return dir end
        provider.stream_message = function(_, params, cb)
            local i = #calls + 1
            calls[i] = params.max_tokens
            local text, reason, count = 'partial', 'max_tokens', params.max_tokens
            if i == 2 then
                text, reason, count = 'translator', 'end_turn', 174
            elseif i == 4 and mode == 'success' then
                text, reason, count = generated, 'end_turn', 100
            elseif i == 3 and mode == 'cancel' then
                cancelled = true
            end
            attempts[i] = {output_tokens=count}
            cb.on_done({message={content=text}, stop_reason=reason, usage=attempts[i]})
        end
        local ok, err = pcall(function()
            for _, scenario in ipairs({'cancel', 'ceiling', 'success'}) do
                mode, calls, cancelled = scenario, {}, false
                local _, role, usage = coroutine.wrap(function()
                    return roles.prepare(sys, {}, '翻译一段文字', nil, function() return cancelled end)
                end)()
                spec.equal(attempts[2].output_tokens, 174)
                if mode == 'success' then
                    spec.equal(table.concat(calls, ','), '1024,2048,2048,4096')
                    spec.equal(role.prompt, generated)
                    spec.equal(usage.output_tokens, 1024 + 174 + 2048 + 100)
                else
                    spec.equal(role.id, 'general')
                    spec.equal(table.concat(calls, ','), mode == 'cancel' and '1024,2048,2048'
                        or '1024,2048,2048,4096,8192,16384,32000')
                    spec.nil_value(io.open(dir .. '/role_translator.json', 'r'))
                end
            end
        end)
        provider.stream_message, roles.directory = original, directory
        os.remove(dir .. '/role_translator.json')
        os.remove(dir)
        assert(ok, err)
    end)

    spec.it('asks for one coding ID across specialties and skips prompt generation', function()
        local calls = 0
        local query = 'Diagnose a flaky deployment on a new platform'
        local role = roles.select(query,nil,dir,function(instruction)
            calls = calls + 1
            spec.contains(instruction,query)
            spec.contains(instruction,'return exactly coding')
            spec.contains(instruction,'regardless of language, framework or specialty')
            return 'coding'
        end)
        spec.equal(calls,1)
        spec.equal(role.id,'coding')
        spec.equal(sp.for_role(sys,role),sys)
        spec.equal(roles.select('继续',role,dir).id,'coding')
        local session = {}
        roles.command(session,'coding')
        spec.equal(session.role_override,'coding')
    end)

    spec.it('switches the actual session request without changing the base or sending a classification', function()
        for _, name in ipairs({'gui','xui','main'}) do assert(loadfile('scripts/xagent/' .. name .. '.lua')) end
        local session = require('xagent.session.session')
        local s = session.new({cfg={},system=sys,cwd=dir,tools={}})
        local original, directory = provider.stream_message, roles.directory
        local sent = {}
        roles.directory = function() return dir end
        provider.stream_message = function(_, p, cb)
            sent[#sent+1] = p.system
            cb.on_done({message={role='assistant',content={{type='text',text='ok'}}},stop_reason='end_turn',usage={}})
        end
        local ok, err = pcall(function()
            coroutine.wrap(function()
                roles.command(s,'general')
                s:add_user('Lua 语言'):run()
                roles.command(s,'auto')
                s:add_user('Lua 代码'):run()
            end)()
            spec.equal(#sent,2)
            spec.contains(sent[1],'general assistant')
            spec.contains(sent[2],'CodeExplore')
            spec.equal(s.system,sys)
        end)
        provider.stream_message, roles.directory = original, directory
        assert(ok,err)
    end)
    spec.it('uses local roles and preserves the shared rules', function()
        local coding = roles.select('检查 Lua 代码',nil,dir)
        spec.equal(coding.id,'coding')
        spec.equal(sp.for_role(sys,coding),sys)
        local q, forced = roles.split('/role general Lua')
        spec.equal(q,'Lua')
        local general = roles.select(q,nil,dir,nil,nil,forced)
        local s = sp.for_role(sys,general)
        spec.nil_value(s:find('keep-this-rule',1,true))
        spec.nil_value(s:find('CodeExplore'))
        spec.contains(s,'verified')
        spec.equal(roles.select('继续',general,dir).id,'general')
    end)

    spec.it('delegates timeouts and cancellation to the provider for both role requests', function()
        local original, directory, timer = provider.stream_message, roles.directory, package.loaded.xtimer
        local pending, deadline, selected
        local function stop() return false end
        roles.directory = function() return dir end
        package.loaded.xtimer = {
            inited = function() return true end,
            add = function(ms, fn)
                deadline = {ms = ms, fire = fn}
                return {del = function() deadline = nil end}
            end,
        }
        provider.stream_message = function(_, params, cb)
            pending = {params = params, cb = cb}
        end
        local ok, err = pcall(function()
            coroutine.wrap(function()
                local _, role = roles.prepare(sys, {}, '离婚财产如何分', nil, stop)
                selected = role
            end)()
            for _, text in ipairs({'legal', 'Explain applicable laws and cite reliable sources.'}) do
                local request = assert(pending)
                pending = nil
                if deadline and deadline.ms <= 20000 then deadline.fire() end
                spec.nil_value(selected)
                spec.nil_value(deadline)
                spec.equal(request.params.should_stop, stop)
                request.cb.on_done({message = {content = text}})
            end
            spec.equal(selected.id, 'legal')
            spec.contains(selected.prompt, 'applicable laws')
        end)
        provider.stream_message, roles.directory, package.loaded.xtimer = original, directory, timer
        os.remove(dir .. '/role_legal.json')
        os.remove(dir)
        assert(ok, err)
    end)

    spec.it('creates once, reloads on disk and keeps the router isolated', function()
        local original, directory = provider.stream_message, roles.directory
        roles.directory = function() return dir end
        local calls, params = 0, {}
        provider.stream_message = function(_, p, cb)
            calls = calls + 1
            params[calls] = p
            cb.on_done({message={content={{type='text',text=calls == 1 and 'general' or generated}}},usage={input_tokens=21}})
        end
        local ok, err = pcall(function()
            coroutine.wrap(function()
                local s, role, usage = roles.prepare(sys, {}, '翻译一篇文章')
                spec.contains(s,'Preserve terminology.')
                spec.equal(role.id,'translator')
                spec.equal(usage.input_tokens,42)
                for _, p in ipairs(params) do
                    local req = require('xagent.llm.openai').build_request({
                        model='nvidia/nemotron-3.5-super-vl-120b-a12b', base_url='https://example.invalid/v1'
                    },p)
                    local wire = require('xutils').json_unpack(req.body)
                    spec.equal(#wire.messages,1)
                    spec.equal(wire.messages[1].role,'user')
                    spec.equal(wire.messages[1].content,p.messages[1].content)
                    spec.nil_value(wire.tools)
                    spec.nil_value(p.tools)
                    spec.nil_value(p.system)
                    spec.equal(#p.messages,1)
                    spec.equal(p.messages[1].role,'user')
                    spec.nil_value(p.messages[1].content:find('keep-this-rule',1,true))
                end
                spec.contains(params[1].messages[1].content,'翻译一篇文章')
                spec.contains(params[2].messages[1].content,'translator')
                spec.nil_value(params[2].messages[1].content:find('翻译一篇文章',1,true))
                local _, next_role = roles.prepare(sys, {}, '翻译另一篇')
                spec.equal(next_role.id,'translator')
                spec.equal(calls,2)
                spec.equal(roles.list().translator.prompt,generated)
                local n = 0
                local existing = roles.select('unknown task',nil,dir,function(instruction)
                    n = n + 1
                    spec.nil_value(instruction:find('Preserve terminology',1,true))
                    return 'translation_expert'
                end)
                spec.equal(n,1)
                spec.equal(existing.id,'translator')
                spec.equal(roles.select('Lua',nil,dir,nil,nil,'translator').id,'translator')
            end)()
        end)
        provider.stream_message, roles.directory = original, directory
        os.remove(dir .. '/role_translator.json')
        os.remove(dir)
        assert(ok,err)
    end)

    spec.it('does not generate for builtin IDs or persist an empty response', function()
        local calls = 0
        local function request()
            calls = calls + 1
            if calls == 1 then return 'coding' end
            if calls == 2 then return 'historian' end
            return ''
        end
        spec.equal(roles.select('unknown',nil,dir,request).id,'coding')
        spec.equal(calls,1)
        spec.equal(roles.select('another task',nil,dir,request).id,'general')
        spec.equal(calls,3)
        spec.nil_value(io.open(dir .. '/role_historian.json','rb'))
    end)

    spec.it('rejects invalid model replies and ignores cancelled generation', function()
        local function bad() return {id='../bad',description='bad',keywords={'bad'},prompt='bad'} end
        spec.equal(roles.select('unknown',nil,dir,bad).id,'general')
        spec.equal(roles.select('unknown',nil,dir,function() return 'translator' end,function() return true end).id,'general')
        spec.equal(roles.select('unknown',nil,dir,function() return {id='coding',prompt='bad'} end).prompt,nil)
    end)
end)
return {
    __init = function()
        if spec.finish() > 0 then os.exit(1) end
        xthread.stop(0)
    end,
}
