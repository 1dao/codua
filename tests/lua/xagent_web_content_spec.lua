package.path = 'scripts/?.lua;' .. package.path
local spec = dofile('tests/lua/spec_helper.lua')
local web = require('xagent.tools.web_content')
local fetch = require('xagent.tools.web_fetch')
local compact = require('xagent.context.compaction')
local search = 'https://www.so.com/s?q=school'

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

    spec.it('ranks, deduplicates and preserves exact titles and URLs', function()
        local body = '<h3><a href="https://other.org/">一本率解析</a></h3><p>2024</p>'
            .. '<h3><a href="https://school.edu/a?x=1&amp;y=2">高境一中<em>本科率</em>解析</a></h3>'
            .. '<p>2025年本科录取率</p><h3><a href="https://school.edu/a?x=1&amp;y=2#top">重复</a></h3>'
            .. '<h3>热搜榜</h3><p>电视剧</p>'
        local opts = {url = search, status = 200, content_type = 'text/html', prompt = '高境一中2025本科录取率'}
        local out = fetch.render(body, opts)
        spec.contains(out, '1. 高境一中本科率解析')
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

return {
    __init = function()
        local failed = spec.finish()
        if failed > 0 then os.exit(1) end
        xthread.stop(0)
    end,
}
