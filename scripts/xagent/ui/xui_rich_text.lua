local markdown = require('xagent.ui.markdown')
local source = require('xagent.ui.source_highlighter')
local parser = require('xui.xlua.xui_markdown')
local text = dofile('scripts/core/share/xtext.lua')
local M = {}

function M.clean(value, keep_tabs)
    local cleaned = text.valid_utf8(value):gsub('\r\n', '\n'):gsub('\r', '\n')
        :gsub('[%z\1-\8\11-\31\127]', ' ')
    return keep_tabs and cleaned or (cleaned:gsub('\t', '    '))
end

function M.blocks(value)
    return parser.rich_rows(value, function(code, language)
        return source.tokenize(code, source.fence(language))
    end)
end

function M.tool_blocks(value)
    value = M.clean(value, true)
    local fetched = value:match('^Fetched https?://[^\n]+ %(HTTP %d+, %d+ bytes%)')
    local blocks = fetched and {} or markdown.render_tool(value)
    if not fetched then
        local listing = false
        for _, block in ipairs(blocks) do
            if block.code then listing = true; break end
        end
        if not listing then
            for _, line in ipairs(text.split_lines(value)) do
                if line:match('^%s*#+%s+%S')
                    or line:match('^%s*```') or line:match('^%s*~~~')
                    or line:match('%[[^%[%]]+%]%b()')
                    or line:match('^%s*|?%s*:?-+:?%s*|') then
                    fetched = true
                    break
                end
            end
        end
    end
    if fetched then return M.blocks(value) end

    local rows, listing, lines, offset = {}, nil, nil, 0
    for _, block in ipairs(blocks) do
        if block.code then
            if block.code ~= listing then
                listing, lines, offset = block.code, {}, 0
                rows[#rows + 1] = {kind = 'code', language = listing.title or listing.language, lines = lines, syntax = {}}
            end
            local number = block.number
            local prefix = number and number ~= '' and ('%-7s '):format(number) or ''
            lines[#lines + 1] = prefix .. block.text
            local syntax = rows[#rows].syntax
            if #prefix > 0 then
                syntax[#syntax + 1] = {first = offset + 1, last = offset + #number, kind = 'comment'}
            end
            for _, span in ipairs(block.syntax or {}) do
                syntax[#syntax + 1] = {first = offset + #prefix + span.first,
                    last = offset + #prefix + span.last, kind = span.kind}
            end
            offset = offset + #lines[#lines] + 1
        else
            listing = nil
            rows[#rows + 1] = {label = M.clean(block.text)}
        end
    end
    for _, row in ipairs(rows) do
        if row.lines then
            row.label = table.concat(row.lines, '\n')
            row.lines = nil
        end
    end
    return rows
end

return M
