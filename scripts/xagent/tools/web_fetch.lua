-- xagent/tools/web_fetch.lua — fetch a URL and return its content as Markdown.
-- Uses the shared async HTTP/HTTPS client (follows redirects, gunzips); HTML is
-- converted by html_md, which also maps headings and anchors so the model can
-- jump to `url#anchor` or page through with `offset` instead of getting the
-- first 16KB of a large manual. MUST run inside the agent coroutine (await).
-- Prompt ranking is local. Explicit offsets and anchors always take precedence.
local web = require('xagent.tools.web_content')

local async = dofile('scripts/core/share/xasync.lua')
local text = dofile('scripts/core/share/xtext.lua')
local httpc = dofile('scripts/core/share/xhttp_client.lua')
local html_md = require('xagent.tools.html_md')
local json_null = require('xutils').json_null

-- The page text is resent on every later turn; 16KB keeps the main content of
-- most docs pages without carrying a whole site's worth of navigation.
local MAX_OUTPUT = 16000
-- The table of contents rides along on a first read of a page that does not
-- fit, so the model can pick the section to read next.
local MAX_TOC = 4000
local UA = 'Mozilla/5.0 (compatible; xagent/0.1)'

local M = {}

-- Reading a big page takes several calls (#anchor, then offset=…), and a slow
-- host can take a minute per download (lua.org's 364KB manual from here), so
-- keep the last few successful responses briefly.
local CACHE_SIZE, CACHE_TTL = 4, 300
local cache = {}

local function cached_get(url)
    local now = os.time()
    for i, e in ipairs(cache) do
        if e.url == url then
            table.remove(cache, i)
            if now - e.at <= CACHE_TTL then table.insert(cache, 1, e); return nil, e.resp end
            break
        end
    end
    local err, resp = async.await(function(resolve)
        httpc.get(url, { timeout_ms = 20000, headers = { ['User-Agent'] = UA } },
            function(e, r) resolve(e, r) end)
    end)
    if err or not resp then return '[network_error] ' .. tostring(err or 'no response') end
    local failure = web.failure(resp)
    if failure then
        return string.format('[%s] HTTP %s; no usable evidence. Try another source.', failure, resp.status)
    end
    if not html_md.meta_refresh(resp.body or '', url) then
        table.insert(cache, 1, { url = url, at = now, resp = resp })
        cache[CACHE_SIZE + 1] = nil
    end
    return err, resp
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
    local doc
    if is_html then
        body = html_md.to_utf8(body, html_md.charset(body, ctype))
        if auto and engine then
            local results = web.search(body, opts.url, opts.prompt)
            if results then return text.valid_utf8(results) end
        end
        doc = html_md.convert(body, opts.url)
    else
        local md = text.valid_utf8(body)
        doc = { markdown = md, anchors = {}, headings = html_md.markdown_headings(md) }
    end
    local md = doc.markdown
    local notes = {}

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

local function bing_fallback(url)
    local engine = web.engine(url)
    if engine ~= 'baidu.com' and engine ~= 'google.com' then return end
    -- Copy only the encoded search term, never tracking parameters or the prompt.
    local params = '&' .. (url:match('%?([^#]*)') or '')
    local query = engine == 'google.com' and params:match('&q=([^&]+)')
    if engine == 'baidu.com' then
        query = params:match('&wd=([^&]+)') or params:match('&word=([^&]+)')
    end
    if query and not query:find('%c') then
        return 'https://www.bing.com/search?q=' .. query
    end
end

local function fetch_once(input)
    local url = input.url
    -- The fragment never goes over the wire; it picks the starting anchor.
    local fetch_url, fragment = url:match('^([^#]*)#(.*)$')
    fetch_url = fetch_url or url
    local err, resp = cached_get(fetch_url)
    if err then
        return { content = 'Error fetching ' .. url .. ': ' .. tostring(err), is_error = true }
    end
    -- HTTP redirects are followed by the client; meta-refresh stubs are not.
    for _ = 1, 3 do
        local ctype = (resp.headers and resp.headers['content-type'] or ''):lower()
        local target = ctype:find('html', 1, true) and html_md.meta_refresh(resp.body or '', fetch_url)
        if not target or not target:match('^https?://') then break end
        if bing_fallback(fetch_url) and (target == fetch_url or not web.engine(target)) then
            return { content = '[redirect] Search redirected away from results.', is_error = true }
        end
        if target == fetch_url then break end
        local e2, r2 = cached_get(target)
        if e2 then return { content = 'Error fetching ' .. target .. ': ' .. e2, is_error = true } end
        fetch_url, resp = target, r2
    end

    local content, failed = M.render(resp.body or '', {
        url = fetch_url, fragment = fragment, offset = input.offset, prompt = input.prompt,
        status = resp.status,
        content_type = resp.headers and resp.headers['content-type'] or '',
    })
    if failed then
        for i = #cache, 1, -1 do
            if cache[i].url == fetch_url then table.remove(cache, i) end
        end
    end
    return { content = content, is_error = failed or false }
end

M.tool = {
    name = 'WebFetch',
    strict = true,
    description =
        'Fetch a URL over HTTP(S) and return its content as Markdown (headings, ' ..
        'code blocks, lists, tables kept). Output is capped at 16KB: a `#anchor` ' ..
        'in the url starts at that element (e.g. ' ..
        'https://www.lua.org/manual/5.4/manual.html#pdf-string.format); a long ' ..
        'page ends with the next `offset` to continue and, on the first read, a ' ..
        'table of sections with their offsets. Use prompt keywords to rank search snippets or locate ' ..
        'a relevant window in long pages. offset=0 reads raw Markdown. Open original sources to verify snippets. ' ..
        'Avoid near-duplicate queries across engines. Reuse earlier results unless a new query targets a specific gap.',
    input_schema = {
        type = 'object',
        properties = {
            url = { type = 'string', description = 'The URL to fetch (http or https); may end in #anchor' },
            prompt = { type = 'string', description = 'What to look for in the page' },
            offset = { type = 'integer', minimum = 0, description =
                'UTF-8 byte offset into the converted page to start reading at (from a ' ..
                'previous truncated result or its section list). Overrides #anchor.' },
        },
        required = { 'url' },
        additionalProperties = false,
    },
    is_read_only = function() return true end,

    call = function(input)
        local url = input.url
        if type(url) ~= 'string' or not url:match('^https?://') then
            return { content = 'Error: a http(s) url is required', is_error = true }
        end
        local result = fetch_once(input)
        if not result.is_error then return result end
        local fallback = bing_fallback(url)
        if not fallback then return result end

        -- Offsets and anchors refer to the original page only.
        local retry = fetch_once({ url = fallback, prompt = input.prompt })
        if retry.is_error then
            retry.content = result.content .. '\nBing fallback failed: ' .. retry.content
        else
            retry.content = retry.content .. '\n[WebFetch fallback: ' .. web.engine(url) .. ' failed; using Bing]'
        end
        return retry
    end,
}

-- Exposed for the offline spec; the registry only reads the tool fields.
M.tool.render = M.render

return M.tool
