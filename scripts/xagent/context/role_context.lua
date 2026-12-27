-- Only host code chooses capabilities. Generated role files supply prose, never permissions.
local M = {}
local text_only = {translator=true, writer=true, proofreader=true, editor=true, copywriter=true}
local web = {WebSearch=true, WebFetch=true, AskUserQuestion=true}

function M.tools(role, tools)
    if not role or role.id == 'coding' then return tools end
    local selected, allowed = {}, {}
    if not text_only[role.id] then
        for _, tool in ipairs(tools or {}) do
            if web[tool.name] or (role.id == 'general' and tool.name == 'MemoryWrite') then
                selected[#selected + 1] = tool
                allowed[tool.name] = true
            end
        end
    end
    return selected, allowed
end

function M.system(role, base, cwd, query, cfg)
    local memory = require('xagent.context.memory')
    if not role or role.id == 'coding' then return memory.prepare(base, cwd, query, cfg) end
    if role.id == 'general' then
        local ok, preferences = pcall(memory.retrieve_preferences, cwd, query, {max_bytes=2048})
        if ok and preferences then return base .. '\n\n' .. preferences end
    end
    return base
end

-- Project previous turns to conversational content. New tool exchanges in this
-- turn remain paired in the working copy until the turn finishes.
function M.history(messages)
    local result = {}
    for _, message in ipairs(messages) do
        if type(message.content) == 'string' then
            result[#result + 1] = message
        else
            local blocks = {}
            for _, block in ipairs(message.content or {}) do
                if block.type == 'image' or (block.type == 'text'
                    and not (block.text or ''):find('^<system%-reminder>')) then
                    blocks[#blocks + 1] = block
                end
            end
            if #blocks > 0 then result[#result + 1] = {role=message.role, content=blocks} end
        end
    end
    return result
end

return M
