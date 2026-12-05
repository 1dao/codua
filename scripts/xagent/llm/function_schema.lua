-- Shared by the OpenAI wire formats. Registry schemas keep their native
-- optional fields so other providers can use them as declared.
local xutils = require('xutils')
local M = {}
local types = { object = true, array = true, string = true, boolean = true, integer = true, number = true }

function M.supports_strict(cfg, model)
    if cfg.strict_tools ~= nil then return cfg.strict_tools == true end
    if tostring(model or cfg.model or ''):match('^ft:') then return false end
    local host = (cfg.base_url or 'https://api.openai.com'):lower():match('^https://([^/:?#]+)')
    return cfg.auth_type == 'chatgpt' or host == 'api.openai.com'
end

local function strict_schema(schema, optional)
    if type(schema) ~= 'table' or not types[schema.type] then return nil end
    local out = {}
    for key, value in pairs(schema) do out[key] = value end
    if schema.type == 'object' then
        if schema.additionalProperties ~= false or type(schema.properties) ~= 'table' then return nil end
        local required = {}
        for _, key in ipairs(schema.required or {}) do
            if schema.properties[key] == nil then return nil end
            required[key] = true
        end
        out.properties = {}
        out.required = setmetatable({}, xutils.json_array_mt)
        out.additionalProperties = false
        for key, property in pairs(schema.properties or {}) do
            out.properties[key] = strict_schema(property, not required[key])
            if not out.properties[key] then return nil end
            out.required[#out.required + 1] = key
        end
        table.sort(out.required)
    elseif schema.type == 'array' then
        out.items = strict_schema(schema.items)
        if not out.items then return nil end
    end
    if optional then
        -- anyOf preserves all constraints, including an optional enum.
        return { anyOf = { out, { type = 'null' } }, description = schema.description }
    end
    return out
end

function M.parameters(tool, supports_strict)
    local schema = tool.input_schema or {
        type = 'object',
        properties = {},
        required = setmetatable({}, xutils.json_array_mt),
        additionalProperties = false,
    }
    if supports_strict and tool.strict == true and type(schema) == 'table' and schema.type == 'object' then
        local projected = strict_schema(schema)
        if projected then return projected, true end
    end
    return schema, false
end

return M
