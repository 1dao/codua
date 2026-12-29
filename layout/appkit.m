#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <objc/runtime.h>
#import "appkit.h"
#include <wchar.h>
#include "images.h"
#include "theme.h"
#include "3rd/minilua.h"
#include "xlua/lua_xui.h"

static const size_t image_limit = 20 * 1024 * 1024;
static char paste_key;

bool codua_style_appkit_editor(xui_window *window)
{
    NSScrollView *scroll = (__bridge NSScrollView *)xui_window_native_control(window,
        xui_window_find_slot(window, "editor"));
    if (![scroll isKindOfClass:NSScrollView.class]) return false;
    // The rounded composer panel already draws the border around the editor and toolbar.
    scroll.borderType = NSNoBorder;
    scroll.focusRingType = NSFocusRingTypeNone;
    scroll.documentView.focusRingType = NSFocusRingTypeNone;
    return true;
}

bool codua_attach_image_paste(xui_window *window)
{
    NSScrollView *scroll = (__bridge NSScrollView *)xui_window_native_control(window,
        xui_window_find_slot(window, "editor"));
    if (![scroll isKindOfClass:NSScrollView.class] ||
        ![scroll.documentView isKindOfClass:XUIAppKitTextView.class]) return false;
    XUIAppKitTextView *edit = (XUIAppKitTextView *)scroll.documentView;
    NSMutableArray *queue = [NSMutableArray array];
    objc_setAssociatedObject(scroll, &paste_key, queue, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    edit.onPaste = ^BOOL(NSPasteboard *board) {
        NSData *png = [board dataForType:NSPasteboardTypePNG];
        if (!png) {
            NSData *tiff = [board dataForType:NSPasteboardTypeTIFF];
            if (!tiff) return NO;
            NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:tiff];
            png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        }
        if (queue.count < 4) [queue addObject:png.length && png.length <= image_limit ? png : NSNull.null];
        return YES;
    };
    return true;
}

int codua_take_image_paste(lua_State *lua)
{
    xui_window *window = *(xui_window **)lua_touserdata(lua, lua_upvalueindex(1));
    if (xui_window_closed(window)) return 0;
    id scroll = (__bridge id)xui_window_native_control(window, xui_window_find_slot(window, "editor"));
    NSMutableArray *queue = objc_getAssociatedObject(scroll, &paste_key);
    if (!queue.count) return 0;
    NSData *data = queue.firstObject;
    [queue removeObjectAtIndex:0];
    if (![data isKindOfClass:NSData.class]) {
        lua_pushnil(lua);
        lua_pushliteral(lua, "无法读取剪贴板图片或图片超过 20 MB。");
        return 2;
    }
    lua_pushlstring(lua, data.bytes, data.length);
    return 1;
}

int codua_image_texture(lua_State *lua)
{
    size_t size;
    const char *bytes = luaL_checklstring(lua, 1, &size);
    if (!size || size > image_limit) return 0;
    @autoreleasepool {
        NSData *data = [NSData dataWithBytesNoCopy:(void *)bytes length:size freeWhenDone:NO];
        CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
        if (!source) return 0;
        NSDictionary *options = @{(id)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
            (id)kCGImageSourceCreateThumbnailWithTransform:@YES, (id)kCGImageSourceThumbnailMaxPixelSize:@1024};
        CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
        CFRelease(source);
        if (!image) return 0;
        size_t w = CGImageGetWidth(image), h = CGImageGetHeight(image);
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, w * 4, space,
            kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
        CGColorSpaceRelease(space);
        if (ctx) CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), image);
        CGImageRelease(image);
        if (!ctx) return 0;
        bool ok = xui_lua_push_metal_texture(lua, lua_upvalueindex(1), CGBitmapContextGetData(ctx),
            w * h * 4, (uint32_t)w, (uint32_t)h, (uint32_t)w * 4);
        CGContextRelease(ctx);
        if (!ok) return 0;
        lua_pushinteger(lua, w);
        lua_pushinteger(lua, h);
        return 3;
    }
}

int codua_read_dropped_image(lua_State *lua)
{
    size_t len;
    const char *path = luaL_checklstring(lua, 1, &len);
    if (memchr(path, 0, len)) return 0;
    @autoreleasepool {
        char *bytes;
        size_t size;
        if (xui_read_file(path, image_limit, &bytes, &size) != XUI_FILE_OK) return 0;
        NSData *data = [NSData dataWithBytesNoCopy:bytes length:size freeWhenDone:YES];
        CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
        if (!source) return 0;
        NSString *type = (__bridge NSString *)CGImageSourceGetType(source);
        NSString *mime = type ? @{@"public.png":@"image/png", @"public.jpeg":@"image/jpeg",
            @"com.compuserve.gif":@"image/gif", @"org.webmproject.webp":@"image/webp"}[type] : nil;
        CFRelease(source);
        if (!mime) return 0;
        lua_pushlstring(lua, data.bytes, data.length);
        lua_pushstring(lua, mime.UTF8String);
        return 2;
    }
}

int codua_palette_dialog(const wchar_t **labels, uint32_t *colors, size_t count)
{
    @autoreleasepool {
        NSAlert *alert = [NSAlert new];
        alert.messageText = @"自定义配色";
        [alert addButtonWithTitle:@"保存"];
        [alert addButtonWithTitle:@"取消"];
        [alert addButtonWithTitle:@"恢复默认"];
        NSView *panel = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 240, 30 * count)];
        NSMutableArray<NSColorWell *> *wells = [NSMutableArray array];
        for (size_t i = 0; i < count; ++i) {
            NSString *name = [[NSString alloc] initWithBytes:labels[i] length:wcslen(labels[i]) * sizeof(wchar_t)
                encoding:NSUTF32LittleEndianStringEncoding];
            NSTextField *label = [NSTextField labelWithString:name];
            CGFloat y = 30 * (count - i - 1);
            label.frame = NSMakeRect(0, y + 3, 165, 21);
            NSColorWell *well = [[NSColorWell alloc] initWithFrame:NSMakeRect(175, y, 60, 26)];
            uint32_t rgb = colors[i];
            well.color = [NSColor colorWithSRGBRed:(rgb >> 16) / 255.0 green:((rgb >> 8) & 255) / 255.0
                blue:(rgb & 255) / 255.0 alpha:1];
            [panel addSubview:label];
            [panel addSubview:well];
            [wells addObject:well];
        }
        alert.accessoryView = panel;
        NSModalResponse response = [alert runModal];
        [NSColorPanel.sharedColorPanel orderOut:nil];
        if (response == NSAlertThirdButtonReturn) return 2;
        if (response != NSAlertFirstButtonReturn) return 0;
        for (size_t i = 0; i < count; ++i) {
            NSColor *c = [wells[i].color colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
            colors[i] = (lround(c.redComponent * 255) << 16) | (lround(c.greenComponent * 255) << 8) |
                lround(c.blueComponent * 255);
        }
        return 1;
    }
}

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
