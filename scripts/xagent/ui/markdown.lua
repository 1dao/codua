-- xagent/ui/markdown.lua — light-weight Markdown styling for the transcript.
--
-- Renders an assistant message into a list of "logical lines", each carrying a
-- color (and optional background for code blocks). The transcript then wraps and
-- draws each logical line. Inline markers are removed from visible text;
-- bold spans, code blocks and table cells retain metadata for the renderer.
--
-- The active GUI theme supplies the palette for both light and dark surfaces.

local xtext = dofile('scripts/core/share/xtext.lua')
local source = require('xagent.ui.source_highlighter')
local parser = package.preload.xui_markdown and require('xui_markdown') or require('xui').markdown

local M = {}

M.palette = {
    text    = { 214, 210, 224, 255 },   -- body
    heading = { 120, 175, 255, 255 },   -- # headings → blue
    code    = { 140, 210, 160, 255 },   -- code → green
    bullet  = { 150, 160, 200, 255 },   -- list lines
    quote   = { 160, 165, 178, 255 },   -- > blockquote
    hr      = { 90, 90, 104, 255 },     -- --- rule
    table   = { 196, 192, 210, 255 },   -- | table | rows
}
M.code_bg = { 34, 36, 42, 255 }
M.rich_rows = parser.rich_rows

-- Expand tabs before lexing so wrapping and byte spans use identical text.
local function code_row(block, line, number)
    block.lines[#block.lines + 1] = line
    return { text = line:gsub('\t', '    '), color = M.palette.code, bg = M.code_bg,
        code = block, code_start = #block.lines == 1, number = number }
end

local function highlight(out)
    local blocks = {}
    for _, row in ipairs(out) do
        if row.code then
            local rows = blocks[row.code] or {}
            blocks[row.code] = rows
            rows[#rows + 1] = row
        end
    end
    for block, rows in pairs(blocks) do
        local lang = source.fence(block.language)
        local lines = {}
        for i, row in ipairs(rows) do lines[i] = row.text end
        if not lang and block.language == '' and table.concat(lines,'\n'):match('^%s*diff %-%-git ') then
            lang, block.language = source.fence('diff'), 'diff'
        end
        local tokens = not block.per_line and source.tokenize(table.concat(lines, '\n'), lang) or {}
        local offset, cursor = 0, 1
        for _, row in ipairs(rows) do
            row.syntax = {}
            if lang and lang.diff then row.color=M.palette.text end
            local current = tokens
            if block.per_line then current = source.tokenize(row.text, lang); offset, cursor = 0, 1 end
            while current[cursor] and current[cursor].last <= offset do cursor = cursor + 1 end
            local j = cursor
            while current[j] and current[j].first <= offset + #row.text do
                local token = current[j]
                if (token.kind=='diff_add' or token.kind=='diff_delete') and token.first==offset+1 then
                    row.diff=token.kind
                    row.bg=source.diff_background(token.kind,M.code_bg)
                end
                local first = math.max(1, token.first - offset)
                local last = math.min(#row.text, token.last - offset)
                -- Multiline tokens can cross an empty line without coloring any bytes on it.
                if first <= last then
                    row.syntax[#row.syntax + 1] = { first = first, last = last, kind = token.kind }
                end
                j = j + 1
            end
            offset = offset + #row.text + 1
        end
    end
    return out
end

-- render(text) -> list of { text, color, bg? }
function M.render(text)
    local out = {}
    for _, row in ipairs(parser.parse(text, M.palette, false)) do
        if row.code then
            local block = {language = row.code.language, lines = {}, fence = row.code.fence}
            for _, line in ipairs(row.code.lines) do
                out[#out + 1] = code_row(block, line)
            end
        else
            out[#out + 1] = row
        end
    end
    return highlight(out)
end

function M.blocks(text) return parser.parse(text, M.palette) end

-- Recognize only the listing formats emitted by CodeExplore, Read and Grep.
-- Prose stays literal, including unknown paths and Markdown-looking source.
function M.render_tool(text, color)
    local out, block, mode = {}, nil, nil
    local explore = text:find('Source below is verbatim with line numbers', 1, true)
    local function finish()
        if block and #block.lines == 0 then out[#out + 1] = { text = block.title, color = color } end
        block = nil
    end
    local function start(title, path, kind)
        local lang = source.language(path)
        if not lang then return false end
        block = { title = title, language = lang.name, lines = {}, per_line = kind == 'grep', path = path }
        mode = kind
        return true
    end
    for _, line in ipairs(xtext.split_lines(text)) do
        local number, code = line:match('^ *(%d+)\t(.*)$')
        local path, hit, body = line:match('^(.-):(%d+):(.*)$')
        -- Git emits bare patches from Bash, without a Markdown fence or source
        -- listing header. Keep the complete patch in one copyable code block.
        if mode ~= 'diff' and (line:match('^diff %-%-git ') or line:match('^Index: ')) then
            finish()
            block, mode = {title='Diff',language='diff',lines={}}, 'diff'
        end
        if block and mode == 'read' and not number then finish() end
        if block and mode == 'grep' and path ~= block.path then finish() end
        local heading = explore and line:match('^## (.*)$')
        if block and mode == 'diff' then
            out[#out + 1] = code_row(block,line)
        elseif heading then
            finish()
            if not start(heading, heading, 'explore') then
                out[#out + 1] = { text = line, color = color }
            end
        elseif block and mode == 'explore' then
            if line ~= '' then out[#out + 1] = code_row(block, code or line:gsub('^\t+', ''), number or '') end
        elseif block and mode == 'read' then
            out[#out + 1] = code_row(block, code, number)
        elseif block and mode == 'grep' then
            out[#out + 1] = code_row(block, body, hit)
        else
            local read_path = line:match('^(.*) %(lines %d+%-%d+ of %d+%)$') or line:match('^(.*) %(%d+ lines%)$')
            if read_path and start(line, read_path, 'read') then
                -- Header is drawn by the first source row.
            elseif path and start(path, path, 'grep') then
                out[#out + 1] = code_row(block, body, hit)
            else out[#out + 1] = { text = line, color = color } end
        end
    end
    -- Preserve empty Read results rather than swallowing their header.
    finish()
    return highlight(out)
end

M.strip_inline = parser.strip_inline

return M
