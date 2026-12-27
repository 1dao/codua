-- URL construction and provider routing shared by WebSearch and legacy WebFetch searches.
local web = require('xagent.tools.web_content')
local text = dofile('scripts/core/share/xtext.lua')

local function chinese_query(text)
    local han, words = 0, 0
    for _, cp in utf8.codes(text) do
        if (cp >= 0x3040 and cp <= 0x30ff) or (cp >= 0xac00 and cp <= 0xd7af) then return false end
        if (cp >= 0x3400 and cp <= 0x4dbf) or (cp >= 0x4e00 and cp <= 0x9fff) then han = han + 1 end
    end
    for _ in text:gmatch('%a+') do words = words + 1 end
    return han > 0 and han >= words
end

local function bing_host(query, research)
    local question = research and research.question
    if question and question:find('%S') then
        local s = question:lower():gsub('必应', 'bing'):gsub('%s+', '')
        local cn = s:find('cn.bing.com', 1, true) or s:find('bing国内版') or s:find('bing中国版')
            or s:find('国内版bing') or s:find('中国版bing') or s:find('bingchina')
        local www = s:find('www.bing.com', 1, true) or s:find('bing国际版')
            or s:find('国际版bing') or s:find('internationalbing') or s:find('binginternational')
        if cn and not www then return 'cn.bing.com' end
        if www and not cn then return 'www.bing.com' end
    else
        question = text.valid_utf8((query:gsub('%%(%x%x)', function(hex)
            return string.char(tonumber(hex, 16))
        end)))
    end
    return chinese_query(question) and 'cn.bing.com' or 'www.bing.com'
end

-- Resolve before logging, deduplication and caching. Keep the model's original
-- arguments intact for request history and provider continuation.
local function route_search(input, research)
    local url = type(input) == 'table' and input.url
    if type(url) ~= 'string' or web.engine(url) ~= 'bing.com' then return input end
    local scheme, host, tail = url:match('^(https?://)([^/]+)(/.*)$')
    if not host or not ({['bing.com']=true, ['www.bing.com']=true, ['cn.bing.com']=true})[host:lower()] then
        return input
    end
    local query = tail:match('^[^#]-[?&]q=([^&#]+)')
    if not query then return input end
    local target = bing_host(query, research)
    if host == target then return input end
    local copy = {}
    for k, v in pairs(input) do copy[k] = v end
    copy.url = scheme .. target .. tail
    return copy
end

local function bing_fallback(url, research)
    local engine = web.engine(url)
    if engine ~= 'baidu.com' and engine ~= 'google.com' then return end
    -- Copy only the encoded search term, never tracking parameters or the prompt.
    local params = '&' .. (url:match('%?([^#]*)') or '')
    local query = engine == 'google.com' and params:match('&q=([^&]+)')
    if engine == 'baidu.com' then
        query = params:match('&wd=([^&]+)') or params:match('&word=([^&]+)')
    end
    if query and not query:find('%c') then
        return 'https://' .. bing_host(query, research) .. '/search?q=' .. query
    end
end

local endpoints = {
    bing = 'https://www.bing.com/search?q=',
    baidu = 'https://www.baidu.com/s?wd=',
    google = 'https://www.google.com/search?q=',
    sogou = 'https://www.sogou.com/web?query=',
    ['360'] = 'https://www.so.com/s?q=',
    duckduckgo = 'https://html.duckduckgo.com/html/?q=',
}

local function search_url(engine, query)
    local endpoint = endpoints[engine]
    if not endpoint then return end
    local encoded = query:gsub('[^%w_.~%-]', function(c) return ('%%%02X'):format(c:byte()) end)
    return endpoint .. encoded
end

local null = require('xutils').json_null

local function call(input, ctx, research)
    local query, engine, limit = input.query, input.engine, input.limit
    if type(query) ~= 'string' or not query:find('%S') then
        return {content = 'WebSearch requires a non-empty query.', is_error = true}
    end
    if engine == nil or engine == null or engine == 'auto' then engine = 'bing' end
    if limit == nil or limit == null then limit = 20 end
    local url = search_url(engine, query)
    if not url or type(limit) ~= 'number' or limit % 1 ~= 0 or limit < 1 or limit > 20 then
        return {content = 'Invalid engine or limit (expected 1 to 20).', is_error = true}
    end
    -- WebFetch uses our routing helpers, so resolve it only when executing a search.
    local fetch = require('xagent.tools.web_fetch')
    local result = fetch.call({url = url, limit = limit}, ctx, research)
    -- Keep the model-facing summary compact. The original query is already
    -- present in the tool call, including when the engine fell back to Bing.
    result.content = result.content:gsub('^%[WebFetch search [^\n]+%] https?://([^/]+)/[^\n]*',
        '[WebSearch | %1 | original order | unverified snippets]')
    return result
end

return {
    name = 'WebSearch',
    strict = true,
    description = 'Search the public web using a plain text query. Return up to 20 unverified leads in provider order. ' ..
        'Try full names and natural wording for weak matches. Open promising originals with WebFetch. ' ..
        'Stop when evidence suffices. Never include secrets or private context.',
    input_schema = {
        type = 'object', additionalProperties = false, required = {'query'},
        properties = {
            query = {type = 'string', description = 'Public search text, not a URL. Preserve full names and natural wording.'},
            engine = {type = 'string', enum = {'auto', 'bing', 'baidu', 'google', '360', 'sogou', 'duckduckgo'},
                description = 'Default auto uses Bing localized to the question. Honor the requested engine.'},
            limit = {type = 'integer', minimum = 1, maximum = 20, description = 'Maximum results, default 20.'},
        },
    },
    is_read_only = function() return true end,
    call = call,
    url = search_url,
    route_search = route_search,
    fallback = bing_fallback,
}
