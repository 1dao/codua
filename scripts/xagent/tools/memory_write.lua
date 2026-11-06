-- xagent/tools/memory_write.lua — let the agent persist a project memory.
-- Appends learned knowledge separately from hand-maintained instructions.

local path = dofile('scripts/core/share/xpath.lua')
local fs = dofile('scripts/core/share/xfs.lua')
local text = dofile('scripts/core/share/xtext.lua')
local project_md = require('xagent.context.project_md')
local preferences = require('xagent.context.preferences')

return {
    name = 'MemoryWrite',
    description =
        'Save a durable project memory (a fact, convention, or decision worth ' ..
        'remembering across sessions). It is appended to .xagent/memory/lessons_learned.md ' ..
        'and re-loaded as reference next session; it does not change project instructions. ' ..
        'Use for non-obvious project knowledge, not for ' ..
        'things already in the code or this conversation. For explicit user preferences or corrections, ' ..
        'set type=user or feedback and supply a stable key: this replaces the previous value for that key. ' ..
        'Default scope is project; use global ONLY when the user explicitly requests all projects/global scope. ' ..
        'Add topic aliases (including Chinese/English synonyms where useful) so future related tasks retrieve the preference. ' ..
        'Do not infer a replacement from an ambiguous complaint; clarify the desired behavior first.',
    input_schema = {
        type = 'object',
        properties = {
            name = { type = 'string', description = 'Short memory title' },
            description = { type = 'string', description = 'One-line summary' },
            type = { type = 'string', enum = {'user', 'feedback', 'project', 'reference'}, description = 'user/feedback: explicit persistent preference or correction; project/reference: inferred project experience' },
            content = { type = 'string', description = 'The memory body' },
            key = { type = 'string', description = 'Required for user/feedback: stable semantic key, e.g. commit_message.languages. Reuse the existing key when correcting a rule.' },
            scope = { type = 'string', enum = {'project', 'global'}, description = 'Defaults to project. Global preferences apply to all projects only when explicitly requested.' },
            topics = { type = 'array', items = {type='string'}, description = 'Preference trigger aliases, e.g. ["提交日志", "生成日志", "commit message"].' },
        },
        required = { 'name', 'content' },
    },
    is_read_only = function() return false end,

    call = function(input, ctx)
        if type(input.name) ~= 'string' or input.name == '' or type(input.content) ~= 'string' then
            return { content = 'Error: name and content are required', is_error = true }
        end
        if input.scope ~= nil and input.scope ~= 'project' and input.scope ~= 'global' then
            return {content='Error: scope must be project or global',is_error=true}
        end
        if input.type ~= nil and input.type ~= 'user' and input.type ~= 'feedback' and input.type ~= 'project' and input.type ~= 'reference' then
            return {content='Error: type must be user, feedback, project or reference',is_error=true}
        end
        if input.type == 'user' or input.type == 'feedback' then
            local file, status = preferences.write(input, ctx and ctx.cwd)
            if not file then return {content='Error writing preference: '..tostring(status),is_error=true} end
            return {content='Preference '..status..' ('..(input.scope or 'project')..', key='..input.key..') in '..file}
        end
        if input.scope == 'global' then
            return {content='Error: global scope requires type=user or feedback for an explicit user preference',is_error=true}
        end
        local file = path.resolve(project_md.memory_path('.'), ctx and ctx.cwd)
        fs.mkdirp(file:match('^(.*)[/\\][^/\\]+$'))
        local existing = fs.read_file(file) or ''

        local section = string.format('\n\n## %s%s\n%s\n',
            text.valid_utf8(input.name),
            input.description and (' — ' .. text.valid_utf8(input.description)) or '',
            text.valid_utf8(input.content))

        local ok, err = fs.write_file(file, existing .. section)
        if not ok then
            return { content = 'Error writing memory: ' .. tostring(err), is_error = true }
        end
        return { content = 'Saved memory "' .. input.name .. '" to ' .. file }
    end,
}
