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
    return markdown.rich_rows(value, function(code, language)
        return source.tokenize(code, source.fence(language))
    end)
end

function M.tool_call(name, input)
    name = M.clean(tostring(name or '工具'))
    local kind = name:lower()
    local args = type(input) == 'table' and input or {input = input}
    local header = {label = name, expanded = true}
    local rows, used = {header}, {}
    local function code(title, value, language)
        value = M.clean(value, true)
        rows[#rows + 1] = {depth = 1, kind = 'code', label = value, language = title,
            syntax = source.tokenize(value, language)}
    end
    if kind == 'write' or kind == 'edit' or kind == 'read' then
        local key = type(args.file_path) == 'string' and 'file_path' or 'path'
        local path = M.clean(tostring(args[key] or ''))
        used[key] = true
        header.label = name .. '  ' .. path
        local lang = source.language(path)
        if kind == 'write' and type(args.content) == 'string' then
            used.content = true
            header.label = header.label .. (' (%d bytes)'):format(#args.content)
            code(path:match('%.(%w+)$') or 'text', args.content, lang)
        elseif kind == 'edit' then
            for _, field in ipairs({'old_string', 'new_string'}) do
                if type(args[field]) == 'string' then
                    used[field] = true
                    code(field == 'old_string' and '修改前' or '修改后', args[field], lang)
                end
            end
        end
    elseif kind == 'bash' and type(args.command) == 'string' then
        used.command = true
        local first = M.clean(args.command):match('^[^\n]*')
        local cut = utf8.offset(first, 101)
        header.label = name .. '  ' .. (cut and first:sub(1, cut - 1) .. '…' or first)
        code('bash', args.command, source.fence('bash'))
    end
    local fields = {}
    for key, value in pairs(args) do
        if not used[key] then
            if type(value) == 'table' then
                local ok, json = pcall(require('xutils').json_pack, value)
                value = ok and json or '[参数无法显示]'
            end
            fields[#fields + 1] = M.clean(tostring(key) .. ' = ' .. tostring(value))
        end
    end
    table.sort(fields)
    if #fields > 0 then rows[#rows + 1] = {depth = 1, label = table.concat(fields, '\n')} end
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
