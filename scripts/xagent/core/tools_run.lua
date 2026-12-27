-- xagent/core/tools_run.lua — execute an assistant turn's tool_use blocks.
--
-- M1 slice: serial execution, auto-allow permissions (headless). Builds the
-- tool_result blocks in the SAME order as the tool_use blocks (the API requires
-- strict pairing). Permission/hooks/concurrency land in later milestones.

local registry = require('xagent.tools.registry')
local text = dofile('scripts/core/share/xtext.lua')

local M = {}

local function is_read_only(tool)
    if tool and type(tool.is_read_only) == 'function' then
        local ok, v = pcall(tool.is_read_only)
        return ok and v == true
    end
    return false
end

-- content_blocks: the assistant message's content array.
-- ctx: tool context ({ cwd, ... }).
-- on_event: optional fn(event) for UI/headless surfacing.
-- Returns an array of tool_result blocks (user-message content).
function M.run(content_blocks, ctx, on_event, should_stop, web_state, vision_disabled)
    local function emit(ev) if on_event then on_event(ev) end end
    local results, images = {}, {}
    local lookup = ctx and ctx.tool_registry or registry
    local guard = ctx and ctx.tool_guard
    if guard then guard.begin() end

    for _, block in ipairs(content_blocks) do
        if block.type == 'tool_use' then
            local input = block.input or {}
            local denied = ctx and ctx.allowed_tools and not ctx.allowed_tools[block.name]
            local tool = not denied and lookup.find(block.name)
            if block.name == 'WebFetch' and tool and tool.route_search then
                input = tool.route_search(input, web_state)
            end
            emit({ type = 'tool_use', id = block.id, name = block.name, input = input })

            local res
            local blocked = denied and 'Tool unavailable for the current role. Switch to /role coding for workspace tools.'
                or (guard and guard.check(block.name))
            if should_stop and should_stop() then
                res = { content = 'Error: task cancelled by the user; tool was not executed.', is_error = true }
            elseif blocked then
                res = { content = blocked, is_error = true }
            elseif block.name == 'WebFetch' and vision_disabled and type(input) == 'table'
                and input.view_image == true then
                res = {content = 'Image input unavailable for this model. Use text sources.', is_error = true}
            elseif type(input) == 'table' and input._error ~= nil and input._raw ~= nil then
                -- The streamed tool arguments did not arrive as valid JSON, so we
                -- never got real fields. Surface the actual parse error (with the
                -- byte position) so the model can fix its arguments — NOT a
                -- misleading "<field> is required" that it just retries forever.
                res = { content = 'Error: tool arguments were not valid JSON ('
                    .. tostring(input._error) .. '). Arguments must be a single '
                    .. 'valid JSON object; re-send this tool call.', is_error = true }
            elseif not tool then
                res = { content = 'Error: unknown tool "' .. tostring(block.name) .. '"', is_error = true }
            elseif ctx and ctx.confirm and not is_read_only(tool)
                   and ctx.confirm({ name = block.name, input = input }) == false then
                -- "ask" mode: the user denied this state-changing tool. Read-only
                -- tools and "write" mode (no ctx.confirm) skip the prompt entirely.
                res = { content = 'Error: 用户拒绝执行该工具调用（询问模式）', is_error = true }
            else
                -- auto-allow all tools when "write" mode.
                local ok, r
                if should_stop and should_stop() then
                    ok, r = true, { content = 'Error: task cancelled by the user; tool was not executed.', is_error = true }
                elseif (block.name == 'WebFetch' or block.name == 'WebSearch') and web_state then
                    ok, r = pcall(tool.call, input, ctx, web_state)
                else
                    ok, r = pcall(tool.call, input, ctx)
                end
                if ok and type(r) == 'table' then
                    res = r
                elseif ok then
                    res = { content = tostring(r), is_error = false }
                else
                    res = { content = 'Error: ' .. tostring(r), is_error = true }
                end
            end

            -- Tool output can contain arbitrary bytes (file contents, command
            -- output). Force valid UTF-8 before it enters the message history,
            -- or the next request's json_pack returns nil → empty body → 400.
            if type(res.content) == 'string' then
                res.content = text.valid_utf8(res.content)
            end

            if guard and not blocked then guard.finish(block.name) end
            if block.name == 'WebFetch' and res.image then
                images[#images + 1] = res.image
                res.content = res.content .. ' (image ' .. #images .. ')'
                res.image = nil
            end
            emit({ type = 'tool_result', id = block.id, name = block.name, result = res })

            -- Conditional skills: a touched file may promote a paths-gated skill
            -- (visible from the next turn). Best-effort — never break a tool turn.
            pcall(function()
                require('xagent.skills').note_tool_use(block.name, input, ctx and ctx.cwd)
            end)

            results[#results + 1] = {
                type = 'tool_result',
                tool_use_id = block.id,
                content = res.content,
                is_error = res.is_error or nil,
            }
        end
    end

    -- Keep all tool results contiguous, then reuse the normal user image path
    -- for provider conversion, token accounting and session persistence.
    for _, image in ipairs(images) do results[#results + 1] = image end
    return results
end

return M
