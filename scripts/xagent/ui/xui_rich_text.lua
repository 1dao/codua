local markdown = require('xagent.ui.markdown')
local source = require('xagent.ui.source_highlighter')
local text = dofile('scripts/core/share/xtext.lua')
local M = {}

function M.clean(value, keep_tabs)
    local cleaned = text.valid_utf8(value):gsub('\r\n', '\n'):gsub('\r', '\n')
        :gsub('[%z\1-\8\11-\31\127]', ' ')
    return keep_tabs and cleaned or (cleaned:gsub('\t', '    '))
end

function M.blocks(value)
    local rows = {}
    local blocks = markdown.blocks(value)
    for index, block in ipairs(blocks) do
        local spans = {}
        for _, span in ipairs(block.bold_spans or {}) do
            if span.last >= span.first then
                spans[#spans + 1] = {span.first - 1, span.last}
            end
        end
        if block.cells and not block.separator then
            local label = table.concat(block.cells, '  │  ')
            local header = blocks[index + 1] and blocks[index + 1].separator
            rows[#rows + 1] = {label = label, kind = 'paragraph', table_header = header,
                bold = header and #label > 0 and {{0, #label}} or nil}
        elseif not block.separator then
            rows[#rows + 1] = {
                label = block.text,
                kind = block.code and 'code' or block.bold and 'heading' or block.hr and 'rule' or 'paragraph',
                heading = block.heading_level,
                language = block.code and (block.code.language:match('^%s*(%S*)') or '') or nil,
                bold = #spans > 0 and spans or nil,
                syntax = block.code and source.tokenize(block.text, source.fence(block.code.language)) or block.syntax,
            }
        end
    end
    return rows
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
                    or line:match('^%s*|%s*:?-+:?%s*|') then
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
