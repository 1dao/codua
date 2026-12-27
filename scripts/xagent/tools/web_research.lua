-- Owned by one loop.run. Never share search history across users or turns.
local utils = require('xutils')
local M = {}
M.__index = M

-- Use the question before tool results accumulate. Later text blocks can
-- contain the session's skills reminder rather than the user's words.
local function question_text(message)
    if not message or message.role ~= 'user' then return end
    if type(message.content) == 'string' then return message.content end
    for _, block in ipairs(message.content or {}) do
        if block.type == 'text' and type(block.text) == 'string' and block.text:find('%S') then
            return block.text
        end
    end
end

function M.new(message)
    return setmetatable({
        question = question_text(message),
        requests = {}, failures = {}, stale = {}, leads = {}, bodies = {},
        rounds = 0, idle = 0, fresh = 0, pages = 0,
    }, M)
end

-- Keep path case, paging parameters and fragments. Strip tracking parameters
-- individually so a following query or page number is not lost.
function M.key(url, search)
    local base, fragment = url:match('^([^#]*)(.*)$')
    local path, query = base:match('^([^?]*)%??(.*)$')
    path = path:gsub('^https?://[^/]+', string.lower)
    local args = {}
    for arg in query:gmatch('[^&]+') do
        if not arg:lower():match('^utm_') then
            local value = search and arg:gsub('%%20', '+'):gsub('%s+', '+'):gsub('%++', '+') or arg
            args[#args + 1] = value:gsub('%%(%x%x)', function(hex)
                local c = string.char(tonumber(hex, 16))
                return c:match('[%w_.~%-]') and c or '%' .. hex:upper()
            end)
        end
    end
    return path .. (#args > 0 and '?' .. table.concat(args, '&') or '') .. fragment
end

function M:request(input, search, fetch)
    local url = M.key(input.url, search)
    local offset = input.offset
    if offset == utils.json_null then offset = nil end
    local auto = search and offset == nil and not url:find('#', 1, true)
    local target = url .. '\0' .. tostring(offset)
    if auto and input.limit and input.limit ~= 20 then target = target .. '\0limit=' .. input.limit end
    -- A reading prompt changes the excerpt of an article, not the search query.
    local prompt = not auto and type(input.prompt) == 'string' and input.prompt:gsub('%s+', ' ') or ''
    local key = utils.sha256(target .. '\0' .. prompt .. (input.view_image == true and '\0image' or ''))
    self.pending = true
    local reason
    if self.requests[key] then
        reason = 'Already read this request. Reuse the earlier result.'
    elseif self.idle >= 2 and (self.failures[target] or 0) >= 2 then
        reason = 'Repeated access failures. Try a different source.'
    elseif self.idle >= 3 and auto and self.stale[url] then
        reason = 'This search returned no new leads. Open an original or use a distinct query.'
    end
    if reason then return { content = '[Research limit] ' .. reason, is_error = true }, true end

    if search then self.engine = url:match('^https?://([^/]+)') end
    local before = self.fresh
    local result = fetch(input, self)
    if result.is_error then
        self.failures[target] = (self.failures[target] or 0) + 1
    else
        self.failures[target] = nil
        self.requests[key] = true
        if auto then self.stale[url] = self.fresh == before or nil end
    end
    return result
end

function M:page(chunk)
    if not chunk:find('%S') then return end
    local id = utils.sha256(chunk)
    if not self.bodies[id] then
        self.bodies[id] = true
        self.pages = self.pages + 1
    end
end

function M:finish_round()
    if not self.pending then return end
    self.rounds = self.rounds + 1
    if self.pages > 0 then
        self.idle = 0
        self.exploring = false
        self.stale, self.failures = {}, {}
    elseif self.fresh > 0 and not self.exploring then
        -- Allow one discovery round between reads. Further lists of links
        -- cannot reset a stalled investigation, even across search engines.
        self.exploring = true
    else
        self.idle = self.idle + 1
    end
    local hint = ('Round %d: %d new leads, %d new source excerpts, %d stalled rounds.'):format(
        self.rounds, self.fresh, self.pages, self.idle)
    if self.engine then hint = hint .. ' Last search engine: ' .. self.engine .. '.' end
    if self.off_topic then
        hint = hint .. ' Off-topic results from ' .. self.off_topic .. ' do not count as evidence.'
    end
    if self.off_topic and self.idle > 0 then
        hint = hint .. ' Change the query wording or search provider before drawing conclusions.'
    elseif self.idle >= 3 then
        hint = hint .. ' Stop repeating exhausted searches. Answer with verified facts and gaps unless a distinct lead remains.'
    elseif self.idle >= 2 then
        hint = hint .. ' Avoid failed URLs. Follow a promising original source.'
    elseif self.idle == 1 then
        hint = hint .. ' Reuse earlier results before searching again.'
    elseif self.fresh > 0 and self.pages == 0 then
        hint = hint .. ' Open promising originals. Search snippets are unverified.'
    end
    self.engine, self.off_topic = nil, nil
    self.pending, self.fresh, self.pages = false, 0, 0
    return hint
end

return M
