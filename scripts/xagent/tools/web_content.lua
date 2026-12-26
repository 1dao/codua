-- Local analysis only. Search snippets are leads, never verified facts.
local html = require('xagent.tools.html_md')
local M = {}

function M.failure(resp)
    local status = tonumber(resp.status) or 0
    if status == 403 or status == 429 then return 'blocked' end
    if status < 200 or status >= 300 then return 'http_error' end
    local body = resp.body or ''
    if not body:find('%S') then return 'empty' end
    local ctype = (resp.headers and resp.headers['content-type'] or ''):lower()
    if ctype ~= '' and not ctype:find('html', 1, true) then return end
    local head = body:sub(1, 32768):lower()
    local title = head:match('<title[^>]*>(.-)</title>') or ''
    for _, marker in ipairs({'安全验证', '访问验证', '百度安全验证', '访问受限',
        'just a moment...', 'verify you are human', 'access denied', 'robot check'}) do
        if title:find(marker, 1, true) then return 'blocked' end
    end
    if head:find('此验证码用于确认这些请求', 1, true)
        or head:find('id="captcha-form"', 1, true)
        or head:find('our systems have detected unusual traffic', 1, true) then
        return 'blocked'
    end
    if head:find('<noscript', 1, true) and head:match('<noscript[^>]*>[^<]-enable javascript')
        and not head:find('<main', 1, true) and not head:find('<article', 1, true) then
        local visible = head:gsub('<noscript.-</noscript>', ''):gsub('<script.-</script>', '')
            :gsub('<head.-</head>', ''):gsub('<[^>]*>', '')
        if not visible:find('%S') then return 'js_required' end
    end
end

local engines = {
    ['bing.com'] = '/search', ['baidu.com'] = '/s', ['so.com'] = '/s',
    ['sogou.com'] = '/web', ['google.com'] = '/search', ['duckduckgo.com'] = '/html',
}

function M.engine(url)
    local host, path = url:lower():match('^https?://([^/]+)(/[^?#]*)')
    if not host then return end
    for domain, endpoint in pairs(engines) do
        if (host == domain or host:sub(-#domain-1) == '.' .. domain)
            and (path:gsub('/$', '') == endpoint or (domain == 'duckduckgo.com' and path == '/')) then
            return domain
        end
    end
end

-- Exact words plus overlapping Chinese bigrams for prompts without spaces.
local function terms(prompt)
    local list, seen = {}, {}
    local function add(word, weight)
        if #word >= 2 and not seen[word] and #list < 48 then
            list[#list + 1] = {word, weight}
            seen[word] = true
        end
    end
    if type(prompt) == 'string' then
        for word in prompt:lower():gmatch('[%w_\128-\255]+') do
            add(word, 6)
            local prev
            for ch in word:gmatch(utf8.charpattern) do
                if #ch == 3 and prev then add(prev .. ch, 1) end
                prev = #ch == 3 and ch or nil
            end
        end
    end
    return list
end

local function score(line, keys)
    local n = 0
    line = line:lower()
    for _, key in ipairs(keys) do
        if line:find(key[1], 1, true) then n = n + key[2] end
    end
    return n
end

function M.focus(md, prompt, start, limit)
    local keys = terms(prompt)
    if #keys == 0 then return end
    local best, offset = 0
    -- Overlap windows so phrases across a boundary are still considered.
    for i = start, #md - 1, 768 do
        local n = score(md:sub(i + 1, i + 1024), keys)
        if n > best then best, offset = n, i end
    end
    if offset and offset + 1024 > start + limit then
        return math.max(start, offset - math.floor(limit / 4))
    end
end

local function plain(fragment)
    fragment = fragment:gsub('</?[Ee][Mm]%f[%s>][^>]*>', ''):gsub('</?[Bb]%f[%s>][^>]*>', '')
    return (html.decode_entities((fragment:gsub('<[^>]+>', ' ')))
        :gsub('%s+', ' '):match('^%s*(.-)%s*$'))
end

local function target(tag, url)
    if not tag then return end
    local link = html.attribute(tag, 'data-mdurl') or html.attribute(tag, 'data-url')
        or html.attribute(tag, 'href')
    if not link or link == '' or link:sub(1, 1) == '#' then return end
    local dest = link:match('[?&]uddg=([^&]+)') or link:match('^/url%?q=([^&]+)')
    if dest then
        link = dest:gsub('%%(%x%x)', function(x) return string.char(tonumber(x, 16)) end)
    end
    link = html.resolve_url(url, link)
    if link:match('^https?://[^%s%c<>]+$') and #link <= 2048 and not M.engine(link) then return link end
end

function M.search(body, url, prompt)
    local keys, rows, seen = terms(prompt), {}, {}
    body = body:gsub('<[Ss][Cc][Rr][Ii][Pp][Tt]%f[%s>].-</[Ss][Cc][Rr][Ii][Pp][Tt]>', '')
        :gsub('<!%-%-.-%-%->', '')
    local lower = body:lower()
    local pos = 1
    for index = 1, 80 do
        local a, b, level = lower:find('<h([23])%f[%s>][^>]*>', pos)
        if not a then break end
        pos = b + 1
        local close, last = lower:find('</h' .. level .. '>', pos, true)
        if close and close - pos < 8192 then
            pos = last + 1
            local heading = body:sub(b + 1, close - 1)
            local title = plain(heading)
            local before = body:sub(math.max(1, a - 4096), a - 1)
            local tag = heading:match('<[Aa]%s[^>]*>') or before:match('(<[Aa]%s[^>]*>)%s*$')
            local link = target(body:sub(a, b), url) or target(tag, url)
            -- Some providers use JS-only headings. Never invent a destination.
            local id = link and link:gsub('#.*$', ''):gsub('[?&]utm_.*$', '')
                or (tag and 'title:' .. title)
            if id and not seen[id] and #title > 0 and #title <= 600 then
                seen[id] = true
                local tail = body:sub(pos, pos + 4095)
                local stop = tail:lower():find('<h[23]%f[%s>]') or #tail + 1
                tail = tail:sub(1, stop - 1):gsub('</li>.*$', ''):gsub('<script.*$', '')
                local snippet = plain(tail:match('<p%f[%s>][^>]*>(.-)</p>') or
                    tail:match('<[^>]*class="[^"]*snippet[^"]*"[^>]*>(.-)</') or tail)
                for _, marker in ipairs({'相关搜索','猜您关注','热搜榜','相关机构','相关中学'}) do
                    snippet = snippet:gsub(marker .. '.*$', '')
                end
                snippet = html.window(snippet, 0, 480)
                rows[#rows + 1] = {title = title, url = link or '[no direct URL]', snippet = snippet, index = index,
                    rank = score(title, keys) * 2 + score(snippet, keys)}
            end
        end
    end
    table.sort(rows, function(a, b)
        if a.rank == b.rank then return a.index < b.index end
        return a.rank > b.rank
    end)
    if #rows == 0 then return end
    local lines = {'[WebFetch search | unverified snippets | offset=0 for raw Markdown] ' .. url}
    local size = #lines[1]
    for i = 1, math.min(10, #rows) do
        local r = rows[i]
        local line = string.format('%d. %s\n%s\n%s', i, r.title, r.url, r.snippet)
        size = size + #line + 2
        if size > 15000 then break end
        lines[#lines + 1] = line
    end
    return table.concat(lines, '\n\n')
end

-- Retain a bounded excerpt when the context manager drops older page bodies.
function M.excerpt(content, prompt)
    local first = content:match('^[^\n]*')
    local header = html.window(first, 0, 512)
    local keys, best, selected = terms(prompt), -1, ''
    for line in content:gmatch('[^\n]+') do
        if line ~= first and not line:match('^%[') then
            local n = score(line, keys)
            if n > best then best, selected = n, line end
        end
    end
    if content:match('^%[WebFetch search') then
        return html.window(content, 0, 1200)
    end
    local start = M.focus(selected, prompt, 0, 1280) or 0
    return header .. '\n' .. html.window(selected, start, 1280)
end

-- Attach one checkpoint to the model's results, without replaying a streamed
-- answer, synthesizing a user request or forcing another billable model turn.
function M.checkpoint(state, calls, results)
    local last_search, i = nil, 0
    for _, call in ipairs(calls) do
        if call.type == 'tool_use' then
            i = i + 1
            local result = results[i]
            if call.name == 'WebFetch' and result and type(call.input) == 'table'
                and type(call.input.url) == 'string' and type(result.content) == 'string' then
                if M.engine(call.input.url) then
                    state.searches = (state.searches or 0) + 1
                    last_search = result
                elseif not result.is_error and result.content:match('^Fetched ') then
                    state.opened = true
                end
            end
        end
    end
    if not last_search then return end
    local hint = 'Verify exact titles, dates, entities and metrics against original sources before answering.'
    if not state.opened then
        hint = 'No successful non-search page read yet. Open promising originals if available. ' .. hint
    end
    if state.searches >= 3 then
        hint = hint .. ' Avoid repeating searches. If the evidence is sufficient, answer now. ' ..
            'Otherwise follow a specific new lead or report what remains unverified.'
    end
    last_search.content = last_search.content .. '\n\n[Research check] ' .. hint
end

return M
