-- xagent/mcp/registry.lua — in-memory map of MCP servers and their bridged tools.
--
-- bootstrap.lua fills this as it connects each server; the `/mcp` status surface
-- and the ListMcpResources/ReadMcpResource tools read it to find live clients.
-- Pull-based and dependency-free — no event wiring needed.

local function new()
    local M = {}

    local entries = {}      -- name -> { connection = <client>, tools = { <tool> } }
    local order = {}        -- registration order (stable listing)

    function M.set(name, connection, tools)
        if not entries[name] then order[#order + 1] = name end
        entries[name] = { connection = connection, tools = tools or {} }
    end

    function M.get(name)
        return entries[name]
    end

    -- All entries in registration order: { { connection, tools }, ... }.
    function M.all()
        local list = {}
        for _, n in ipairs(order) do
            if entries[n] then list[#list + 1] = entries[n] end
        end
        return list
    end

    -- Just the client objects (any status), in registration order.
    function M.connections()
        local list = {}
        for _, n in ipairs(order) do
            if entries[n] then list[#list + 1] = entries[n].connection end
        end
        return list
    end

    -- Only the successfully connected clients.
    function M.connected()
        local list = {}
        for _, c in ipairs(M.connections()) do
            if c.status == 'connected' then list[#list + 1] = c end
        end
        return list
    end

    -- Usage instructions of the connected servers that sent any, in registration
    -- order: { { name = <server>, text = <instructions> }, ... }.
    function M.instructions()
        local list = {}
        for _, c in ipairs(M.connected()) do
            if type(c.instructions) == 'string' and c.instructions ~= '' then
                list[#list + 1] = { name = c.name, text = c.instructions }
            end
        end
        return list
    end

    function M.clear()
        entries = {}
        order = {}
    end

    return M
end

local M = new()
M.new = new
return M
