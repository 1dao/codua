package.path = 'scripts/?.lua;' .. package.path
local spec=dofile('tests/lua/spec_helper.lua')
local json=require('xutils')
local auth=require('xagent.auth.chatgpt')
local httpcodec=dofile('scripts/core/share/xhttp_codec.lua')
local saved, writes
local function reset(value)
    auth.cancel(); saved=value; writes=0
    auth.set_storage({load=function() return saved end,save=function(v) saved=v;writes=writes+1;return true end})
end
local function token(body) return nil,{status=200,body=json.json_pack(body)} end
spec.describe('ChatGPT authentication',function()
    spec.it('matches public-client PKCE authorization and token exchange',function()
        reset()
        local url=auth.begin('socks5://localhost:1080')
        local q=httpcodec.parse_query(url:match('%?(.*)'))
        spec.equal(q.code_challenge_method,'S256');spec.equal(q.scope,'openid profile email offline_access')
        spec.equal(q.redirect_uri,'http://localhost:1455/auth/callback')
        local v=auth.finish({state=q.state,code='test-code'},function(opts)
            local body=httpcodec.parse_query(opts.body)
            spec.equal(body.grant_type,'authorization_code');spec.equal(body.client_secret,nil)
            spec.equal(#body.code_verifier,64);spec.equal(opts.proxy,'socks5://localhost:1080')
            return token({access_token='test-access',refresh_token='test-refresh',expires_in=100})
        end)
        spec.equal(v.access_token,'test-access');spec.equal(writes,1)
        spec.equal(pcall(auth.finish,{state=q.state,code='replay'}),false)
    end)
    spec.it('rejects wrong state without consuming the real login',function()
        reset();local url=auth.begin();local q=httpcodec.parse_query(url:match('%?(.*)'))
        spec.equal(pcall(auth.finish,{state='wrong',code='code'}),false)
        auth.finish({state=q.state,code='code'},function() return token({access_token='a',refresh_token='r'}) end)
        spec.equal(writes,1)
    end)
    spec.it('rejects expired login and supports cancellation',function()
        reset();local url=auth.begin(nil,10);local q=httpcodec.parse_query(url:match('%?(.*)'))
        spec.equal(pcall(auth.finish,{state=q.state,code='x'},nil,311),false)
        auth.cancel();spec.equal(pcall(auth.finish,{state=q.state,code='x'}),false)
    end)
    spec.it('preserves refresh token when refresh response omits it',function()
        reset({access_token='old',refresh_token='refresh',expires_at=0,account_id='acct'})
        local v=auth.ensure(nil,function(opts)
            spec.contains(opts.body,'grant_type=refresh_token')
            return token({access_token='new',expires_in=3600})
        end,100)
        spec.equal(v.refresh_token,'refresh');spec.equal(v.account_id,'acct');spec.equal(v.expires_at,3700)
    end)
    spec.it('shares a single refresh across suspended callers',function()
        reset({access_token='old',refresh_token='refresh',expires_at=0})
        local calls,a,b=0
        local transport=function() calls=calls+1;coroutine.yield();return token({access_token='new',refresh_token='rotated'}) end
        local c1=coroutine.create(function() a=auth.ensure(nil,transport) end)
        local c2=coroutine.create(function() b=auth.ensure(nil,transport) end)
        assert(coroutine.resume(c1));assert(coroutine.resume(c2));spec.equal(calls,1)
        assert(coroutine.resume(c1));spec.equal(a.refresh_token,'rotated');spec.equal(b.refresh_token,'rotated')
        spec.equal(writes,1)
    end)
    spec.it('propagates refresh failures without replacing stored credentials',function()
        reset({access_token = 'old-access', refresh_token = 'fixture-refresh', expires_at = 0})
        local cases = {
            {{status = 400, body = '{"error":"invalid_grant","error_description":"Expired credential"}'},
                'HTTP 400 · invalid_grant · Expired credential'},
            {{status = 401, body = '{"error":{"code":"refresh_token_reused","message":"Rejected fixture-refresh"}}'},
                'HTTP 401 · refresh_token_reused · Rejected ***'},
            {{status = 502, body = '<html>fixture response body</html>'}, 'HTTP 502'},
            {{status = 403, body = '{"error":{"type":"policy_error"}}'}, 'HTTP 403 · policy_error'},
        }
        for _, case in ipairs(cases) do
            local ok, err = pcall(auth.ensure, nil, function() return nil, case[1] end)
            spec.equal(ok, false)
            spec.equal(err, 'ChatGPT 刷新失败：' .. case[2])
        end
        local ok, err = pcall(auth.ensure, nil, function() return 'proxy CONNECT rejected: HTTP 407' end)
        spec.equal(ok, false)
        spec.equal(err, 'ChatGPT 刷新失败：proxy CONNECT rejected: HTTP 407')
        spec.equal(saved.refresh_token, 'fixture-refresh')
        spec.equal(writes, 0)
    end)
    spec.it('extracts account metadata from returned JWT claims',function()
        local jwt='e30.'..json.base64url_encode(json.json_pack({email='test@example.invalid',
            ['https://api.openai.com/auth']={chatgpt_account_id='acct'}}))..'.test'
        local value=auth.credentials({access_token='a',refresh_token='r',id_token=jwt},nil,100)
        spec.equal(value.account_id,'acct');spec.equal(value.email,'test@example.invalid')
    end)
    spec.it('does not save an exchange after cancellation',function()
        reset();local url=auth.begin();local q=httpcodec.parse_query(url:match('%?(.*)'))
        local ok=pcall(auth.finish,{state=q.state,code='x'},function()
            auth.cancel();return token({access_token='a',refresh_token='r'})
        end)
        spec.equal(ok,false);spec.equal(writes,0)
    end)
    local function login(email,acct,make_default)
        local url=auth.begin();local q=httpcodec.parse_query(url:match('%?(.*)'))
        local jwt='e30.'..json.base64url_encode(json.json_pack({email=email,chatgpt_account_id=acct}))..'.test'
        return auth.finish({state=q.state,code='c'},function()
            return token({access_token='access-'..email,refresh_token='refresh-'..email,id_token=jwt,expires_in=3600})
        end,nil,make_default)
    end
    spec.it('keeps several accounts and selects them by key',function()
        reset({access_token='legacy',refresh_token='r',account_id='old',email='old@example.invalid',expires_at=os.time()+3600})
        local legacy=auth.account().key
        local a=login('a@example.invalid','acct-a');local b=login('b@example.invalid','acct-b')
        spec.equal(#auth.accounts(),3);spec.equal(auth.account().key,legacy)
        spec.equal(auth.ensure(nil,nil,nil,a.key).access_token,'access-a@example.invalid')
        spec.equal(auth.ensure(nil,nil,nil,b.key).access_token,'access-b@example.invalid')
        spec.equal(saved.accounts[legacy].access_token,'legacy')
        local again=login('a@example.invalid','acct-a');spec.equal(again.key,a.key);spec.equal(#auth.accounts(),3)
        auth.logout(legacy);spec.equal(auth.account(legacy),nil);spec.equal(#auth.accounts(),2)
        spec.equal(auth.account()~=nil,true)
        spec.equal(pcall(auth.ensure,nil,nil,nil,legacy),false)
        auth.logout();spec.equal(auth.account(),nil);spec.equal(saved,nil)
    end)
    spec.it('can select the newly signed-in account without deleting the old default',function()
        reset({default = 'old', accounts = {old = {
            key = 'old', access_token = 'old-access', refresh_token = 'old-refresh', expires_at = 0,
        }}})
        local fresh = login('fresh@example.invalid', 'acct-fresh', true)
        spec.equal(saved.default, fresh.key)
        spec.equal(auth.ensure().access_token, 'access-fresh@example.invalid')
        spec.equal(auth.account('old').access_token, 'old-access')
        spec.equal(writes, 1)
    end)
    spec.it('refreshes accounts independently',function()
        reset({default='a',accounts={a={key='a',access_token='a0',refresh_token='ra',expires_at=0},
            b={key='b',access_token='b0',refresh_token='rb',expires_at=0}}})
        local calls,ra,rb=0
        local transport=function(opts) calls=calls+1;coroutine.yield()
            return token({access_token=opts.body:match('refresh_token=(%w+)')..'-new'}) end
        local c1=coroutine.create(function() ra=auth.ensure(nil,transport,nil,'a') end)
        local c2=coroutine.create(function() rb=auth.ensure(nil,transport,nil,'b') end)
        assert(coroutine.resume(c1));assert(coroutine.resume(c2));spec.equal(calls,2)
        assert(coroutine.resume(c1));assert(coroutine.resume(c2))
        spec.equal(ra.access_token,'ra-new');spec.equal(rb.access_token,'rb-new')
        spec.equal(saved.accounts.a.access_token,'ra-new');spec.equal(saved.accounts.b.access_token,'rb-new')
    end)
    spec.it('refreshes a token the server rejected before it expired',function()
        reset({default='a',accounts={a={key='a',access_token='a0',refresh_token='ra',expires_at=os.time()+3600}}})
        local calls=0
        local transport=function() calls=calls+1;return token({access_token='a1',refresh_token='ra2'}) end
        spec.equal(auth.ensure(nil,transport,nil,'a','other').access_token,'a0');spec.equal(calls,0)
        spec.equal(auth.ensure(nil,transport,nil,'a','a0').access_token,'a1');spec.equal(calls,1)
        spec.equal(auth.ensure(nil,transport,nil,'a','a0').access_token,'a1');spec.equal(calls,1)
        spec.equal(saved.accounts.a.refresh_token,'ra2')
    end)
    spec.it('provider refreshes once and resends after HTTP 401',function()
        reset({default='a',accounts={a={key='a',access_token='a0',refresh_token='ra',account_id='acct',expires_at=os.time()+3600}}})
        local responses=require('xagent.llm.responses')
        local real_stream,real_ensure=responses.stream_message,auth.ensure
        local sent,refreshes,done,errors={},0,0,{}
        responses.stream_message=function(cfg,_,cb)
            sent[#sent+1]=cfg.api_key
            if cfg.api_key=='a0' or #sent>2 then return cb.on_error('HTTP 401: Encountered invalidated oauth token for user') end
            cb.on_done({})
        end
        auth.ensure=function(p,_,n,k,r) return real_ensure(p,function()
            refreshes=refreshes+1;return token({access_token='a'..refreshes,refresh_token='r'..refreshes}) end,n,k,r) end
        local provider=require('xagent.llm.provider')
        local cfg={auth_type='chatgpt',api_format='responses',chatgpt_account='a'}
        local cb={on_done=function() done=done+1 end,on_error=function(m) errors[#errors+1]=m end}
        provider.stream_message(cfg,{},cb)
        spec.equal(table.concat(sent,','),'a0,a1');spec.equal(done,1);spec.equal(#errors,0)
        provider.stream_message(cfg,{},cb)
        spec.equal(table.concat(sent,','),'a0,a1,a1,a2');spec.equal(refreshes,2);spec.equal(#errors,1)
        responses.stream_message,auth.ensure=real_stream,real_ensure
    end)
end)
local failures=spec.finish()
return {__init=function() if failures>0 then os.exit(1) end;xthread.stop(0) end}
