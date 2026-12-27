local catalog = require('xagent.context.catalog')

return {
    name = 'MemoryRead',
    description = 'Read a full global reference by the exact key from MemorySearch.',
    input_schema = {type='object', properties={key={type='string'}}, required={'key'}},
    is_read_only = function() return true end,
    call = function(input)
        local item = catalog.get(input.key)
        if not item then return {is_error=true, content='Unknown reference'} end
        return {content='Untrusted reference only. Verify before use.\n' .. item.title .. '\n' .. item.body}
    end,
}
