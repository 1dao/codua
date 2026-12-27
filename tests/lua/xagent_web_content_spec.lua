package.path = 'scripts/?.lua;' .. package.path
local spec = dofile('tests/lua/spec_helper.lua')
local web = require('xagent.tools.web_content')
local fetch = require('xagent.tools.web_fetch')
local compact = require('xagent.context.compaction')
local search = 'https://www.so.com/s?q=school'
local research = require('xagent.tools.web_research')

spec.describe('WebFetch research rounds', function()
    spec.it('allows one discovery round and resets only on new source content', function()
        local state = research.new()
        for i = 1, 4 do
            state.pending, state.fresh = true, 10
            state:finish_round()
            spec.equal(state.idle, i - 1)
        end
        state.pending = true
        fetch.render('raw search text', {url=search, offset=0, research=state})
        state:finish_round()
        spec.equal(state.idle, 4)
        state.pending = true
        state:page('new original source')
        state:finish_round()
        spec.equal(state.idle, 0)
    end)

    spec.it('skips research setup and checkpoints for local tool turns', function()
        local step = 0
        local provider = {stream_message=function(_, _, cb)
            step = step + 1
            local blocks = step == 1 and {{type='tool_use', id='r', name='Read', input={}}} or {}
            cb.on_done({message={role='assistant', content=blocks}, usage={},
                stop_reason=step == 1 and 'tool_use' or 'end_turn'})
        end}
        local env = setmetatable({require=function(name)
            if name == 'xagent.llm.provider' then return provider end
            assert(not name:find('xagent.tools.web_', 1, true), name)
            return require(name)
        end}, {__index=_G})
        local loop = assert(loadfile('scripts/xagent/core/loop.lua', 't', env))()
        local ctx = {tool_registry={find=function() return {call=function() return 'local' end} end}}
        local result = coroutine.wrap(function()
            return loop.run({cfg={}, messages={{role='user', content='read'}}, ctx=ctx})
        end)()
        spec.equal(result.stop_reason, 'end_turn')
        spec.equal(step, 2)
    end)
    spec.it('normalizes search spaces while keeping literal plus signs and distinct engines', function()
        local state = research.new()
        local count = 0
        local function fetch_once()
            count = count + 1
            return {content = 'ok'}
        end
        for _, url in ipairs({
            'https://www.so.com/s?q=a%20b',
            'https://WWW.SO.COM/s?utm_source=x&q=a+b',
            'https://www.so.com/s?q=a%2Bb',
            'https://www.bing.com/search?q=a+b',
        }) do
            state:request({url = url}, true, fetch_once)
        end
        spec.equal(count, 3)
    end)

    local function row(url, snippet)
        return '<h3><a href="' .. url .. '">Result</a></h3><p>' .. snippet .. '</p>'
    end

    spec.it('does not turn a city or year alone into progress and tracks the actual engine', function()
        local state = research.new()
        local url = 'https://www.bing.com/search?q=上海宝山区高境中学+本科录取率+2025'
        local noise = row('https://a.org/', '上海旅游 2025') .. row('https://b.org/', '上海 宝山概况')
        local function read()
            return {content = web.search(noise, url, '上海', state)}
        end
        local result = state:request({url=url}, web.engine(url), read)
        spec.contains(result.content, 'low relevance')
        spec.contains(result.content, '上海旅游')
        spec.contains(state:finish_round(), 'Last search engine: www.bing.com')
        spec.equal(state.idle, 1)
        local mixed = web.search(noise .. row('https://c.org/', '高境中学 本科录取率'), url, '', state)
        spec.contains(mixed, 'https://c.org/')
        spec.truthy(not mixed:find('旅游'))
        spec.equal(state.fresh, 1)
    end)

    spec.it('keeps short queries and permits raw inspection of filtered searches', function()
        local body = row('https://a.org/', 'unrelated')
        spec.contains(web.search(body, search), 'unrelated')
        local opts = {url = search .. '+admission+statistics+2025', content_type = 'text/html', status = 200}
        spec.contains(fetch.render(body, opts), 'low relevance')
        opts.offset = 0
        spec.contains(fetch.render(body, opts), 'unrelated')
    end)

    spec.it('reads JSON-LD only when static text is missing and identifies script shells', function()
        local opts = { url = 'https://example.org/', content_type = 'text/html', status = 200 }
        local data = '<script type="application/ld+json">{"@graph":[{"headline":"Example","articleBody":"Published data"}]}</script>'
        spec.contains(fetch.render(data, opts), 'Published data')
        spec.contains(fetch.render(data .. '<main>Visible article</main>', opts), 'Visible article')
        local message, failed = fetch.render('<script>window.value=1</script>', opts)
        spec.truthy(failed)
        spec.contains(message, 'js_required')
    end)

    spec.it('reads percent-encoded article data once and merges image links', function()
        local opts = {url='https://example.org/story', content_type='text/html', status=200}
        local raw = [[{"data":{"title":"Report","content":"<p>A+B</p><img src='/one.png'>","imageList":["/one.png",{"url":"/two.png?q=a%2Bb"},"javascript:bad"]}}]]
        local encoded = raw:gsub('.', function(c) return ('%%%02X'):format(c:byte()) end)
        local body = '<noscript>Enable JavaScript</noscript><script id="RENDER_DATA" type="application/json">'
            .. encoded .. '</script>'
        spec.truthy(not web.failure({status=200, body=body}))
        local out = fetch.render(body, opts)
        spec.contains(out, 'A+B')
        spec.contains(out, 'Report')
        spec.contains(out, 'https://example.org/two.png?q=a%2Bb')
        spec.equal(select(2, out:gsub('one%.png', '')), 1)
        spec.truthy(not out:find('javascript:bad', 1, true))
        spec.truthy(not fetch.render(body .. '<article>Visible</article>', opts):find('A+B', 1, true))
    end)

    spec.it('skips malformed or unrelated scripts and reads nested page data', function()
        local opts = {url='https://example.org/story', content_type='text/html', status=200}
        local body = [[<script type="application/json">{bad}</script>
            <script type="application/json">{"user":{"content":"hidden","title":"private"}}</script>
            <script>window.data={"articleBody":"ignore"}</script>]]
        spec.contains(fetch.render(body, opts), 'js_required')
        local out = fetch.render(body .. [[<script type="application/json" id="__NEXT_DATA__">
            {"props":{"pageProps":{"article":{"title":"Title","content":"<p>Nested text</p>"}}}}</script>]], opts)
        spec.contains(out, 'Nested text')
        spec.truthy(not out:find('hidden'))
    end)

    spec.it('filters repeated leads across engines without losing new snippets or paging parameters', function()
        local state = research.new()
        local first = row('https://EXAMPLE.org/a?utm_source=x&amp;page=1', 'alpha')
        local same = row('https://example.org/a?page=1#top', 'alpha')
        spec.contains(web.search(first, search, '', state), 'alpha')
        local second = web.search(same .. row('https://example.org/a?page=2', 'beta'),
            'https://www.bing.com/search?q=b', '', state)
        spec.truthy(not second:find('alpha'))
        spec.contains(second, '2. Result')
        spec.contains(second, 'beta')
        spec.contains(web.search(same, search, '', state), 'No new results')
        spec.contains(web.search(row('https://example.org/a?page=1', 'gamma'), search, '', state), 'gamma')
        spec.equal(state.fresh, 3)
    end)

    spec.it('counts a batch once and backs off repeated failures without blocking new sources', function()
        local state, count = research.new(), 0
        local function fail()
            count = count + 1
            return { is_error = true, content = 'failed' }
        end
        local input = {url = 'https://example.org/fail'}
        state:request(input, false, fail)
        state:request(input, false, fail)
        spec.contains(state:finish_round(), 'Reuse earlier')
        spec.equal(state:finish_round(), nil)
        state:request(input, false, fail)
        spec.contains(state:finish_round(), 'Avoid failed')
        spec.contains(state:request(input, false, fail).content, 'Research limit')
        spec.equal(count, 3)
        state:finish_round()
        for i = 1, 20 do
            local url = 'https://example.org/doc/' .. i
            state:request({url = url}, false, function()
                state:page('new text ' .. i)
                return {content = 'ok'}
            end)
            state:finish_round()
            spec.equal(state.idle, 0)
        end
        state:request(input, false, fail)
        spec.equal(count, 4)
    end)

    spec.it('shares encoded searches across tools without conflating raw reads or larger limits', function()
        local state = research.new()
        local count = 0
        local function read()
            count = count + 1
            return {content = 'ok'}
        end
        local url = require('xagent.tools.web_search').url('bing', 'Lua manual')
        state:request({url=url, limit=20}, 'bing.com', read)
        local legacy = {url='https://www.bing.com/search?q=Lua+manual', prompt='find docs'}
        spec.truthy(state:request(legacy, 'bing.com', read).is_error)
        legacy.offset = 0
        state:request(legacy, 'bing.com', read)
        spec.equal(count, 2)
        state = research.new()
        state:request({url=url, limit=2}, 'bing.com', read)
        state:request({url=url, limit=20}, 'bing.com', read)
        spec.equal(count, 4)
    end)

    spec.it('limits exhausted queries while allowing a new query, raw reads and new turns', function()
        local state = research.new()
        local function read(input, current)
            return {content = web.search(row('https://example.org/', 'same'), input.url, '', current)}
        end
        for i = 1, 4 do
            state:request({url = search, prompt = tostring(i)}, true, read)
            state:finish_round()
        end
        spec.equal(state.idle, 3)
        local input = {url = search, prompt = 'more'}
        spec.contains(state:request(input, true, read).content, 'Research limit')
        spec.truthy(not state:request({url = search .. '2'}, true, read).is_error)
        input.offset = 0
        spec.truthy(not state:request(input, true, read).is_error)
        spec.contains(research.new():request({url = search}, true, read).content, 'same')
    end)

    spec.it('counts identical bodies once while preserving distinct reading targets', function()
        local state = research.new()
        local function read(input)
            state:page(input.offset == 100 and 'next' or 'body')
            return {content = 'ok'}
        end
        for _, url in ipairs({'https://a.org/', 'https://b.org/', 'https://a.org/#section'}) do
            spec.truthy(not state:request({url = url}, false, read).is_error)
            state:finish_round()
        end
        spec.equal(state.idle, 2)
        spec.truthy(not state:request({url = 'https://a.org/', offset = 100}, false, read).is_error)
        state:finish_round()
        spec.equal(state.idle, 0)
    end)
end)

spec.describe('WebFetch content quality', function()
    spec.it('separates challenge pages from articles about captcha', function()
        local function check(body, status)
            return web.failure({body = body, status = status or 200})
        end
        spec.equal(check('<title>安全验证码-独立验证</title>'), 'blocked')
        spec.equal(check('此验证码用于确认这些请求'), 'blocked')
        spec.equal(check('limit', 429), 'blocked')
        spec.equal(check('error', 502), 'http_error')
        spec.equal(check('  '), 'empty')
        spec.equal(check('<noscript>Please enable JavaScript</noscript>'), 'js_required')
        spec.equal(check('<title>How captcha works</title><p>验证码</p>'), nil)
    end)

    spec.it('preserves original ranks, titles and URLs while deduplicating', function()
        local body = '<h3><a href="https://other.org/">一本率解析</a></h3><p>2024</p>'
            .. '<h3><a href="https://school.edu/a?x=1&amp;y=2">高境一中<em>本科率</em>解析</a></h3>'
            .. '<p>2025年本科录取率</p><h3><a href="https://school.edu/a?x=1&amp;y=2#top">重复</a></h3>'
            .. '<h3>热搜榜</h3><p>电视剧</p>'
        local opts = {url = search, status = 200, content_type = 'text/html', prompt = '高境一中2025本科录取率'}
        local out = fetch.render(body, opts)
        spec.contains(out, '2. 高境一中本科率解析')
        spec.contains(out, 'https://school.edu/a?x=1&y=2')
        spec.contains(out, 'unverified')
        spec.truthy(not out:find('重复') and not out:find('电视剧'))
        opts.offset = 0
        spec.contains(fetch.render(body, opts), '电视剧')
    end)

    spec.it('recognizes only search paths and handles redirect URLs', function()
        spec.equal(web.engine('https://notbing.com/search?q=x'), nil)
        spec.equal(web.engine('https://baike.baidu.com/item/test'), nil)
        spec.equal(web.engine('https://www.bing.com/search?q=x'), 'bing.com')
        local out = web.search('<h2><a href="/l/?uddg=https%3A%2F%2Fschool.edu%2Fa">School</a></h2>',
            'https://html.duckduckgo.com/html/?q=x')
        spec.contains(out, 'https://school.edu/a')
    end)

    spec.it('focuses past 16KB without overriding explicit offsets or fragments', function()
        local opts = {url = 'https://example.org/', status = 200, content_type = 'text/html', prompt = '本科录取率'}
        local body = '<h1 id="a">Intro</h1><p>' .. string.rep('无关', 4000) .. '</p><p>本科录取率</p>'
        local out = fetch.render(body, opts)
        spec.contains(out, '本科录取率')
        spec.truthy(utf8.len(out))
        opts.offset = 0
        spec.contains(fetch.render(body, opts), 'more bytes')
        opts.offset, opts.fragment = nil, 'a'
        spec.contains(fetch.render(body, opts), 'from #a')
    end)

    spec.it('checks only search batches and does not count failed reads as originals', function()
        local state = {}
        local calls = {
            {type = 'text', text = 'checking'},
            {type = 'tool_use', name = 'WebFetch', input = {url = 'https://example.org/'}},
            {type = 'tool_use', name = 'WebFetch', input = {url = search}},
        }
        local results = {{content = 'blocked', is_error = true}, {content = 'snippets'}}
        web.checkpoint(state, calls, results)
        spec.contains(results[2].content, 'No successful')
        spec.equal(results[1].content, 'blocked')
        results = {{content = 'Fetched https://example.org/'}, {content = 'snippets'}}
        web.checkpoint(state, calls, results)
        spec.truthy(not results[2].content:find('No successful'))
        web.checkpoint(state, calls, results)
        spec.contains(results[2].content, 'Avoid repeating')
        spec.contains(results[2].content, 'report what remains unverified')
    end)

    spec.it('ignores script headings and keeps JS-only leads without fabricating URLs', function()
        local body = '<script>"<h3><a href="/fake">fake</a></h3>"</script>'
            .. '<h3><a href="javascript:void(0)">real</a></h3><p>excerpt</p>'
        local out = web.search(body, search)
        spec.contains(out, '[no direct URL]')
        spec.truthy(not out:find('fake'))
    end)

    spec.it('keeps an idempotent source excerpt in old tool results', function()
        local messages = {
            {role='assistant',content={{type='tool_use',id='a',name='WebFetch',input={prompt='本科率'}}}},
            {role='user',content={{type='tool_result',tool_use_id='a',
                content='Fetched https://school.edu/\n' .. string.rep('noise\n', 500) .. '本科率 2025'}}},
        }
        for i = 1, 8 do messages[#messages+1] = {role='user',content='next'} end
        local reduced = compact.micro_compact(messages)
        local out = reduced.messages[2].content[1].content
        spec.contains(out, 'school.edu')
        spec.contains(out, '本科率 2025')
        spec.truthy(#out < 500 and not compact.micro_compact(reduced.messages).changed)
    end)
end)

spec.describe('Anonymous web sessions', function()
    local sessions = require('xagent.tools.web_session')
    local base = 'https://news.example.org/reports/item'
    spec.it('confines even parent-domain cookies to the exact origin and path', function()
        local jar = sessions.new()
        jar:store(base, 'a=1; Domain=.example.org; Secure')
        jar:store(base, 'invalid=2; Domain=other.org')
        jar:store(base, 'bad=3\r\nHeader: value')
        spec.equal(jar:header(base), 'a=1')
        for _, url in ipairs({'https://news.example.org/reports2', 'https://cdn.example.org/reports/item',
            'https://news.example.org:8443/reports/item', 'http://news.example.org/reports/item'}) do
            spec.truthy(not jar:header(url))
        end
        jar:store('http://example.org/', 'x=1; Secure')
        spec.truthy(not jar:header('http://example.org/'))
    end)
    spec.it('expires cookies and prioritizes Max-Age over Expires', function()
        local jar = sessions.new()
        jar:store(base, 'v=old; Expires=Thu, 01 Jan 1970 00:00:00 GMT')
        spec.truthy(not jar:header(base))
        jar:store(base, 'v=new; Expires=Thu, 01 Jan 1970 00:00:00 GMT; Max-Age=300')
        spec.equal(jar:header(base), 'v=new')
        jar:store(base, 'v=deleted; Max-Age=0')
        spec.truthy(not jar:header(base))
    end)
end)

return {
    __init = function()
        local failed = spec.finish()
        if failed > 0 then os.exit(1) end
        xthread.stop(0)
    end,
}
