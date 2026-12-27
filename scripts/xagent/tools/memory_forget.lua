local catalog = require('xagent.context.catalog')

return {
    name = 'MemoryForget',
    description = 'Delete one global reference by its exact key only on explicit user request. Does not delete preferences or repositories.',
    input_schema = {type='object', properties={key={type='string'}}, required={'key'}},
    is_read_only = function() return false end,
    call = function(input)
        local ok, err = catalog.update(input.key)
        if not ok then return {is_error=true, content=tostring(err)} end
        return {content='Forgot global reference ' .. input.key}
    end,
}
