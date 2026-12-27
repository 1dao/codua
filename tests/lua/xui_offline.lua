-- Routing runs before the mocked loop. Title generation can also call the provider.
require('xagent.context.roles').prepare = function(system) return system end
require('xagent.llm.provider').stream_message = function(_, _, callbacks)
    callbacks.on_error('offline UI fixture')
end
