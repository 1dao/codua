-- Fail the build before installing a runtime missing Codua's native modules.
package.path = 'scripts/?.lua;' .. package.path
assert(type(xproc) == 'table' and type(xproc.spawn) == 'function', 'native xproc is required')
assert(debug.getinfo(xproc.spawn).what == 'C', 'xproc.spawn must be native C')
assert(type(xscan) == 'table' and type(xscan.lang) == 'function', 'native xscan is required')
assert(debug.getinfo(xscan.lang).what == 'C', 'xscan.lang must be native C')
assert(require('xagent.codeindex.xscan') == xscan,
    'CodeExplore must use native xscan; unset XSCAN_PURE_LUA')
print('Native xproc loaded (supported=' .. tostring(xproc.supported()) .. '); CodeExplore uses C xscan')
return { __init = function() xthread.stop(0) end }
