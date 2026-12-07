-- xagent/tools/registry.lua — the tool registry.
--
-- A tool is a plain table:
--   { name, description, input_schema, output_schema (optional JSON Schema),
--     is_read_only = function() -> bool,
--     is_concurrency_safe = function(input) -> bool,   (optional)
--     call = function(input, ctx) -> { content = <string>, is_error = <bool?> } }

local function new()
    local M = {}

    local tools = {}        -- name -> tool
    local order = {}        -- registration order (stable api list)

    function M.register(tool)
        assert(type(tool) == 'table' and type(tool.name) == 'string', 'register: bad tool')
        assert(type(tool.call) == 'function', 'register: tool.call required')
        if not tools[tool.name] then order[#order + 1] = tool.name end
        tools[tool.name] = tool
        return tool
    end

    -- Drop a tool (MCP reload retires the previous server's tools). No-op if absent.
    function M.unregister(name)
        if not tools[name] then return end
        tools[name] = nil
        for i, n in ipairs(order) do
            if n == name then table.remove(order, i); break end
        end
    end

    function M.find(name)
        return tools[name]
    end

    function M.all()
        local list = {}
        for _, name in ipairs(order) do list[#list + 1] = tools[name] end
        return list
    end

    -- Build the tool descriptors consumed by the provider codecs.
    function M.to_api_params()
        local params = {}
        for _, name in ipairs(order) do
            local t = tools[name]
            local description = t.description
            -- Function tool declarations have no output schema field across our
            -- providers. Expose the return format through the tool description.
            if t.output_schema and t.output_schema.description then
                description = (description and description .. '\n' or '') .. t.output_schema.description
            end
            params[#params + 1] = {
                name = t.name,
                description = description,
                input_schema = t.input_schema,
                strict = t.strict,
            }
        end
        return params
    end

    return M
end

local M = new()
M.new = new
return M
