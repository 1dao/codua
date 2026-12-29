#import <AppKit/AppKit.h>
#include "theme.h"

static bool color_matches(NSColor *color, xui_color expected)
{
    NSColor *rgb = [color colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    return rgb && lround(rgb.redComponent * 255) == expected.r &&
        lround(rgb.greenComponent * 255) == expected.g && lround(rgb.blueComponent * 255) == expected.b;
}

bool codua_check_appkit_colors(xui_window *window, const codua_theme *theme)
{
    const char *names[] = {"editor", "search", "rename", "model_name", "inspector_detail"};
    for (size_t i = 0; i < ARRAYSIZE(names); ++i) {
        id edit = (__bridge id)xui_window_native_control(window, xui_window_find(window, names[i]));
        if ([edit isKindOfClass:NSScrollView.class]) edit = [edit documentView];
        xui_color fill = strcmp(names[i], "inspector_detail") == 0 ? theme->sidebar : theme->field;
        if (!color_matches([edit backgroundColor], fill) || !color_matches([edit textColor], theme->heading)) {
            fprintf(stderr, "Unexpected AppKit edit colors: %s\n", names[i]);
            return false;
        }
    }
    return true;
}

bool codua_check_appkit_resize(xui_window *window, xui_widget_id composer)
{
    NSWindow *host = (__bridge NSWindow *)xui_window_native_handle(window);
    NSScrollView *editor = (__bridge NSScrollView *)xui_window_native_control(window, composer);
    xui_widget_id status = xui_window_find(window, "composer_status");
    xui_rect before, after, bounds, model, send;
    if (!editor || editor.borderType != NSNoBorder || editor.focusRingType != NSFocusRingTypeNone ||
        editor.documentView.focusRingType != NSFocusRingTypeNone ||
        ![host standardWindowButton:NSWindowCloseButton].hidden ||
        !xui_window_bounds(window, status, &before)) return false;
    NSRect frame = host.frame;
    frame.size.width -= 335;
    [host setFrame:frame display:YES];
    return xui_window_bounds(window, status, &after) && after.width > 0 && after.width < before.width &&
        xui_window_bounds(window, composer, &bounds) && fabs(editor.frame.size.width - bounds.width) <= 1 &&
        fabs(editor.frame.size.height - bounds.height) <= 1 &&
        xui_window_bounds(window, xui_window_find(window, "models"), &model) &&
        xui_window_bounds(window, xui_window_find(window, "send"), &send) &&
        model.width == 122 && send.width == 32 && fabs(send.x - model.x - model.width - 8) < 0.01;
}
