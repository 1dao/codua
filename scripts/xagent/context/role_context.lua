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
        local blocks = {}
        if type(message.content) == 'string' then
            if message.content:find('%S') then
                blocks[1] = {type='text', text=message.content}
            end
        else
            for _, block in ipairs(message.content or {}) do
                if block.type == 'image' or (block.type == 'text'
                    and (block.text or ''):find('%S')
                    and not block.text:find('^<system%-reminder>')) then
                    blocks[#blocks + 1] = block
                end
            end
        end
        -- Removing a tool exchange can expose consecutive turns from one speaker.
        -- Only merge the projected blocks; coding still needs the original turns.
        if #blocks > 0 then
            local last = result[#result]
            if last and last.role == message.role then
                local dest = last.content
                local first = 1
                if dest[#dest].type == 'text' and blocks[1].type == 'text' then
                    dest[#dest] = {type='text', text=dest[#dest].text .. '\n\n' .. blocks[1].text}
                    first = 2
                end
                table.move(blocks, first, #blocks, #dest + 1, dest)
            else
                result[#result + 1] = {role=message.role, content=blocks}
            end
        end
    end
    return result
end

return M
