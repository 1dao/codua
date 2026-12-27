-- xagent/tools/web_fetch.lua — fetch a URL and return its content as Markdown.
-- Uses the shared async HTTP/HTTPS client with per-question redirects and cookies. HTML is
-- converted by html_md, which also maps headings and anchors so the model can
-- jump to `url#anchor` or page through with `offset` instead of getting the
-- first 16KB of a large manual. MUST run inside the agent coroutine (await).
-- Prompt ranking is local. Explicit offsets and anchors always take precedence.
local web = require('xagent.tools.web_content')

local async = dofile('scripts/core/share/xasync.lua')
local httpc = dofile('scripts/core/share/xhttp_client.lua')
local search = require('xagent.tools.web_search')
local text = dofile('scripts/core/share/xtext.lua')
local html_md = require('xagent.tools.html_md')
local json_null = require('xutils').json_null

-- The page text is resent on every later turn; 16KB keeps the main content of
-- most docs pages without carrying a whole site's worth of navigation.
local MAX_OUTPUT = 16000
-- The table of contents rides along on a first read of a page that does not
-- fit, so the model can pick the section to read next.
local MAX_TOC = 4000
local M = {}

local UA = 'Mozilla/5.0 (compatible; xagent/0.1)'

-- Reading a big page takes several calls (#anchor, then offset=…), and a slow
-- host can take a minute per download (lua.org's 364KB manual from here), so
-- keep the last few successful responses briefly.
local CACHE_SIZE, CACHE_TTL = 4, 300
local sessions = require('xagent.tools.web_session')
local redirects = {[301]=true, [302]=true, [303]=true, [307]=true, [308]=true}

local function cached_get(url, session)
    local cache, cookie = session.cache, session:header(url)
    local now = os.time()
    for i, e in ipairs(cache) do
        if e.url == url then
            table.remove(cache, i)
            if e.cookie == cookie and now - e.at <= CACHE_TTL then
                table.insert(cache, 1, e)
                return nil, e.resp
            end
            break
        end
    end
    local err, resp = async.await(function(resolve)
        -- Rebuild headers at every hop. The generic client forwards its original headers.
        httpc.get(url, {timeout_ms = 20000, max_redirects = 0, headers = {['User-Agent'] = UA, Cookie = cookie}},
            function(e, r) resolve(e, r) end)
    end)
    if err or not resp then return '[network_error] ' .. tostring(err or 'no response') end
    local headers = resp.headers or {}
    for _, h in ipairs(resp.header_list or {}) do
        if h.name:lower() == 'set-cookie' then session:store(url, h.value) end
    end
    local changed = cookie ~= session:header(url)
    if redirects[resp.status] and headers.location then
        return nil, resp, changed, html_md.resolve_url(url, headers.location)
    end
    local failure = web.failure(resp)
    if failure then
        return string.format('[%s] HTTP %s; no usable evidence. Try another source.', failure, resp.status),
            nil, changed and failure == 'js_required'
    end
    if not (headers['cache-control'] or ''):lower():find('no-store', 1, true)
        and not html_md.meta_refresh(resp.body or '', url) then
        table.insert(cache, 1, {url=url, at=now, resp=resp, cookie=cookie})
        cache[CACHE_SIZE + 1] = nil
    end
    return nil, resp, changed
end

local function load_page(url, session)
    local fetch_url, fragment = url:match('^([^#]*)#(.*)$')
    fetch_url = fetch_url or url
    local hops, refreshes = 0, 0
    while true do
        local err, resp, changed, target = cached_get(fetch_url, session)
        if err then
            return nil, 'Error fetching ' .. fetch_url .. ': ' .. err, fragment, changed, fetch_url
        end
        if target then
            hops = hops + 1
        elseif (resp.headers and resp.headers['content-type'] or ''):lower():find('html', 1, true) then
            target = html_md.meta_refresh(resp.body or '', fetch_url)
            refreshes = refreshes + 1
        end
        if not target then return resp, fetch_url, fragment, changed end
        target = target:gsub('#.*$', '')
        if hops > 5 or refreshes > 3 or not target:match('^https?://') or target:find('[%s%c]')
            or (target == fetch_url and not changed) then
            return nil, '[redirect] Invalid or repeated redirect.'
        end
        if web.engine(fetch_url) and not web.engine(target) then
            return nil, '[redirect] Search redirected away from results.'
        end
        fetch_url = target
    end
end

-- Follow at most one same-endpoint pagination link. Never follow result URLs
-- automatically, and keep page one if the second request fails.
local function next_page(session, body, url)
    local endpoint = url:match('^[^?#]+')
    local function query(link)
        local q = link:match('[?&]q=([^&#]+)')
        return q and q:gsub('%%20', '+'):gsub('%%(%x%x)', function(h) return '%' .. h:upper() end)
    end
    for tag in body:gmatch('<[aA]%s[^>]+>') do
        if tag:find('sb_pagN', 1, true) or html_md.attribute(tag, 'rel') == 'next' then
            local target = html_md.resolve_url(url, html_md.attribute(tag, 'href') or '')
            if target ~= url and target:match('^[^?#]+') == endpoint and not target:find('[%s%c#]')
                and query(url) and query(url) == query(target) then
                local resp, final = load_page(target, session)
                if not resp or final ~= target then return end
                local data = resp.body or ''
                local kind = resp.headers and resp.headers['content-type'] or ''
                return html_md.to_utf8(data, html_md.charset(data, kind))
            end
        end
    end
end


local function invalidate(cache, url)
    for i = #cache, 1, -1 do
        if cache[i].url == url then table.remove(cache, i) end
    end
end

-- Read declarative article data only. Never execute page scripts.
local function embedded_article(node, url, depth)
    if type(node) ~= 'table' or depth > 5 then return end
    local title = node.headline or node.title
    local content = node.articleBody or node.content
    if type(content) == 'string' and content:find('%S') and
        (node.articleBody or (type(title) == 'string' and title:find('%S'))) then
        local doc = html_md.convert(content, url, true)
        if doc.markdown:find('%S') then
            if type(title) == 'string' then doc.title = title end
            if type(node.imageList) == 'table' then
                local lines = {doc.markdown}
                local seen = {}
                for i = 1, math.min(#node.imageList, 32) do
                    local item = node.imageList[i]
                    local path = type(item) == 'table' and item.url or item
                    if type(path) == 'string' and path ~= '' and #path <= 4096
                        and not path:find('[%c%s()]') then
                        local link = html_md.resolve_url(url, path)
                        if link:match('^https?://') and not seen[link]
                            and not doc.markdown:find(link, 1, true) then
                            lines[#lines+1] = '![](' .. link .. ')'
                            seen[link] = true
                        end
                    end
                end
                doc.markdown = table.concat(lines, '\n\n')
            end
            return doc
        end
    end
    -- Only follow article containers, never dump unrelated application state.
    for _, key in ipairs({'article', 'data', 'props', 'pageProps', 'post'}) do
        local doc = embedded_article(node[key], url, depth+1)
        if doc then return doc end
    end
end

local function article_data(body, url)
    local lower = body:lower()
    local pos = 1
    while true do
        local start, last = lower:find('<script%f[%s>][^>]*>', pos)
        if not start then return end
        local close = lower:find('</script', last + 1, true)
        if not close then return end
        pos = close + 8
        local kind = html_md.attribute(lower:sub(start, last), 'type')
        if (kind == 'application/ld+json' or kind == 'application/json')
            and close - last <= 1024 * 1024 then
            local raw = body:sub(last + 1, close - 1)
            if raw:match('^%s*%%7[Bb]') then
                raw = raw:gsub('%%(%x%x)', function(hex) return string.char(tonumber(hex, 16)) end)
            end
            local ok, data = pcall(require('xutils').json_unpack, raw)
            if ok and type(data) == 'table' and kind == 'application/json' then
                local doc = embedded_article(data, url, 0)
                if doc then return doc, 'embedded JSON' end
            elseif ok and type(data) == 'table' then
                local nodes = data['@graph'] or (data[1] and data) or {data}
                if type(nodes) == 'table' then
                    for _, node in ipairs(nodes) do
                        local text = type(node) == 'table' and node.articleBody
                        if type(text) == 'string' and text:find('%S') then
                            return { markdown = text, title = type(node.headline) == 'string' and node.headline,
                                anchors = {}, headings = html_md.markdown_headings(text) }, 'JSON-LD articleBody'
                        end
                    end
                end
            end
        end
    end
end

-- Build the tool output from a fetched body. Split from `call` so the paging,
-- anchor and TOC logic is testable without the network.
--   opts = { url, fragment, offset, status, content_type }
function M.render(body, opts)
    body = body or ''
    local explicit = opts.offset ~= nil and opts.offset ~= json_null
    local auto = not explicit and (not opts.fragment or opts.fragment == '')
    local engine = web.engine(opts.url)
    local ctype = (opts.content_type or ''):lower()
    local is_html = ctype:find('html', 1, true)
        or (ctype == '' and body:sub(1, 512):lower():find('<html', 1, true))
    local doc, structured
    if is_html then
        body = html_md.to_utf8(body, html_md.charset(body, ctype))
        if auto and engine then
            local results = web.search(body, opts.url, opts.prompt, opts.research, opts.next_page, opts.limit)
            if results then return text.valid_utf8(results) end
            if opts.limit then
                return '[WebSearch] No parseable results from ' .. engine .. '. Try another source.', true
            end
        end
        doc = html_md.convert(body, opts.url, not engine)
        if not engine and not doc.markdown:find('%S') and body:lower():find('<script', 1, true) then
            doc, structured = article_data(body, opts.url)
            if not doc then
                return '[js_required] No readable HTML or article data. Try a different public source. ' ..
                    'Do not infer absence: ' .. opts.url, true
            end
        end
    else
        local md = text.valid_utf8(body)
        doc = { markdown = md, anchors = {}, headings = html_md.markdown_headings(md) }
    end
    local md = doc.markdown
    local notes = {}
    if structured then notes[1] = structured .. '; verify against the rendered page' end

    local start = 0
    local auto_start = 0      -- where a plain first read starts (<main> / <h1>)
    if not md:find('%S') then return '[empty] No readable content: ' .. opts.url, true end
    if engine then notes[1] = 'search page: unverified leads only; open primary sources' end
    if explicit then
        start = math.max(0, math.floor(tonumber(opts.offset) or 0))
    elseif opts.fragment and opts.fragment ~= '' then
        local off = html_md.find_anchor(doc, opts.fragment)
        if not off then
            -- Markdown/plain text has no ids; fall back to a heading whose
            -- GitHub-style slug matches.
            local want = opts.fragment:lower()
            for _, h in ipairs(doc.headings) do
                local slug = h.text:lower():gsub('[^%w%s_-]', ''):gsub('%s', '-')
                if slug == want then off = h.offset; break end
            end
        end
        if off then
            start = off
            notes[#notes + 1] = 'from #' .. opts.fragment
        else
            notes[#notes + 1] = 'anchor #' .. opts.fragment .. ' not found; showing the page start'
        end
    elseif doc.main_offset and doc.main_offset > 0 then
        -- Skip the site header before <main>; offset=0 still reads it.
        start = doc.main_offset
        auto_start = start
        notes[#notes + 1] = string.format('starting at <main>; offset=0 for the %d bytes before it',
            doc.main_offset)
    elseif is_html and not doc.main_offset then
        -- No <main> (cplusplus.com): a lone <h1> still marks where the
        -- article starts, after the sidebar menus.
        local h1
        for _, h in ipairs(doc.headings) do
            if h.level == 1 then
                if h1 then h1 = nil; break end
                h1 = h
            end
        end
        if h1 and h1.offset > 0 then
            start = h1.offset
            auto_start = start
            notes[#notes + 1] = string.format('starting at the page <h1>; offset=0 for the %d bytes before it',
                h1.offset)
        end
    end

    if auto and #md - start > MAX_OUTPUT then
        local focus = web.focus(md, opts.prompt, start, MAX_OUTPUT)
        if focus then
            start, auto_start = focus, focus
            notes = {engine and 'unverified search leads' or 'prompt match', 'excerpt; offset=0 for page start'}
        end
    end
    local chunk, next_off, s = html_md.window(md, start, MAX_OUTPUT)
    if opts.research and not engine then opts.research:page(chunk) end
    local first_read = not explicit and (s == 0 or s == auto_start)
    local lines = {}
    lines[#lines + 1] = string.format('Fetched %s (HTTP %s, %d bytes)%s', opts.url,
        tostring(opts.status), #body, doc.title and (' — ' .. doc.title) or '')
    if next_off or s > 0 then
        notes[#notes + 1] = string.format('bytes %d-%d of %d', s, s + #chunk, #md)
    end
    if #notes > 0 then lines[#lines + 1] = '[' .. table.concat(notes, '; ') .. ']' end
    lines[#lines + 1] = ''
    -- The window usually ends on a line break; the notice adds its own.
    lines[#lines + 1] = (chunk:gsub('\n+$', ''))
    if next_off then
        lines[#lines + 1] = ''
        lines[#lines + 1] = string.format('...[truncated: %d more bytes; call WebFetch with offset=%d to continue]',
            #md - next_off, next_off)
    end
    -- On a first read that does not fit, or a missed anchor, list the sections
    -- with their offsets so the next call can go straight to one.
    if (next_off and first_read) or (opts.fragment and opts.fragment ~= '' and start == 0 and not explicit) then
        local toc = html_md.toc(doc.headings, MAX_TOC)
        if toc then
            lines[#lines + 1] = ''
            lines[#lines + 1] = 'Page sections (pass offset=N, or use url#anchor):'
            lines[#lines + 1] = toc
        end
    end
    return text.valid_utf8(table.concat(lines, '\n'))
end

local function fetch_once(input, research, retry_session, retry_url)
    local session = retry_session or (research and research.http_session) or sessions.new()
    if research then research.http_session = session end
    local url = retry_url or input.url
    local resp, fetch_url, fragment, changed, failed_url = load_page(url, session)
    if not resp then
        if changed and not retry_session then
            return fetch_once(input, research, session, failed_url .. (fragment and '#' .. fragment or ''))
        end
        return {content = fetch_url, is_error = true}
    end

    local mime = (resp.headers and resp.headers['content-type'] or ''):lower():match('^image/[%w+.-]+')
    if input.view_image == true and not mime then
        return {content = 'No image returned. Use an image URL from the source page, never a guessed URL.', is_error = true}
    end
    if mime then
        local data = resp.body or ''
        local allowed = { ['image/png'] = '\137PNG\r\n\26\n', ['image/jpeg'] = '\255\216\255',
            ['image/webp'] = 'RIFF', ['image/gif'] = 'GIF8' }
        local signature = allowed[mime]
        if not input.view_image or input.view_image == json_null then
            return {content = 'Image URL. Use view_image=true with a vision model to inspect it: ' .. url}
        end
        if not signature or data:sub(1, #signature) ~= signature or #data > 4 * 1024 * 1024
            or (mime == 'image/webp' and data:sub(9, 12) ~= 'WEBP') then
            return {content = 'Unsupported or invalid image, or larger than 4 MiB.', is_error = true}
        end
        if research then research:page(data) end
        return {content = 'Image attached from ' .. url, image = {
            type = 'image', source = {type = 'base64', media_type = mime, data = require('xutils').base64_encode(data)},
        }}
    end
    local content, failed = M.render(resp.body or '', {
        url = fetch_url, fragment = fragment, offset = input.offset, prompt = input.prompt, research = research,
        next_page = function(body, base) return next_page(session, body, base) end,
        limit = input.limit,
        status = resp.status,
        content_type = resp.headers and resp.headers['content-type'] or '',
    })
    if failed then
        invalidate(session.cache, fetch_url)
        if changed and not retry_session and content:find('[js_required]', 1, true) == 1 then
            return fetch_once(input, research, session, fetch_url .. (fragment and '#' .. fragment or ''))
        end
    end
    return { content = content, is_error = failed or false }
end

local function read(input, research)
    if research then return research:request(input, web.engine(input.url), fetch_once) end
    return fetch_once(input)
end

M.tool = {
    name = 'WebFetch',
    strict = true,
    description =
        'Read a supplied or discovered HTTP(S) URL as Markdown. Never guess URLs. Use prompt keywords to locate ' ..
        'a relevant excerpt, #anchor or offset for a specific section, and the next byte offset for more. ' ..
        'You can view images. If text lacks the data, inspect a relevant chart via its image URL and view_image=true. ' ..
        'Cite the source page and distinguish unreadable images from missing evidence.',
    input_schema = {
        type = 'object',
        properties = {
            url = { type = 'string', description = 'The URL to fetch (http or https); may end in #anchor' },
            prompt = { type = 'string', description = 'What to look for in the page' },
            view_image = { type = 'boolean', description = 'Fetch a selected direct image URL to inspect a chart or table. Do not download every image.' },
            offset = { type = 'integer', minimum = 0, description =
                'UTF-8 byte offset into the converted page to start reading at (from a ' ..
                'previous truncated result or its section list). Overrides #anchor.' },
        },
        required = { 'url' },
        additionalProperties = false,
    },
    is_read_only = function() return true end,

    call = function(input, _, research)
        input = search.route_search(input, research)
        local url = input.url
        if type(url) ~= 'string' or not url:match('^https?://') then
            return { content = 'Error: a http(s) url is required', is_error = true }
        end
        local result, limited = read(input, research)
        if not result.is_error or limited then return result end
        local fallback = search.fallback(url, research)
        if not fallback then return result end

        -- Offsets and anchors refer to the original page only.
        local retry = read({ url = fallback, prompt = input.prompt, limit = input.limit }, research)
        local host = fallback:match('^https://([^/]+)')
        if retry.is_error then
            retry.content = result.content .. '\nBing fallback failed: ' .. host .. ' ' .. retry.content
        else
            retry.content = retry.content .. '\n[WebFetch fallback: ' .. web.engine(url) .. ' failed; using Bing (' .. host .. ')]'
        end
        return retry
    end,
}

-- Exposed for the offline spec; the registry only reads the tool fields.
M.tool.render = M.render
M.tool.route_search = search.route_search

return M.tool
