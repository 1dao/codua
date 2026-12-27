package.path = 'scripts/?.lua;' .. package.path
local spec = dofile('tests/lua/spec_helper.lua')
local json = require('xutils')
local codec = require('xagent.llm.responses')
local function event(decoder, kind, value)
    value = value or {}; value.type = kind
    decoder:on_sse(kind, json.json_pack(value))
end
spec.describe('Responses codec', function()
    spec.it('exposes WebSearch alongside WebFetch in the XUI workspace and strict request', function()
        local tools = require('xagent.ui.xui_tools').new()
        tools.start = function() end -- no external MCP connections
        local registry = tools:ensure_workspace('.').registry
        spec.truthy(registry.find('WebFetch'))
        spec.truthy(registry.find('WebSearch').is_read_only())
        local request = codec.build_request({auth_type='chatgpt'}, {tools=registry.to_api_params()})
        local search
        for _, tool in ipairs(json.json_unpack(request.body).tools) do
            if tool.name == 'WebSearch' then search = tool end
        end
        spec.truthy(search and search.strict)
        spec.equal(table.concat(search.parameters.required, ','), 'engine,limit,query')
        spec.equal(search.parameters.properties.engine.anyOf[2].type, 'null')
        spec.equal(search.parameters.properties.limit.anyOf[1].maximum, 20)
        spec.equal(search.parameters.properties.limit.anyOf[2].type, 'null')
    end)

    spec.it('separates opted-in and non-strict schemas in the same request', function()
        local fetch = require('xagent.tools.web_fetch')
        local tools = {
            fetch,
            { name = 'External', input_schema = { type = 'object', properties = {} } },
        }
        local body = json.json_unpack(codec.build_request({ auth_type = 'chatgpt' }, { tools = tools }).body)
        local schema = body.tools[1].parameters
        spec.equal(body.tools[1].strict, true)
        spec.equal(table.concat(schema.required, ','), 'offset,prompt,url,view_image')
        spec.equal(schema.properties.offset.anyOf[1].minimum, 0)
        spec.equal(schema.properties.offset.anyOf[2].type, 'null')
        spec.equal(body.tools[2].strict, false)
        local opted_out = json.json_unpack(codec.build_request({ strict_tools = false }, { tools = tools }).body)
        spec.equal(opted_out.tools[1].strict, false)
        spec.equal(#opted_out.tools[1].parameters.required, 1)
    end)

    spec.it('builds Codex requests without API-only output limits', function()
        local req = codec.build_request({auth_type='chatgpt', model='test', api_key='test-token', account_id='account'},
            {messages={{role='user',content='hi'}},system='instructions', max_tokens=50,
             tools={{name='Read',input_schema={type='object',properties={}}}}})
        local body = json.json_unpack(req.body)
        spec.equal(req.url, 'https://chatgpt.com/backend-api/codex/responses')
        spec.equal(req.headers['ChatGPT-Account-Id'], 'account')
        spec.equal(body.instructions,'instructions'); spec.equal(body.store,false)
        spec.nil_value(body.max_output_tokens); spec.equal(body.tools[1].name,'Read')
        spec.equal(body.tools[1].strict,false)
    end)
    spec.it('supports API key Responses independently', function()
        local r = codec.build_request({base_url='https://api.example/v1',model='test',api_key='key'},
            {messages={{role='user',content='hi'}}, max_tokens=50})
        spec.equal(r.url,'https://api.example/v1/responses')
        spec.equal(json.json_unpack(r.body).max_output_tokens,50)
    end)
    spec.it('resumes stored responses with new items and replays context after an expired ID or compaction', function()
        local requests = {}
        local env = setmetatable({ require = function(name)
            if name ~= 'xagent.llm.image_files' then return require(name) end
            return { stream = function(_, adapter, cfg, params, cb)
                local body = json.json_unpack(adapter.build_request(cfg, params).body)
                requests[#requests + 1] = { body = body, cb = cb }
            end }
        end }, { __index = _G })
        local adapter = assert(loadfile('scripts/xagent/llm/responses.lua', 't', env))()
        local cfg = { api_key = 'test', model = 'test', responses_store = true }
        local history = {{ role = 'user', content = {{ type = 'image', source = {
            type = 'base64', media_type = 'image/png', data = 'YWJj',
        } }} }}
        local params = { messages = history, continue_response = true, system = 'instructions' }
        local function send() adapter.stream_message(cfg, params, {}) end
        local function accept(req, id, content, reason)
            local message = { role = 'assistant', content = content }
            req.cb.on_done({ id = id, message = message, stop_reason = reason })
            history[#history + 1] = message
        end

        send()
        spec.equal(requests[1].body.store, true)
        spec.equal(requests[1].body.input[1].content[1].type, 'input_image')
        spec.nil_value(requests[1].body.previous_response_id)
        accept(requests[1], 'resp_1', {{ type = 'tool_use', id = 'call_1', name = 'Read', input = {} }}, 'tool_use')
        history[3] = { role = 'user', content = {{ type = 'tool_result', tool_use_id = 'call_1', content = 'result' }} }
        send()
        spec.equal(requests[2].body.previous_response_id, 'resp_1')
        spec.equal(requests[2].body.instructions, 'instructions')
        spec.equal(#requests[2].body.input, 1)
        spec.equal(requests[2].body.input[1].type, 'function_call_output')
        spec.equal(requests[2].body.input[1].call_id, 'call_1')
        requests[2].cb.on_error('HTTP 400: previous_response_not_found')
        spec.nil_value(requests[3].body.previous_response_id)
        spec.equal(#requests[3].body.input, 3)
        accept(requests[3], 'resp_2', {{ type = 'text', text = 'answer' }}, 'end_turn')

        history[5] = { role = 'user', content = 'follow-up' }
        send()
        spec.equal(requests[4].body.previous_response_id, 'resp_2')
        spec.equal(#requests[4].body.input, 1)
        history[1] = { role = 'user', content = '[image]' }
        send()
        spec.nil_value(requests[5].body.previous_response_id)
        spec.equal(requests[5].body.input[1].content[1].text, '[image]')

        params.continue_response = nil
        send()
        spec.equal(requests[6].body.store, false)
        params.continue_response = true
        cfg.responses_store = nil
        send()
        spec.equal(requests[7].body.store, false)
    end)
    spec.it('preserves reasoning and pairs tool outputs by call_id', function()
        local reasoning={type='reasoning',id='rs_1',encrypted_content='opaque',summary={}}
        local out=codec.convert_messages({
            {role='assistant',content={{type='thinking',thinking='',responses_item=reasoning},
                {type='tool_use',id='call_1',name='Read',input={path='a'}}}},
            {role='user',content={{type='tool_result',tool_use_id='call_1',content='file text'}}},
        })
        spec.equal(out[1].encrypted_content,'opaque')
        spec.equal(out[2].call_id,'call_1'); spec.equal(out[3].call_id,'call_1')
        spec.equal(out[3].type,'function_call_output'); spec.equal(out[3].output,'file text')
    end)
    spec.it('converts images and tool result images', function()
        local img={type='image',source={type='base64',media_type='image/jpeg',data='YWJj'}}
        local out=codec.convert_messages({{role='user',content={img,
            {type='tool_result',tool_use_id='c',content={{type='text',text='image'},img}}}}})
        spec.equal(out[1].content[1].image_url,'data:image/jpeg;base64,YWJj')
        spec.equal(out[2].output,'image'); spec.equal(out[3].content[1].type,'input_image')
    end)
    spec.it('re-sends decoded empty reasoning arrays as arrays', function()
        -- Decoded [] keeps xutils.json_array_mt, so it is re-sent as [], never {},
        -- including after a history save and reload.
        local reasoning=json.json_unpack('{"type":"reasoning","id":"rs","summary":[],"content":[],"encrypted_content":"opaque"}')
        local history=json.json_unpack(json.json_pack({{role='assistant',content={{type='thinking',responses_item=reasoning}}}}))
        local r=codec.build_request({auth_type='chatgpt',model='test'},{messages=history})
        spec.contains(r.body,'"summary":[]'); spec.contains(r.body,'"content":[]')
        spec.nil_value(r.body:find(':{}',1,true))
        r=codec.build_request({model='test'},{messages={}})
        spec.contains(r.body,'"input":[]')
    end)
    spec.it('assembles parallel function calls and avoids duplicate text', function()
        local text, result, starts='',nil,0
        local d=codec.new_decoder({on_text=function(v) text=text..v end,
            on_tool_use_start=function() starts=starts+1 end,on_done=function(v) result=v end})
        event(d,'response.output_item.added',{output_index=0,item={type='message',content={}}})
        event(d,'response.output_text.delta',{output_index=0,content_index=0,delta='Hello'})
        event(d,'response.output_item.added',{output_index=1,item={type='function_call',call_id='a',name='Read'}})
        event(d,'response.output_item.added',{output_index=2,item={type='function_call',call_id='b',name='Read'}})
        event(d,'response.function_call_arguments.delta',{output_index=1,delta='{"path":'})
        event(d,'response.function_call_arguments.delta',{output_index=2,delta='{"path":"b"}'})
        event(d,'response.function_call_arguments.delta',{output_index=1,delta='"a"}'})
        event(d,'response.completed',{response={id='r',usage={input_tokens=10,output_tokens=3,input_tokens_details={cached_tokens=4}},
            output={{type='message',content={{type='output_text',text='Hello'}}},
                {type='function_call',call_id='a',name='Read',arguments='{"path":"a"}'},
                {type='function_call',call_id='b',name='Read',arguments='{"path":"b"}'}}}})
        d:finish()
        spec.equal(text,'Hello');spec.equal(starts,2);spec.equal(result.stop_reason,'tool_use')
        spec.equal(result.message.content[2].input.path,'a');spec.equal(result.message.content[3].input.path,'b')
        spec.equal(result.usage.input_tokens,6);spec.equal(result.usage.cache_read_input_tokens,4)
    end)
    spec.it('rejects truncated streams even after receiving tool arguments', function()
        local result,err
        local d=codec.new_decoder({on_done=function(v) result=v end,on_error=function(v) err=v end})
        event(d,'response.output_item.added',{output_index=0,item={type='function_call',call_id='a',name='Read'}})
        event(d,'response.function_call_arguments.delta',{output_index=0,delta='{"path":"x"}'})
        d:finish();spec.nil_value(result);spec.contains(err,'before completion')
    end)
    spec.it('reports incomplete responses and API errors', function()
        local result,err
        local d=codec.new_decoder({on_done=function(v) result=v end})
        event(d,'response.incomplete',{response={incomplete_details={reason='max_output_tokens'},output={}}})
        spec.equal(result.stop_reason,'max_tokens')
        d=codec.new_decoder({on_error=function(v) err=v end})
        event(d,'response.failed',{response={error={message='quota reached'}}})
        spec.equal(err,'quota reached')
    end)
    spec.it('does not send Responses reasoning metadata to Anthropic', function()
        local a=require('xagent.llm.anthropic')
        local messages={{role='assistant',content={{type='thinking',thinking='',responses_item={type='reasoning'}},
            {type='text',text='hello'}}}}
        local wire=a._wire_messages(messages)
        spec.equal(#wire[1].content,1);spec.equal(#messages[1].content,2)
        wire=a._wire_messages({{role='user',content='hi'},
            {role='assistant',content={{type='thinking',thinking='',responses_item={type='reasoning'}}}},
            {role='user',content='again'}})
        spec.equal(#wire,2);spec.equal(wire[2].content,'again')
        spec.nil_value(a.build_request({model='m',api_key='k'},{messages={{role='assistant',content={}},
            {role='user',content='x'}}}).body:find('"content":{}',1,true))
    end)
end)
local failures=spec.finish()
return {__init=function() if failures>0 then os.exit(1) end; xthread.stop(0) end}
