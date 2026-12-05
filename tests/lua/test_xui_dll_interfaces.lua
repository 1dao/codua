-- Run on Windows with bin/xnet.exe tests/lua/test_xui_dll_interfaces.lua.
package.cpath = 'tools/?.dll;' .. package.cpath

local xui = require('xui')
local utils = require('xutils')
local fs = dofile('scripts/core/share/xfs.lua')
local png = assert(utils.base64_decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aW1sAAAAASUVORK5CYII='))
local fixture = 'tmp/xui_image_' .. utils.hex_encode(assert(xnet.random_bytes(8))) .. '.png'
local window

return {
    __thread_handle = dofile('scripts/core/share/xrouter.lua').handle,
    __init = function()
        local ok, failure = xpcall(function()
            assert(not package.preload.xui)
            assert(xui.list_directory == nil)
            assert(fs.write_file(fixture, png))
            local bytes, media = xui.read_image_file(fixture)
            assert(bytes == png and media == 'image/png')
            assert(not xui.read_image_file(fixture .. '.missing'))

            window = assert(xui.open(940, 650, 'XUI DLL interface test'))
            assert(window:load_layout_file('layout/codua.layout.json'))
            assert(window:enable_image_paste('editor'))
            assert(window:enable_image_paste('editor'))
            assert(window:take_image_paste('editor') == nil)
            assert(not window:enable_image_paste('transcript'))

            local picture = assert(window:find('image_viewer_picture'))
            local texture, width, height = window:image_texture(bytes)
            assert(texture and width == 1 and height == 1)
            local bad, message = window:image_texture('not an image')
            assert(bad == nil and type(message) == 'string')
            assert(picture:set_image(texture))
            local pixels = string.char(255, 0, 0, 255)
            assert(picture:set_image(assert(window:create_texture(pixels, 1, 1))))
            assert(not pcall(window.create_texture, window, pixels, 2, 1))
            collectgarbage()
            assert(window:step())
            assert(picture:set_image(nil))

            local encoded = '#112233'
            assert(window:set_background(encoded))
            local style = {
                background = encoded, text = '#FFFFFF', heading = '#FFFFFF', outline = '#445566',
                button = '#334455', button_pressed = '#445566', focus = '#FFFFFF', field = '#223344',
            }
            assert(window:set_form_style(style))
            assert(not pcall(window.set_form_style, window, {background = 'invalid'}))
            local invalid, err = window:show_form({
                title = 'Invalid form', accept = 'Save', cancel = 'Cancel', alternate = 'Other', reset = 'Reset',
            })
            assert(invalid == nil and err:find('Invalid form', 1, true))

            if utils.get_config('XUI_TEST_FORM') == '1' then
                local previewed = {}
                local result, form_error = window:show_form({
                    title = 'XUI DLL color form test', accept = 'Save', cancel = 'Cancel',
                    apply = 'Preview', reset = 'Reset', preview_on_enter = true,
                    fields = {{label = 'Color', value = encoded, color_swatch = true, reset_value = '#334455'}},
                    preview = function(values) previewed[#previewed + 1] = values[1] end,
                }, function(values)
                    assert(values[1] == '#334455')
                    assert(#previewed == 3 and previewed[1] == encoded and
                        previewed[2] == '#AABBCC' and previewed[3] == '#334455')
                end)
                assert(result == 'accepted', form_error)
                print('XUI_DLL_FORM_CONTROLS_PASS')
            end

            assert(window:set_form_style(nil))
            window:close()
            assert(not window:image_texture(png))
            window = assert(xui.open(300, 200, 'XUI DLL texture ownership test'))
            assert(window:load_layout_file('layout/codua.layout.json'))
            local other_picture = assert(window:find('image_viewer_picture'))
            assert(not pcall(other_picture.set_image, other_picture, texture))
            window:close()
            print('XUI_DLL_INTERFACES_PASS')
        end, debug.traceback)
        if not ok then print(failure) end
        xthread.stop(ok and 0 or 1)
    end,
    __uninit = function()
        if window then window:close() end
        os.remove(fixture)
    end,
}
