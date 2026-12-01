local markdown = require('xagent.ui.markdown')
local text = dofile('scripts/core/share/xtext.lua')
local M = {}

function M.clean(value, keep_tabs)
    local cleaned = text.valid_utf8(value):gsub('\r\n', '\n'):gsub('\r', '\n')
        :gsub('[%z\1-\8\11-\31\127]', ' ')
    return keep_tabs and cleaned or (cleaned:gsub('\t', '    '))
end

function M.blocks(value)
    local rows = {}
    for _, block in ipairs(markdown.blocks(value)) do
        local spans = {}
        for _, span in ipairs(block.bold_spans or {}) do
            if span.last >= span.first then
                spans[#spans + 1] = {span.first - 1, span.last}
            end
        end
        rows[#rows + 1] = {
            label = block.text,
            kind = block.code and 'code' or block.bold and 'heading' or block.hr and 'rule' or 'paragraph',
            heading = block.heading_level,
            language = block.code and (block.code.language:match('^%s*(%S*)') or '') or nil,
            bold = #spans > 0 and spans or nil,
        }
    end
    return rows
end

return M
