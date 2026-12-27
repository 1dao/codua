-- Unit specs for the offline-testable xagent tool logic: edit_core (apply_edit /
-- preview), glob_match (glob → pattern), and path helpers. The tools that do I/O
-- or shell out (Read/Write/Bash/LS/Glob/Grep) are exercised by live agent runs.
-- Run via: bin/xnet tests/lua/xagent_tools_spec.lua

package.path = 'scripts/?.lua;' .. package.path
package.cpath = 'tools/?.dll;tools/?.so;xui/bin/lua/?.so;' .. package.cpath

local spec = dofile('tests/lua/spec_helper.lua')
local edit_core = require('xagent.tools.edit_core')
local globm = dofile('scripts/core/share/xglob.lua')
local path = dofile('scripts/core/share/xpath.lua')
local transcript = require('xagent.ui.transcript')   -- M.wrap is pure (no raygui)
local markdown = require('xagent.ui.markdown')
local highlighter = require('xagent.ui.source_highlighter')
local text = dofile('scripts/core/share/xtext.lua')

spec.describe('edit_core.apply_edit', function()
    spec.it('replaces a unique occurrence', function()
        local r = edit_core.apply_edit('local x = 1\nreturn x\n',
            { old_string = 'local x = 1', new_string = 'local x = 2' })
        spec.equal(r.replacements, 1)
        spec.equal(r.content, 'local x = 2\nreturn x\n')
    end)

    spec.it('errors when old_string is not found', function()
        local ok, err = pcall(edit_core.apply_edit, 'abc', { old_string = 'zzz', new_string = 'y' })
        spec.equal(ok, false)
        spec.contains(err, 'not found')
    end)

    spec.it('errors on a non-unique match without replace_all', function()
        local ok, err = pcall(edit_core.apply_edit, 'a a a', { old_string = 'a', new_string = 'b' })
        spec.equal(ok, false)
        spec.contains(err, 'not unique')
    end)

    spec.it('replace_all replaces every occurrence', function()
        local r = edit_core.apply_edit('a a a', { old_string = 'a', new_string = 'b', replace_all = true })
        spec.equal(r.replacements, 3)
        spec.equal(r.content, 'b b b')
    end)

    spec.it('treats old_string literally (no Lua pattern magic)', function()
        local r = edit_core.apply_edit('value = obj.field',
            { old_string = 'obj.field', new_string = 'obj.other' })
        spec.equal(r.content, 'value = obj.other')
    end)

    spec.it('rejects empty / identical strings', function()
        spec.equal((pcall(edit_core.apply_edit, 'x', { old_string = '', new_string = 'y' })), false)
        spec.equal((pcall(edit_core.apply_edit, 'x', { old_string = 'x', new_string = 'x' })), false)
    end)

    -- The Read tool LF-normalizes what the model sees, so an old_string copied
    -- from a CRLF file arrives as LF. The match must still succeed against the
    -- raw \r\n bytes, and the replacement must keep the file's CRLF endings.
    spec.it('matches an LF old_string against a CRLF file (multi-line)', function()
        local crlf = 'line1\r\nline2\r\nline3\r\n'
        local r = edit_core.apply_edit(crlf,
            { old_string = 'line1\nline2', new_string = 'lineA\nlineB' })
        spec.equal(r.replacements, 1)
        spec.equal(r.content, 'lineA\r\nlineB\r\nline3\r\n')   -- inserted text is CRLF too
    end)

    spec.it('keeps CRLF endings on a single-line edit in a CRLF file', function()
        local r = edit_core.apply_edit('#include <malloc.h>\r\nint main(){}\r\n',
            { old_string = 'malloc.h', new_string = 'stdlib.h' })
        spec.equal(r.content, '#include <stdlib.h>\r\nint main(){}\r\n')
    end)

    spec.it('matches a CRLF old_string against an LF file (reverse case)', function()
        local r = edit_core.apply_edit('a\nb\nc\n',
            { old_string = 'a\r\nb', new_string = 'x\r\ny' })
        spec.equal(r.content, 'x\ny\nc\n')                     -- normalized to the file's LF
    end)

    spec.it('still errors when the text is genuinely absent in a CRLF file', function()
        local ok, err = pcall(edit_core.apply_edit, 'line1\r\nline2\r\n',
            { old_string = 'nope\nmissing', new_string = 'y' })
        spec.equal(ok, false)
        spec.contains(err, 'not found')
    end)
end)

spec.describe('glob_match', function()
    spec.it('* stays within a path segment', function()
        spec.truthy(globm.match('*.lua', 'sse.lua'))
        spec.equal(globm.match('*.lua', 'llm/sse.lua'), false)
    end)

    spec.it('** crosses path separators', function()
        spec.truthy(globm.match('**/*.lua', 'a/b/sse.lua'))
        spec.truthy(globm.match('**/*.lua', 'sse.lua'))
        spec.truthy(globm.match('scripts/**/*.lua', 'scripts/xagent/llm/sse.lua'))
    end)

    spec.it('? matches exactly one non-slash char', function()
        spec.truthy(globm.match('a?c', 'abc'))
        spec.equal(globm.match('a?c', 'a/c'), false)
    end)

    spec.it('normalizes backslashes and is anchored', function()
        spec.truthy(globm.match('llm/*.lua', 'llm\\sse.lua'))
        spec.equal(globm.match('*.lua', 'sse.luax'), false)
    end)
end)

spec.describe('path helpers', function()
    spec.it('detects absolute paths cross-platform', function()
        spec.truthy(path.is_absolute('/etc/hosts'))
        spec.truthy(path.is_absolute('C:/src/x'))
        spec.truthy(path.is_absolute('C:\\src\\x'))
        spec.equal(path.is_absolute('rel/path'), false)
    end)

    spec.it('resolves relative against cwd, leaves absolute alone', function()
        spec.equal(path.resolve('a/b', '/root'), '/root/a/b')
        spec.equal(path.resolve('a/b', '/root/'), '/root/a/b')
        spec.equal(path.resolve('/abs', '/root'), '/abs')
    end)
end)

spec.describe('transcript.wrap', function()
    -- 10px per codepoint, so max_width N*10 fits N chars per line.
    local measure = function(s) return (utf8.len(s) or #s) * 10 end

    spec.it('keeps a short line on one row', function()
        local lines = transcript.wrap('hello', 1000, measure)
        spec.equal(#lines, 1)
        spec.equal(lines[1], 'hello')
    end)

    spec.it('wraps at word boundaries', function()
        local lines = transcript.wrap('aaa bbb ccc', 70, measure)   -- "aaa bbb"=70 fits
        spec.equal(#lines, 2)
        spec.equal(lines[1], 'aaa bbb')
        spec.equal(lines[2], 'ccc')
    end)

    spec.it('breaks CJK runs per character (no spaces)', function()
        local lines = transcript.wrap('你好世界朋友', 30, measure)   -- 3 chars/line
        spec.equal(#lines, 2)
        spec.equal(lines[1], '你好世')
        spec.equal(lines[2], '界朋友')
    end)

    spec.it('preserves explicit newlines', function()
        local lines = transcript.wrap('a\nb', 1000, measure)
        spec.equal(#lines, 2)
        spec.equal(lines[1], 'a')
        spec.equal(lines[2], 'b')
    end)
end)

spec.describe('desktop workspace preference', function()
    spec.it('restores the last directory and ignores unavailable or invalid paths', function()
        local root = require('xutils').cwd()
        local fs = dofile('scripts/core/share/xfs.lua')
        local pref = require('xagent.ui.workspace_directory')
        local file = root .. '/.workspace-test-' .. tostring({}):match('%x+$')
        assert(pref.load_last(file) == root)
        assert(pref.save_last(root .. '/scripts', file))
        assert(pref.save_last(root .. '/tests', file))
        assert(not pref.save_last('scripts', file))
        assert(pref.load_last(file) == root .. '/tests')
        for _, path in ipairs({file .. '-missing', file, 'scripts', root .. '\ninvalid'}) do
            assert(fs.write_file(file, path))
            assert(pref.load_last(file) == root)
        end
        assert(os.remove(file))
    end)
end)

spec.describe('workspace directory rows', function()
    spec.it('groups directories, sorts names and keeps their original paths', function()
        local browser = require('xagent.ui.workspace_directory')
        local rows, paths, folders = browser.rows('/root/project/', {
            {name = 'zzz', dir = true}, {name = 'B.txt'}, {name = 'a.txt'},
            {name = 'ABC', dir = true}, {name = '..', dir = true},
        }, '/root')
        spec.equal(#rows, 5)
        spec.equal(rows[1].label, '..')
        spec.equal(rows[2].label, 'ABC')
        spec.equal(rows[3].label, 'zzz')
        spec.equal(rows[4].label, 'a.txt')
        spec.equal(paths[rows[5].id].file, '/root/project/B.txt')
        spec.equal(paths[folders[1]].directory, '/root')
        spec.equal(paths[folders[2]].directory, '/root/project/ABC')
    end)
end)

spec.describe('markdown', function()
    local P = markdown.palette

    spec.it('produces standalone xui rows with stable IDs and UTF-8 spans', function()
        local parser = require('xui').markdown
        local rows = parser.rich_rows('# 标题\r\n**中🙂**\r\n~~~lua\r\nreturn 1\r\n~~~')
        spec.equal(rows[1].kind, 'heading')
        spec.equal(rows[2].id, '2')
        spec.equal(rows[2].bold[1][1], 0)
        spec.equal(rows[2].bold[1][2], #'中🙂')
        spec.equal(rows[3].kind, 'code')
        spec.equal(rows[3].language, 'lua')
        spec.equal(rows[3].label, 'return 1')
    end)

    spec.it('opens tool details with literal source and highlighted code', function()
        local rich = require('xagent.ui.xui_rich_text')
        local code = 'int main(void) {\n    return 0;\n}\n// ```'
        local rows = rich.tool_call('Write', {file_path = 'tmp/client.c', content = code})
        spec.equal(rows[1].expanded, true)
        spec.equal(rows[1].label, 'Write  tmp/client.c (' .. #code .. ' bytes)')
        spec.equal(rows[2].depth, 1)
        spec.equal(rows[2].label, code)
        spec.equal(rows[2].kind, 'code')
        assert(#rows[2].syntax > 0)
        rows = rich.tool_call('Edit', {path = 'a.lua', old_string = 'a', new_string = '', replace_all = true})
        spec.equal(rows[2].label, 'a')
        spec.equal(rows[3].label, '')
        spec.equal(rows[4].label, 'replace_all = true')
        spec.equal(rich.tool_call('Read', {path = 'a', offset = 4})[2].label, 'offset = 4')
        spec.equal(rich.tool_call('Bash', {command = 'ls\npwd'})[2].label, 'ls\npwd')
    end)

    spec.it('preserves source listings and Markdown tables in xui history', function()
        local rich = require('xagent.ui.xui_rich_text')
        local output = rich.tool_blocks('scripts/example.lua:9:local answer = 42\n命令输出')
        spec.equal(output[1].kind, 'code')
        spec.equal(output[1].language, 'scripts/example.lua')
        spec.equal(output[1].label, '9       local answer = 42')
        spec.equal(output[2].label, '命令输出')
        local rows = rich.blocks('| 标题 | 文件 ID |\n| --- | --- |\n| 测试 | `abc` |')
        spec.equal(#rows, 2)
        spec.equal(rows[1].label, '标题\t文件 ID')
        spec.equal(rows[1].table_columns, 2)
        spec.equal(rows[1].bold[1][2], #rows[1].label)
        spec.equal(rows[2].label, '测试\tabc')
        local compact = rich.blocks('标题 | 文件 ID\n--- | ---\n测试 |')
        spec.equal(compact[1].table_columns, 2)
        spec.equal(compact[2].label, '测试\t')
        spec.equal(rich.blocks('echo one | echo two')[1].table_columns, nil)
    end)

    spec.it('preserves empty source lines inside highlighted multiline tokens', function()
        local rich = require('xagent.ui.xui_rich_text')
        local listing = 'example.lua (lines 1-3 of 3)\n1\t--[[ 中文\n2\t\n3\t]]'
        local row = rich.tool_blocks(listing)[1]
        spec.equal(row.label, '1       --[[ 中文\n2       \n3       ]]')
        local highlighted = {}
        for _, span in ipairs(row.syntax) do
            spec.truthy(span.first <= span.last)
            highlighted[#highlighted + 1] = row.label:sub(span.first, span.last)
        end
        spec.equal(table.concat(highlighted, '|'), '1|--[[ 中文|2|3|]]')
    end)

    spec.it('renders Markdown tool output while leaving plain command output literal', function()
        local rich = require('xagent.ui.xui_rich_text')
        local rows = rich.tool_blocks('Fetched https://example.test/docs (HTTP 200, 42 bytes)\n\n'
            .. '[文档](https://example.test/docs)\n# 快速开始\n- **权限**与 `api_key`')
        spec.equal(rows[3].label, '文档')
        spec.equal(rows[3].syntax[1].kind, 'link')
        spec.equal(rows[4].kind, 'heading')
        spec.equal(rows[4].label, '快速开始')
        spec.equal(rows[5].label, '• 权限与 api_key')
        spec.equal(#rows[5].bold, 1)
        spec.equal(rich.tool_blocks('# 说明\n正文')[1].kind, 'heading')
        local plain = rich.tool_blocks('> command\n- raw output\n**literal**')
        spec.equal(plain[1].label, '> command')
        spec.equal(plain[2].label, '- raw output')
        spec.equal(plain[3].label, '**literal**')
    end)

    spec.it('strips inline markup to visible text', function()
        spec.equal(markdown.strip_inline('a **bold** b'), 'a bold b')
        spec.equal(markdown.strip_inline('use `signal()` now'), 'use signal() now')
        spec.equal(markdown.strip_inline('see [docs](http://x)'), 'see docs')
    end)

    spec.it('colors headings and strips the hashes', function()
        local out = markdown.render('## Hello world')
        spec.equal(#out, 1)
        spec.equal(out[1].text, 'Hello world')
        spec.equal(out[1].color, P.heading)
    end)

    spec.it('renders fenced code with a background, fences hidden', function()
        local out = markdown.render('```lua\nlocal x = 1\n```')
        spec.equal(#out, 1)                 -- only the code line; both fences hidden
        spec.equal(out[1].text, 'local x = 1')
        spec.truthy(out[1].bg)
        spec.equal(out[1].color, P.code)
    end)

    spec.it('preserves code indentation and blank lines when wrapping narrow cards', function()
        local view = transcript.new_view({ font_size = 16,
            raygui = { measure_text = function(s) return utf8.len(s) * 10 end } })
        local rows = view:entry_rows({ role = 'assistant',
            text = '```lua\n    中文 =  1\n\n    return 中文\n```' }, 76)
        spec.equal(rows[1].text, 'lua')
        spec.truthy(rows[1].code_header)
        spec.equal(table.concat(rows[1].code_header.lines, '\n'), '    中文 =  1\n\n    return 中文')
        local content = {}
        for i = 2, #rows do content[#content + 1] = rows[i].text end
        spec.equal(table.concat(content), '    中文 =  1    return 中文')
        local blank = false
        for i = 2, #rows do
            if rows[i].text == '' then blank = true; spec.truthy(rows[i].bg) end
            spec.truthy(utf8.len(rows[i].text) <= 6)
        end
        spec.truthy(blank)
    end)

    spec.it('keeps streamed code available for copying before its closing fence', function()
        local rows = markdown.render('```lua\n  local x = 1\n  return x')
        spec.equal(#rows, 2)
        spec.truthy(rows[1].code_start)
        spec.equal(rows[2].code_start, false)
        spec.equal(table.concat(rows[1].code.lines, '\n'), '  local x = 1\n  return x')
        spec.truthy(markdown.render('## 标题')[1].bold)
    end)

    spec.it('colors inline code while keeping bold byte ranges and visible text', function()
        local row = markdown.render('使用 `local x` 和 **粗体 `代码`**')[1]
        spec.equal(row.text, '使用 local x 和 粗体 代码')
        spec.equal(row.text:sub(row.syntax[1].first, row.syntax[1].last), 'local x')
        spec.equal(row.text:sub(row.syntax[2].first, row.syntax[2].last), '代码')
        spec.equal(row.text:sub(row.bold_spans[1].first, row.bold_spans[1].last), '粗体 代码')
        row = markdown.render('`**literal**`')[1]
        spec.equal(row.text, '**literal**')
        spec.equal(#row.bold_spans, 0)
    end)

    spec.it('turns list markers into bullets', function()
        local out = markdown.render('- first\n- second')
        spec.equal(out[1].text, '• first')
        spec.equal(out[2].text, '• second')
        spec.equal(out[1].color, P.bullet)
    end)

    spec.it('keeps horizontal rules on one row when the viewport shrinks', function()
        local view = transcript.new_view({raygui={measure_text=function(s) return utf8.len(s)*10 end}})
        local entry = {role='assistant',text='---'}
        for _, width in ipairs({800, 80, 20, 800}) do
            local rows = view:entry_rows(entry, width)
            spec.equal(#rows, 1)
            spec.truthy(rows[1].hr)
            spec.equal(rows[1].text, '')
        end
        local fenced = markdown.render('```\n---\n```')
        spec.nil_value(fenced[1].hr)
        spec.equal(fenced[1].text, '---')
    end)

    spec.it('keeps table pipes and body text', function()
        local out = markdown.render('| a | b |\nplain line')
        spec.equal(out[1].text, '| a | b |')
        spec.equal(out[1].color, P.table)
        spec.equal(out[2].text, 'plain line')
        spec.equal(out[2].color, P.text)
    end)

    spec.it('wraps table cells into aligned columns and hides separator syntax', function()
        local view = transcript.new_view({raygui={measure_text=function(s) return utf8.len(s)*10 end}})
        local rows = view:entry_rows({role='assistant', text='| 约束 | 应对 |\n| --- | --- |\n| 很长的单元格 | 短 |'}, 112)
        spec.equal(#rows, 3)
        spec.equal(#rows[1].cells, 2)
        spec.equal(rows[1].cells[1], '约束')
        spec.equal(rows[1].table_header, true)
        spec.equal(rows[2].table_header, false)
        spec.equal(rows[2].cells[1], '很长的单')
        spec.equal(rows[3].cells[1], '元格')
        spec.equal(rows[3].cells[2], '')
    end)

    spec.it('keeps bold ranges on UTF-8 boundaries across wrapped rows', function()
        local view = transcript.new_view({raygui={measure_text=function(s) return utf8.len(s)*10 end}})
        local rows = view:entry_rows({role='assistant',text='**中文标题**内容'}, 30)
        spec.equal(rows[1].text, '中文标')
        spec.equal(rows[1].bold_spans[1].first, 1)
        spec.equal(rows[1].bold_spans[1].last, 9)
        spec.equal(rows[2].bold_spans[1].last, 3)
    end)

    spec.it('draws message gaps and blank code rows and copies the unwrapped code', function()
        local rg, copied, painted, rectangles = {}, nil, {}, {}
        for i, key in ipairs({'BUTTON','BORDER_WIDTH','BASE_COLOR_NORMAL','BASE_COLOR_FOCUSED',
            'BASE_COLOR_PRESSED','TEXT_COLOR_NORMAL','TEXT_COLOR_FOCUSED','TEXT_COLOR_PRESSED'}) do rg[key]=i end
        rg.get_style=function() return 0 end
        rg.set_style=function() end
        rg.measure_text=function(s) return utf8.len(s)*10 end
        rg.get_mouse=function() return -100,-100 end
        rg.get_wheel=function() return 0 end
        rg.draw_rectangle=function(_,_,width,_,r,g,b,a) rectangles[#rectangles+1]={width=width,color={r,g,b,a}} end
        rg.begin_scissor=function() end
        rg.end_scissor=function() end
        rg.draw_text=function(value,_,_,_,red) spec.truthy(red); painted[value] = red end
        rg.button=function(_,_,_,_,label) return label == '复制' end
        local view=transcript.new_view({raygui=rg})
        view.on_copy=function(entry) copied=entry.text end
        view:draw({{role='user',text='问题'}, {role='assistant',text='```lua\n  x =  1\n\n```\n\n结束'}},0,0,300,500)
        spec.equal(copied, '  x =  1\n')
        view:invalidate()
        view:draw({{role='tool_result',text='a.lua (1 lines)\n7\tlocal x = "中文"'}},0,0,300,500)
        spec.equal(copied, 'local x = "中文"')
        spec.truthy(painted['7'])
        spec.equal(painted['local'], highlighter.color('keyword', markdown.code_bg)[1])
        spec.equal(painted['"中文"'], highlighter.color('string', markdown.code_bg)[1])
        view:invalidate()
        painted,rectangles={},{}
        local patch='diff --git a/a.lua b/a.lua\n--- a/a.lua\n+++ b/a.lua\n@@ -1 +1 @@\n-local old = 1\n+local new = "中文"'
        view:draw({{role='tool_result',text=patch}},0,0,600,500)
        spec.equal(copied,patch)
        spec.equal(painted['-'],highlighter.color('diff_delete',markdown.code_bg)[1])
        spec.equal(painted['+'],highlighter.color('diff_add',markdown.code_bg)[1])
        spec.equal(painted['local'],highlighter.color('keyword',markdown.code_bg)[1])
        spec.equal(painted['"中文"'],highlighter.color('string',markdown.code_bg)[1])
        local found={}
        for _,rectangle in ipairs(rectangles) do
            for _,kind in ipairs({'diff_add','diff_delete'}) do
                local bg=highlighter.diff_background(kind,markdown.code_bg)
                if rectangle.width>3 and rectangle.color[1]==bg[1] and rectangle.color[2]==bg[2] then found[kind]=true end
            end
        end
        spec.truthy(found.diff_add and found.diff_delete,'draw both tinted backgrounds')
    end)
end)

spec.describe('source highlighting', function()
    local function has(tokens, kind, source, fragment)
        for _, token in ipairs(tokens) do
            if token.kind == kind and source:sub(token.first, token.last) == fragment then return true end
        end
        return false
    end

    spec.it('colors patch headers hunks additions and deletions without confusing hunk contents with file headers', function()
        local s='diff --git a/a.lua b/a.lua\nindex 123..456 100644\n--- a/a.lua\n+++ b/a.lua\n@@ -1,2 +1,2 @@\n---old\n+++new\n return "中文"\n\\ No newline at end of file'
        local t=highlighter.tokenize(s,highlighter.fence('patch'))
        spec.truthy(has(t,'diff_header',s,'--- a/a.lua'))
        spec.truthy(has(t,'diff_header',s,'+++ b/a.lua'))
        spec.truthy(has(t,'diff_hunk',s,'@@ -1,2 +1,2 @@'))
        spec.truthy(has(t,'diff_delete',s,'-'))
        spec.truthy(has(t,'diff_add',s,'+'))
        spec.truthy(has(t,'keyword',s,'return'))
        spec.truthy(has(t,'string',s,'"中文"'))
        spec.truthy(has(t,'comment',s,'\\ No newline at end of file'))
        for i=2,#t do spec.truthy(t[i].first>t[i-1].last) end
        spec.equal(highlighter.language('change.patch').name,'Diff')
    end)

    spec.it('highlights fenced and unlabelled Git patches', function()
        for _,tag in ipairs({'diff','patch',''}) do
            local rows=markdown.render('```'..tag..'\ndiff --git a/a.lua b/a.lua\n@@ -1 +1 @@\n-return 1\n+return 2\n```')
            spec.equal(rows[3].syntax[1].kind,'diff_delete')
            spec.equal(rows[4].syntax[1].kind,'diff_add')
            spec.equal(rows[4].text,'+return 2')
        end
    end)

    spec.it('keeps bare multi-file tool patches copyable and highlights each file header', function()
        local patch='diff --git a/a.lua b/a.lua\n--- a/a.lua\n+++ b/a.lua\n@@ -1 +1 @@\n-old\n+new\n'..
            'diff --git a/b.py b/b.py\n--- a/b.py\n+++ b/b.py\n@@ -1 +1 @@\n-x\n+y'
        local rows=markdown.render_tool('warning: fixture\n'..patch,{})
        spec.nil_value(rows[1].code)
        spec.equal(rows[2].code,rows[#rows].code)
        spec.equal(table.concat(rows[2].code.lines,'\n'),patch)
        spec.equal(rows[10].syntax[1].kind,'diff_header')
        spec.equal(rows[#rows].syntax[1].kind,'diff_add')
    end)

    spec.it('keeps UTF-8 diff colors aligned after wrapping and supports light and dark themes', function()
        local view=transcript.new_view({raygui={measure_text=function(s) return utf8.len(s)*10 end}})
        local patch='diff --git a/a.lua b/a.lua\n@@ -1 +1 @@\n-旧代码中文\n+新代码中文'
        local rows=view:entry_rows({role='tool_result',text=patch},90)
        local added={}
        for _,row in ipairs(rows) do
            if row.diff=='diff_add' then added[#added+1]=row.text end
        end
        spec.equal(table.concat(added),'+新代码中文')
        for _,bg in ipairs({{255,255,255},{0,0,0}}) do
            local add,delete=highlighter.color('diff_add',bg),highlighter.color('diff_delete',bg)
            spec.truthy(add[2]>add[1])
            spec.truthy(delete[1]>delete[2])
            spec.truthy(highlighter.color('diff_header',bg))
            spec.truthy(highlighter.color('diff_hunk',bg))
            local fill=highlighter.diff_background('diff_add',bg)
            spec.truthy(fill[2]>fill[1])
            fill=highlighter.diff_background('diff_delete',bg)
            spec.truthy(fill[1]>fill[2])
        end
    end)

    spec.it('preserves syntax inside changed lines and keeps old and new multiline states separate',function()
        local patch='diff --git a/a.lua b/a.lua\n--- a/a.lua\n+++ b/a.lua\n@@ -1,4 +1,2 @@\n---[[\n-local old = 1\n-]]\n+local value = "中文"\n return value'
        local tokens=highlighter.tokenize(patch,highlighter.fence('diff'))
        spec.truthy(has(tokens,'comment',patch,'local old = 1'))
        spec.truthy(has(tokens,'keyword',patch,'local'))
        spec.truthy(has(tokens,'string',patch,'"中文"'))
        spec.truthy(has(tokens,'keyword',patch,'return'))
        for i=2,#tokens do spec.truthy(tokens[i].first>tokens[i-1].last) end
        local rows=markdown.render_tool(patch,{})
        spec.equal(rows[6].diff,'diff_delete')
        spec.equal(rows[8].diff,'diff_add')
        spec.equal(rows[8].syntax[1].last,1,'only the diff marker has a diff foreground color')
        spec.equal(rows[8].syntax[2].kind,'keyword')
        spec.equal(rows[8].color,markdown.palette.text)
    end)

    spec.it('blends diff rows into all real themes and refreshes cached rows on theme changes',function()
        local handle=assert(io.open('scripts/xagent/gui.lua','rb'))
        local gui=handle:read('*a'); handle:close()
        local first=assert(gui:find('local function unpack_color',1,true))
        local last=assert(gui:find('-- Vertical',first,true))
        local helpers=assert(load(gui:sub(first,last-1)..'\nreturn {unpack_color=unpack_color,shift=shift,mix=mix,luma=luma}'))()
        first=assert(gui:find('local function apply_theme(name)',1,true))
        last=assert(gui:find('local function get_cwd()',first,true))
        local styles,constant={},0
        local rg=setmetatable({},{__index=function(t,key) constant=constant+1; rawset(t,key,constant); return constant end})
        rg.set_style=function(control,property,value)
            styles[control]=styles[control] or {}; styles[control][property]=value
        end
        rg.get_style=function(control,property) return (styles[control] or {})[property] or 0 end
        rg.measure_text=function(s) return utf8.len(s)*10 end
        local view=transcript.new_view({raygui=rg})
        local saved={palette=markdown.palette,bg=markdown.code_bg,cards=transcript.card_colors,
            links=transcript.link_color,roles={}}
        for role,color in pairs(transcript.role_colors) do saved.roles[role]=color end
        local env=setmetatable({raygui=rg,markdown=markdown,transcript=transcript,FONT_SIZE=16,
            S={tabs={{view=view}}},THEME_FILE='unused',
            fs={home=function() return '.' end,mkdirp=function() end,write_file=function() end},
            require=function(name) return dofile('tools/'..name:gsub('%.','/')..'.lua') end}, {__index=_G})
        for key,value in pairs(helpers) do env[key]=value end
        local apply=assert(load(gui:sub(first,last-1)..'\nreturn apply_theme','@theme-preview','t',env))()
        local entry={role='tool_result',text='diff --git a/a.lua b/a.lua\n--- a/a.lua\n+++ b/a.lua\n@@ -1 +1 @@\n-local old = 1\n+local new = "text"'}
        local backgrounds,cards={},{}
        local ok,err=pcall(function()
            local previous
            for _,name in ipairs({'soft','sand','candy','cyber','dark','soft'}) do
                apply(name)
                cards[name]=transcript.card_colors.assistant
                if name=='sand' or name=='candy' then
                    local header,canvas=env.S.header_bg,env.S.view_bg
                    local depth=helpers.luma(canvas)-helpers.luma(header)
                    spec.truthy(depth>0 and depth<24,'slightly darker theme-colored title bar: '..name)
                    if name=='sand' then spec.truthy(header[1]>header[2] and header[2]>header[3])
                    else spec.truthy(header[1]>header[3] and header[3]>header[2]) end
                end
                local rows=view:entry_rows(entry,600)
                spec.truthy(rows~=previous,'theme change must rebuild cached rows: '..name)
                previous=rows
                local base=markdown.code_bg
                for _,row in ipairs(rows) do
                    if row.diff then
                        local changed=false
                        for i=1,3 do
                            spec.truthy(math.abs(row.bg[i]-base[i])<=26,'subtle theme-relative fill: '..name)
                            changed=changed or row.bg[i]~=base[i]
                        end
                        spec.truthy(changed,'diff fill must remain distinguishable')
                        spec.equal(helpers.luma(row.bg)<128,helpers.luma(base)<128,'preserve light/dark syntax palette')
                        spec.equal(row.color,markdown.palette.text)
                        spec.equal(row.syntax[2].kind,'keyword')
                        if row.diff=='diff_add' then backgrounds[name]=table.concat(row.bg,',') end
                    end
                end
            end
            spec.truthy(backgrounds.sand~=backgrounds.soft,'warm and neutral themes retain different backgrounds')
            spec.truthy(backgrounds.dark~=backgrounds.cyber,'neutral and blue dark themes retain different backgrounds')
            spec.equal(table.concat(cards.soft,','),'255,255,255,255','soft retains its white response cards')
            spec.truthy(cards.sand[1]>cards.sand[2] and cards.sand[2]>cards.sand[3],'sand response cards retain a warm tint')
            spec.truthy(cards.candy[1]>cards.candy[3] and cards.candy[3]>cards.candy[2],'candy response cards retain a rose tint')
            spec.truthy(table.concat(cards.sand,',')~=table.concat(cards.soft,','))
            spec.truthy(table.concat(cards.candy,',')~=table.concat(cards.soft,','))
        end)
        markdown.palette,markdown.code_bg=saved.palette,saved.bg
        transcript.card_colors,transcript.link_color=saved.cards,saved.links
        for role,color in pairs(saved.roles) do transcript.role_colors[role]=color end
        assert(ok,err)
    end)

    spec.it('recognizes mobile language paths and fence aliases', function()
        for _, path in ipairs({'a.lua','a.h','a.hpp','a.py','a.java','a.kt','a.go','a.jsx',
            'a.tsx','a.ets','a.html','a.svg','a.md','a.sh','a.cmd','Makefile','a.mk'}) do
            spec.truthy(highlighter.language(path), path)
        end
        spec.equal(highlighter.language('C:\\src\\a.lua (outline)').name, 'Lua')
        spec.equal(highlighter.fence('python3 title=x').name, 'Python')
        spec.equal(highlighter.fence('{.cpp}').name, 'C++')
        spec.equal(highlighter.language('a.unknown'), nil)
    end)

    spec.it('lexes keywords strings numbers functions and multiline Lua comments', function()
        local s = 'local x = 42\nprint("中文 -- text") --[=[\nreturn 9\n]=]\nreturn x'
        local t = highlighter.tokenize(s, highlighter.fence('lua'))
        spec.truthy(has(t, 'keyword', s, 'local'))
        spec.truthy(has(t, 'number', s, '42'))
        spec.truthy(has(t, 'string', s, '"中文 -- text"'))
        spec.truthy(has(t, 'comment', s, '--[=[\nreturn 9\n]=]'))
        spec.truthy(has(t, 'keyword', s, 'return'))
        for i = 2, #t do spec.truthy(t[i].first > t[i-1].last) end
    end)

    spec.it('keeps triple and raw strings across lines', function()
        local s = 'x = """one\nreturn 1\n"""\nreturn x'
        spec.truthy(has(highlighter.tokenize(s, highlighter.fence('py')), 'string', s, '"""one\nreturn 1\n"""'))
        s = 'var x = `a\\`\nreturn x'
        spec.truthy(has(highlighter.tokenize(s, highlighter.fence('go')), 'string', s, '`a\\`'))
    end)

    spec.it('highlights embedded JavaScript and Markdown fenced source', function()
        local s = '<script>const x = 42;</script>'
        spec.truthy(has(highlighter.tokenize(s, highlighter.fence('html')), 'keyword', s, 'const'))
        s = '# heading\n```lua\nlocal x = 1\n```\nUse `code`'
        local tokens = highlighter.tokenize(s, highlighter.fence('md'))
        spec.truthy(has(tokens, 'keyword', s, 'local'))
        spec.truthy(has(tokens, 'string', s, '`code`'))
        for i = 2, #tokens do spec.truthy(tokens[i].first > tokens[i-1].last) end
    end)

    spec.it('colors markup shell variables and batch comments', function()
        local s = '<!-- note --><b title="中文">ok</b>'
        local t = highlighter.tokenize(s, highlighter.fence('html'))
        spec.truthy(has(t, 'comment', s, '<!-- note -->'))
        spec.truthy(has(t, 'tag', s, '<b'))
        spec.truthy(has(t, 'attribute', s, 'title'))
        s = 'echo ${HOME}'
        spec.truthy(has(highlighter.tokenize(s, highlighter.fence('sh')), 'constant', s, '${HOME}'))
        s = '@REM note\nIF x EQU y echo %PATH%'
        t = highlighter.tokenize(s, highlighter.fence('cmd'))
        spec.truthy(has(t, 'comment', s, '@REM note'))
        spec.truthy(has(t, 'keyword', s, 'IF'))
        spec.truthy(has(t, 'constant', s, '%PATH%'))
    end)

    spec.it('leaves unknown and oversized code literal and selects readable palettes', function()
        spec.equal(#highlighter.tokenize('return 1', nil), 0)
        spec.equal(#highlighter.tokenize(string.rep('x', 200001), highlighter.fence('lua')), 0)
        spec.truthy(highlighter.color('keyword', {255,255,255})[1] < highlighter.color('keyword', {0,0,0})[1])
        local nested = string.rep('```md\n', 100) .. 'text'
        spec.truthy(type(highlighter.tokenize(nested, highlighter.fence('md'))) == 'table')
    end)

    spec.it('highlights fenced code across lines without treating embedded fences as closers', function()
        local rows = markdown.render('~~~~lua\n--[[\nreturn x\n]]\n```\nreturn 1\n~~~~')
        spec.equal(rows[2].syntax[1].kind, 'comment')
        spec.equal(rows[4].text, '```')
        spec.equal(rows[5].syntax[1].kind, 'keyword')
    end)

    spec.it('recognizes CodeExplore listings and retains elisions and following prose', function()
        local rows = markdown.render_tool('Source below is verbatim with line numbers\n\n## src/a.lua\n10\tlocal x = 1\n\t... (omitted)\n12\treturn x\n\n## Callers / callees\nnone', {})
        local listed = {}
        for _, row in ipairs(rows) do if row.code then listed[#listed+1] = row end end
        spec.equal(#listed, 3)
        spec.equal(listed[1].code.title, 'src/a.lua')
        spec.equal(listed[1].number, '10')
        spec.equal(listed[2].number, '')
        spec.equal(listed[3].syntax[1].kind, 'keyword')
        spec.equal(rows[#rows].text, 'none')
    end)

    spec.it('recognizes Read ranges and preserves empty results and footers', function()
        local rows = markdown.render_tool('C:\\src\\a.py (lines 8-9 of 20)\n 8\tdef f():\n 9\t    return "中文"\n\n[Showing lines 8-9]', {})
        spec.equal(rows[1].number, '8')
        spec.equal(rows[2].text, '    return "中文"')
        spec.equal(rows[#rows].text, '[Showing lines 8-9]')
        rows = markdown.render_tool('a.lua (0 lines)\n(empty file)', {})
        spec.equal(rows[1].text, 'a.lua (0 lines)')
        spec.equal(rows[2].text, '(empty file)')
    end)

    spec.it('isolates unrelated Grep lines and switches files including Windows paths', function()
        local rows = markdown.render_tool('C:\\src\\a.c:3:/* open\nC:\\src\\a.c:90:return 1;\na.py:2:return 2', {})
        spec.equal(rows[1].number, '3')
        spec.equal(rows[2].syntax[1].kind, 'keyword')
        spec.equal(rows[3].code.title, 'a.py')
        spec.truthy(rows[3].code_start)
    end)

    spec.it('keeps unsupported tool output and user Markdown literal', function()
        local s = '## not a listing\na.xyz:2:**value**'
        local rows = markdown.render_tool(s, {})
        spec.equal(rows[1].text, '## not a listing')
        spec.equal(rows[2].text, 'a.xyz:2:**value**')
        local view = transcript.new_view({raygui={}})
        spec.equal(view:logical_lines({role='user',text='**literal**'})[1].text, '**literal**')
    end)

    spec.it('keeps tab and UTF-8 spans aligned after wrapping with a line-number gutter', function()
        local view = transcript.new_view({raygui={measure_text=function(s) return utf8.len(s)*10 end}})
        local rows = view:entry_rows({role='tool_result',text='a.lua (1 lines)\n1\t\tlocal s = "中文"'}, 150)
        local combined, colored, count = {}, {}, 0
        for i = 2, #rows do
            local row = rows[i]
            combined[#combined+1] = row.text
            if row.number then count = count + 1 end
            for _, span in ipairs(row.syntax) do
                local value = row.text:sub(span.first, span.last)
                spec.truthy(utf8.len(value))
                if span.kind == 'string' then colored[#colored+1] = value end
            end
        end
        spec.equal(table.concat(combined), '    local s = "中文"')
        spec.equal(table.concat(colored), '"中文"')
        spec.equal(count, 1)
    end)
end)

spec.describe('text.valid_utf8', function()
    local FFFD = '\239\191\189'

    spec.it('leaves valid UTF-8 untouched', function()
        spec.equal(text.valid_utf8('hello 世界 ✅'), 'hello 世界 ✅')
    end)

    spec.it('replaces a stray high byte with U+FFFD', function()
        spec.equal(text.valid_utf8('a\255b'), 'a' .. FFFD .. 'b')
    end)

    spec.it('replaces an incomplete trailing multibyte sequence', function()
        -- 0xE4 0xB8 starts a 3-byte char but is missing its 3rd byte
        spec.equal(text.valid_utf8('x\228\184'), 'x' .. FFFD .. FFFD)
    end)

    spec.it('result is round-trippable through json_pack (no nil body)', function()
        local xutils = require('xutils')
        local body = xutils.json_pack({ s = text.valid_utf8('bad\255bytes') })
        spec.truthy(body and #body > 0, 'json_pack produced a non-empty body')
    end)
end)

spec.describe('text.head_tail', function()
    spec.it('returns short input unchanged', function()
        spec.equal(text.head_tail('abc', 10, 10), 'abc')
    end)

    spec.it('keeps both ends on line boundaries and counts the gap', function()
        local lines = {}
        for i = 1, 200 do lines[i] = string.format('line %03d', i) end
        local s = table.concat(lines, '\n')
        local out = text.head_tail(s, 100, 100)
        spec.truthy(out:sub(1, 8) == 'line 001', 'head kept')
        spec.truthy(out:sub(-8) == 'line 200', 'tail kept')
        spec.truthy(not out:find('line 100', 1, true), 'middle dropped')
        spec.contains(out, 'bytes omitted')
        for row in out:gmatch('[^\n]+') do
            spec.truthy(row:match('^line %d%d%d$') or row:match('^%.%.%.%[%d+ bytes omitted%]%.%.%.$'),
                'no partial line: ' .. row)
        end
    end)

    spec.it('never splits a UTF-8 sequence', function()
        local s = string.rep('中', 100)          -- 3 bytes each, no newlines
        local out = text.head_tail(s, 10, 10)
        spec.equal(text.valid_utf8(out), out)
    end)
end)

spec.describe('built-in tool schemas', function()
    spec.it('describes Read and Write results to providers', function()
        local registry = require('xagent.tools.registry')
        for _, name in ipairs({ 'read', 'write' }) do
            local tool = require('xagent.tools.' .. name)
            registry.register(tool)
            local params = registry.to_api_params()
            registry.unregister(tool.name)
            local schema = tool.output_schema
            local result = tool.call({})
            spec.equal(type(result.content), schema.properties.content.type)
            spec.equal(type(result.is_error), schema.properties.is_error.type)
            spec.contains(result.content, 'Error:')
            spec.contains(params[#params].description, schema.description)
            spec.nil_value(params[#params].output_schema)
        end
    end)

    spec.it('declares closed objects and the supported parameter bounds', function()
        local read = require('xagent.tools.read').input_schema
        local fetch = require('xagent.tools.web_fetch').input_schema
        local skill = require('xagent.tools.skill').input_schema
        local todo = require('xagent.tools.todo_write').tool.input_schema
        for _, schema in ipairs({ read, fetch, skill, todo, todo.properties.todos.items }) do
            spec.equal(schema.additionalProperties, false)
        end
        for _, key in ipairs({ 'offset', 'limit' }) do
            spec.equal(read.properties[key].type, 'integer')
            spec.equal(read.properties[key].minimum, 1)
        end
        spec.equal(fetch.properties.offset.minimum, 0)
        spec.equal(skill.properties.skill.pattern, '^[a-zA-Z0-9_-]+$')
        spec.equal(table.concat(todo.properties.todos.items.properties.status.enum, ','),
            'pending,in_progress,completed')
    end)

    spec.it('rejects invalid todo statuses without replacing the existing list', function()
        local todo = require('xagent.tools.todo_write')
        todo.tool.call({ todos = { { content = 'First task' } } })
        spec.equal(todo.current()[1].status, 'pending')
        local result = todo.tool.call({ todos = { { content = 'Second task', status = 'done' } } })
        spec.equal(result.is_error, true)
        spec.equal(todo.current()[1].content, 'First task')
    end)
end)

spec.describe('Read tool', function()
    local read = require('xagent.tools.read')
    local tmp = (os.getenv('TEMP') or os.getenv('TMPDIR') or '.') .. '/xagent_read_spec.txt'
    local function write_lines(n, width)
        local rows = {}
        for i = 1, n do
            local r = 'row' .. i
            rows[i] = r .. string.rep(' ', (width or 0) - #r)
        end
        local f = assert(io.open(tmp, 'wb')); f:write(table.concat(rows, '\n')); f:close()
    end

    spec.it('reads a small file whole with no continuation footer', function()
        write_lines(5)
        local r = read.call({ file_path = tmp })
        spec.contains(r.content, '(5 lines)')
        spec.contains(r.content, 'row5')
        spec.truthy(not r.content:find('Call Read with offset', 1, true))
    end)

    spec.it('defaults to 2000 lines and names the next offset', function()
        write_lines(2500)
        local r = read.call({ file_path = tmp })
        spec.contains(r.content, 'row2000')
        spec.truthy(not r.content:find('row2001', 1, true), 'stops at the default limit')
        spec.contains(r.content, 'Call Read with offset=2001')
    end)

    spec.it('caps the window at ~50KB on a whole line, even with an explicit limit', function()
        write_lines(2000, 100)                    -- ~200KB
        local r = read.call({ file_path = tmp, limit = 2000 })
        spec.truthy(#r.content < 52000, 'got ' .. #r.content .. ' bytes')
        local next_off = tonumber(r.content:match('offset=(%d+) to continue'))
        spec.truthy(next_off and next_off > 1, 'footer gives the next offset')
        spec.contains(r.content, 'cut at ~50KB')
        spec.contains(r.content, 'row' .. (next_off - 1))
    end)

    spec.it('honors an explicit offset and reports past-the-end reads', function()
        write_lines(10)
        spec.contains(read.call({ file_path = tmp, offset = 8 }).content, 'row10')
        spec.contains(read.call({ file_path = tmp, offset = 50 }).content, 'past the end')
        os.remove(tmp)
    end)
end)

spec.describe('file tools without a shell', function()
    local utils = require('xutils')
    local root = ((os.getenv('TEMP') or os.getenv('TMPDIR') or '.'):gsub('\\', '/')) .. '/xagent_file_ops_spec'
    utils.rmtree(root); assert(utils.mkdir_p(root))
    local ctx = { cwd = root }
    local by = {}
    for _, t in ipairs(require('xagent.tools.file_ops').tools()) do by[t.name] = t end
    local function call(name, input) return by[name].call(input, ctx) end

    spec.it('Write creates missing parent directories', function()
        local r = require('xagent.tools.write').call({ file_path = 'a/b/note.txt', content = '你好' }, ctx)
        spec.truthy(not r.is_error, r.content)
        local f = assert(io.open(root .. '/a/b/note.txt', 'rb')); spec.equal(f:read('a'), '你好'); f:close()
    end)

    spec.it('FileInfo reports type and size, and missing paths', function()
        local info = utils.json_unpack(call('FileInfo', { path = 'a/b/note.txt' }).content)
        spec.equal(info.type, 'file'); spec.equal(info.size, 6)
        spec.equal(utils.json_unpack(call('FileInfo', { path = 'nope' }).content).exists, false)
        spec.truthy(by.FileInfo.is_read_only() and not by.CopyFile.is_read_only())
    end)

    spec.it('copies and moves without overwriting', function()
        spec.truthy(not call('CopyFile', { source = 'a/b/note.txt', destination = 'c/copy.txt' }).is_error)
        local r = call('CopyFile', { source = 'a/b/note.txt', destination = 'c/copy.txt' })
        spec.truthy(r.is_error); spec.contains(r.content, 'Destination exists')
        spec.truthy(not call('MovePath', { source = 'c/copy.txt', destination = 'd/moved.txt' }).is_error)
        spec.equal(utils.json_unpack(call('FileInfo', { path = 'c/copy.txt' }).content).exists, false)
        r = call('MovePath', { source = 'a', destination = 'a/inner' })
        spec.truthy(r.is_error); spec.contains(r.content, 'into itself')
    end)

    spec.it('guards parent traversal, the root and non-recursive tree deletes', function()
        spec.contains(call('FileInfo', { path = '../x' }).content, 'Parent traversal')
        spec.contains(call('DeletePath', { path = '.' }).content, 'workspace root')
        spec.truthy(call('DeletePath', { path = 'a' }).is_error)
        spec.truthy(not call('DeletePath', { path = 'a', recursive = true }).is_error)
        spec.equal(utils.json_unpack(call('FileInfo', { path = 'a' }).content).exists, false)
        spec.truthy(not call('MakeDirectory', { path = 'e/f' }).is_error)
        spec.equal(utils.json_unpack(call('FileInfo', { path = 'e/f' }).content).type, 'directory')
        utils.rmtree(root)
    end)
end)

spec.describe('tools_run tool_guard', function()
    local tools_run = require('xagent.core.tools_run')
    local registry = require('xagent.tools.registry')
    local calls = 0
    registry.register({ name = 'GuardProbe', input_schema = { type = 'object' },
        is_read_only = function() return true end,
        call = function() calls = calls + 1; return { content = 'ran' } end })

    spec.it('blocks a call with an error result and reports finished ones', function()
        local seen = {}
        local guard = { begin = function() seen[#seen + 1] = 'begin' end,
            check = function(name) if calls > 0 then return 'blocked: ' .. name end end,
            finish = function(name) seen[#seen + 1] = 'finish ' .. name end }
        local blocks = { { type = 'tool_use', id = '1', name = 'GuardProbe', input = {} },
            { type = 'tool_use', id = '2', name = 'GuardProbe', input = {} } }
        local results = tools_run.run(blocks, { tool_guard = guard })
        spec.equal(calls, 1)
        spec.equal(results[1].content, 'ran')
        spec.equal(results[2].is_error, true); spec.equal(results[2].content, 'blocked: GuardProbe')
        spec.equal(table.concat(seen, ','), 'begin,finish GuardProbe')
        registry.unregister('GuardProbe')
    end)
end)

return {
    __init = function()
        local failed = spec.finish()
        if failed > 0 then os.exit(1) end
        xthread.stop(0)
    end,
}
