platform_apply_config :: inline () {
}

platform_setup :: () {
    if !SDL_SetAppMetadata("Focus", temp_c_string(VERSION), MACOS_APP_ID) {
        log_error("SDL_SetAppMetadata: %", SDL_GetErrorString());
    }
    SDL_SetHint(SDL_HINT_MAC_PRESS_AND_HOLD, "0");  // Keep normal key repeat in the editor.
    SDL_SetHint(SDL_HINT_MAC_SCROLL_MOMENTUM, "1");
}

platform_configure_metal_layer :: (window: *SDL_Window) {
    props := SDL_GetWindowProperties(window);
    view_tag := SDL_GetNumberProperty(props, SDL_PROP_WINDOW_COCOA_METAL_VIEW_TAG_NUMBER, 0);
    if !view_tag return;

    pool := push_cocoa_pool();
    defer pop_cocoa_pool(pool);

    native_window := SDL_GetPointerProperty(props, SDL_PROP_WINDOW_COCOA_WINDOW_POINTER, null);
    content_view := objc_msgSend_typed(native_window, selector("contentView"));
    view_with_tag :: #type (id, Selector, s64) -> id #c_call;
    metal_view := (cast(view_with_tag) objc_msgSend)(content_view, selector("viewWithTag:"), view_tag);
    layer := objc_msgSend_typed(metal_view, selector("layer"));
    if !layer return;

    // Keep the last drawable at its original scale until SDL presents a resized one.
    get_bool :: #type (id, Selector) -> BOOL #c_call;
    flipped := (cast(get_bool) objc_msgSend)(layer, selector("contentsAreFlipped")) != 0;
    send_object(layer, "setContentsGravity:", ifx flipped then kCAGravityBottomLeft else kCAGravityTopLeft);
}

platform_install_scroll_monitor :: () {
    scroll_window = SDL_GetPointerProperty(SDL_GetWindowProperties(window), SDL_PROP_WINDOW_COCOA_WINDOW_POINTER, null);
    if !scroll_window return;

    precise_scroll_event_type = SDL_RegisterEvents(1);
    check_sdl(precise_scroll_event_type != 0, "SDL_RegisterEvents");

    Cocoa_Events.init_app_kit();
    scroll_block.isa = xx _NSConcreteGlobalBlock;
    scroll_block.flags = 1 << 28;  // BLOCK_IS_GLOBAL: no captures, no copy or dispose helpers.
    scroll_block.invoke = xx on_precise_scroll;
    scroll_block.descriptor = *scroll_block_descriptor;

    pool := push_cocoa_pool();
    defer pop_cocoa_pool(pool);
    add_monitor :: #type (Class, Selector, Cocoa_Events.NSEventMask, *Objective_C_Block_Basic) -> id #c_call;
    scroll_monitor = (cast(add_monitor) objc_msgSend)(objc_getClass("NSEvent"),
        selector("addLocalMonitorForEventsMatchingMask:handler:"), Cocoa_Events.NSEventMaskScrollWheel, *scroll_block);
}

platform_remove_scroll_monitor :: () {
    if scroll_monitor then send_object(objc_getClass("NSEvent"), "removeMonitor:", scroll_monitor);
}

platform_install_lookup :: () {
    lookup_view = objc_msgSend_typed(scroll_window, selector("contentView"));
    if !lookup_view return;

    // Override the gesture handlers on this view without replacing SDL's view or window.
    view_class := objc_allocateClassPair(object_getClass(lookup_view), "FocusLookupView");
    if !view_class return;
    objc_add_instance_method(view_class, on_quick_look, "quickLookWithEvent:");
    objc_add_instance_method(view_class, on_lookup_pressure, "pressureChangeWithEvent:");
    objc_finalize_class(view_class);
    object_setClass(lookup_view, view_class);
}

platform_lookup_point :: inline (bounds: Rect) -> bool, Vector2 {
    return lookup.requested && point_within(lookup.point, bounds), lookup.point;
}

platform_record_lookup_word :: (ui_id: s64, word: string, origin: Vector2, font_pixels: int) {
    lookup.ui_id = ui_id;
    lookup.word = copy_temporary_string(word);
    lookup.origin = origin;
    lookup.font_pixels = font_pixels;
}

platform_finish_lookup :: (hot: s64) {
    if !lookup.requested return;
    request := lookup;
    lookup = .{};
    if !request.word || request.ui_id != hot return;

    pool := push_cocoa_pool();
    defer pop_cocoa_pool(pool);
    using Cocoa_Events;
    origin := NSView.convertPointFromBacking(lookup_view, .{xx request.origin.x, xx request.origin.y});
    density := SDL_GetWindowPixelDensity(window);
    font_size := cast(CGFloat) request.font_pixels / (ifx density > 0 then cast(CGFloat) density else 1.0);
    get_font :: #type (Class, Selector, CGFloat) -> id #c_call;
    font := (cast(get_font) objc_msgSend)(objc_getClass("NSFont"), selector("systemFontOfSize:"), font_size);
    send_two :: #type (id, Selector, id, id) -> id #c_call;
    attributes := (cast(send_two) objc_msgSend)(objc_getClass("NSDictionary"), selector("dictionaryWithObject:forKey:"), font, NSFontAttributeName);
    attr := (cast(send_two) objc_msgSend)(objc_msgSend_typed(objc_getClass("NSAttributedString"), selector("alloc")),
        selector("initWithString:attributes:"), cocoa_string(request.word), attributes);
    defer objc_msgSend_typed(attr, selector("release"));
    show_definition :: #type (id, Selector, id, NSPoint) #c_call;
    (cast(show_definition) objc_msgSend)(lookup_view, selector("showDefinitionForAttributedString:atPoint:"), attr, origin);
}

platform_reset_scroll_gesture :: () {
    scroll_gesture = .{};
}

platform_handle_scroll_event :: (event: *SDL_Event) -> bool {
    if !precise_scroll_event_type || event.user.type != precise_scroll_event_type return false;
    handle_precise_scroll((cast(*Precise_Scroll_Event) event).*);
    return true;
}

platform_configure_menus :: () {
    pool := push_cocoa_pool();
    defer pop_cocoa_pool(pool);

    app := objc_msgSend_typed(objc_getClass("NSApplication"), selector("sharedApplication"));
    configure_settings_menu_item(app);

    menu := objc_msgSend_typed(app, selector("windowsMenu"));
    if !menu return;

    // SDL also delivers Cmd-W to Focus. Leave Close in the menu but let Focus own the key.
    index_of_item :: #type (id, Selector, id, Selector) -> s64 #c_call;
    index := (cast(index_of_item) objc_msgSend)(menu, selector("indexOfItemWithTarget:andAction:"), null, selector("performClose:"));
    if index < 0 return;

    send_object(menu_item_at_index(menu, index), "setKeyEquivalent:", cocoa_string(""));
}

platform_handle_menu_event :: (event: *SDL_Event) -> bool {
    if !open_settings_event_type || event.user.type != open_settings_event_type return false;
    return handle_common_editor_action(.open_global_config);
}

platform_data_dir :: () -> string {
    path := SDL_GetPrefPath(null, MACOS_APP_ID);
    check_sdl(path != null, "SDL_GetPrefPath");
    defer SDL_free(path);

    // Keep using the same Application Support folder as the old macOS build.
    data_path := trim_right(to_string(path), "/");
    if !DEBUG return copy_string(data_path);
    debug_path := sprint("%/debug", data_path);
    make_directory_if_it_does_not_exist(debug_path, recursive = true);
    return debug_path;
}

platform_config_dir :: platform_data_dir;

platform_enumerate_logical_drives :: inline () -> [] string {
    return .["/"];
}

System_Save_Dialog_Result :: enum { PENDING; SELECTED_PATH; CANCEL; }

platform_get_save_file_name :: (action_id: Deferred_Action_Id, name: string) -> System_Save_Dialog_Result, string {
    if save_dialog.action_id != 0 {
        if SDL_GetAtomicInt(*save_dialog.completed) == 0 return .PENDING, "";

        previous_action := save_dialog.action_id;
        path := save_dialog.path;
        error := save_dialog.error;
        save_dialog = .{};
        defer SDL_free(path);
        defer SDL_free(error);

        // The action queue may have been replaced while Cocoa was showing its sheet.
        if previous_action == action_id {
            if error then add_user_error("Could not show the save dialog: %", to_string(error));
            if path return .SELECTED_PATH, copy_string(to_string(path),, temp);
            return .CANCEL, "";
        }
    }

    save_dialog.action_id = action_id;
    SDL_ShowSaveFileDialog(save_dialog_callback, null, window, null, 0, temp_c_string(name));
    return .PENDING, "";
}

platform_find_font_by_name :: (name: string, allocator := temp) -> bool, string {
    return false, "";
}

platform_get_fonts_dir :: inline () -> string {
    return "/System/Library/Fonts";
}

platform_open_in_explorer :: (path: string, reveal := false) {
    if reveal run_command("open", "-R", path);
    else      run_command("open", path);
}

platform_path_equals :: inline (path_a: string, path_b: string) -> bool {
    return path_a == path_b;
}

platform_path_begins_with :: inline (path: string, subpath: string) -> bool {
    return begins_with(path, subpath);
}

platform_path_contains :: inline (path: string, subpath: string) -> bool {
    return contains(path, subpath);
}

platform_set_border_color :: () {
    if #compile_time return;
    if !window return;

    // SDL owns the window. Only the appearance settings require AppKit.
    native_window := SDL_GetPointerProperty(SDL_GetWindowProperties(window), SDL_PROP_WINDOW_COCOA_WINDOW_POINTER, null);
    if !native_window return;

    pool := push_cocoa_pool();
    defer pop_cocoa_pool(pool);

    settings := context.config.settings;
    dark := settings.dark_titlebar;
    set_transparent :: #type (id, Selector, BOOL) #c_call;
    (cast(set_transparent) objc_msgSend)(native_window, selector("setTitlebarAppearsTransparent:"), xx settings.colored_titlebar);

    if settings.colored_titlebar {
        bg := map_color_to_vec4(.BACKGROUND_0);
        make_color :: #type (Class, Selector, float64, float64, float64, float64) -> id #c_call;
        color := (cast(make_color) objc_msgSend)(objc_getClass("NSColor"), selector("colorWithSRGBRed:green:blue:alpha:"), xx bg.x, xx bg.y, xx bg.z, 1.0);
        send_object(native_window, "setBackgroundColor:", color);
        // Perceived brightness determines a readable title color.
        dark = sqrt(bg.x * bg.x * .299 + bg.y * bg.y * .587 + bg.z * bg.z * .114) * 256.0 < 130;
    }

    name := cocoa_string(ifx dark then "NSAppearanceNameDarkAqua" else "NSAppearanceNameAqua");
    get_appearance :: #type (Class, Selector, id) -> id #c_call;
    appearance := (cast(get_appearance) objc_msgSend)(objc_getClass("NSAppearance"), selector("appearanceNamed:"), name);
    send_object(native_window, "setAppearance:", appearance);
}

platform_get_troubleshooting_info :: () -> string {
    return tprint("SDL video driver: %\n", to_string(SDL_GetCurrentVideoDriver()));
}

using,except(session) POSIX :: #import "POSIX";

#scope_file

MACOS_APP_ID :: "dev.focus-editor";
open_settings_event_type: u32;

Cocoa_Events :: #import "Objective_C/AppKit";

scroll_window: *Cocoa_Events.NSWindow;
scroll_monitor: id;
precise_scroll_event_type: u32;
scroll_block: Objective_C_Block_Basic;
scroll_block_descriptor := Objective_C_Block_Basic_Descriptor.{size = size_of(Objective_C_Block_Basic)};

quartz_core :: #system_library "QuartzCore";
kCAGravityTopLeft: id #elsewhere quartz_core;
kCAGravityBottomLeft: id #elsewhere quartz_core;

lookup_appkit :: #system_library "AppKit";
NSFontAttributeName: id #elsewhere lookup_appkit;

lookup_view: id;
lookup_pressure_stage: s64;
lookup: struct {
    requested: bool;
    point: Vector2;
    ui_id: s64;
    word: string;
    origin: Vector2;
    font_pixels: int;
}

on_quick_look :: (view: id, _selector: Selector, event: id) #c_call {
    callback_context: #Context;
    push_context,defer_pop callback_context;
    using Cocoa_Events;
    point := NSView.convertPoint(view, NSEvent.locationInWindow(xx event), null);
    point = NSView.convertPointToBacking(view, point);
    lookup = .{requested = true, point = .{xx point.x, xx point.y}};
    wake_up_main_thread();
}

on_lookup_pressure :: (view: id, _selector: Selector, event: id) #c_call {
    callback_context: #Context;
    push_context,defer_pop callback_context;
    get_stage :: #type (id, Selector) -> s64 #c_call;
    stage := (cast(get_stage) objc_msgSend)(event, sel_registerName("stage"));
    force_click := stage == 2 && lookup_pressure_stage != 2;
    lookup_pressure_stage = stage;
    if force_click then on_quick_look(view, _selector, event);
}

Precise_Scroll_Event :: struct {
    using user: SDL_UserEvent;
    delta: Vector2;
    phase, momentum: Cocoa_Events.NSEventPhase;
    modifiers: Cocoa_Events.NSEventModifierFlags;
    inverted: bool;
}
#assert size_of(Precise_Scroll_Event) <= size_of(SDL_Event);

on_precise_scroll :: (block: *Objective_C_Block_Basic, native: *Cocoa_Events.NSEvent) -> *Cocoa_Events.NSEvent #c_call {
    callback_context: #Context;
    push_context,defer_pop callback_context;
    using Cocoa_Events;
    if NSEvent.window(native) != scroll_window || NSEvent.hasPreciseScrollingDeltas(native) == 0 return native;

    // Keep AppKit's point deltas and phases, but process them in order with the rest of SDL input.
    event: SDL_Event;
    scroll := cast(*Precise_Scroll_Event) *event;
    scroll.type = precise_scroll_event_type;
    scroll.delta = .{xx NSEvent.scrollingDeltaX(native), xx NSEvent.scrollingDeltaY(native)};
    scroll.phase = NSEvent.phase(native);
    scroll.momentum = NSEvent.momentumPhase(native);
    scroll.modifiers = NSEvent.modifierFlags(native);
    get_bool :: #type (id, Selector) -> BOOL #c_call;
    scroll.inverted = (cast(get_bool) objc_msgSend)(native, sel_registerName("isDirectionInvertedFromDevice")) != 0;
    if SDL_PushEvent(*event) return null;  // Do not let SDL also translate it to a wheel event.
    return native;
}

scroll_gesture: struct {
    axis: enum { undecided; horizontal; vertical; zoom; };
    shift: bool;
    pending: Vector2;
    remainder: float;
    last_event: u64;
};

handle_precise_scroll :: (scroll: Precise_Scroll_Event) {
    using Cocoa_Events;
    if scroll.phase == NSEventPhaseCancelled || scroll.momentum == NSEventPhaseCancelled {
        platform_reset_scroll_gesture();
        return;
    }

    in_momentum := scroll.momentum != NSEventPhaseNone;
    if in_momentum && scroll_gesture.last_event == 0 return;
    if scroll.phase == NSEventPhaseBegan || scroll.phase == NSEventPhaseMayBegin ||
       (!in_momentum && scroll.phase == NSEventPhaseNone && scroll.timestamp - scroll_gesture.last_event > 250_000_000) {
        platform_reset_scroll_gesture();
    }
    scroll_gesture.last_event = scroll.timestamp;
    defer if scroll.momentum == NSEventPhaseEnded then platform_reset_scroll_gesture();

    delta := scroll.delta;
    if scroll_gesture.axis == .undecided {
        scroll_gesture.pending += delta;
        delta = scroll_gesture.pending;
        if max(abs(delta.x), abs(delta.y)) < 1.0 return;

        scroll_gesture.shift = (scroll.modifiers & NSEventModifierFlagShift) != 0;
        if (scroll.modifiers & NSEventModifierFlagCommand) != 0 {
            scroll_gesture.axis = .zoom;
        } else {
            // Prefer vertical on near-diagonal swipes. Keep the chosen axis through momentum.
            bias := ifx scroll_gesture.shift then 1.0 else 1.5;
            scroll_gesture.axis = ifx abs(delta.x) > bias * abs(delta.y) then .horizontal else .vertical;
        }
    }

    if scroll_gesture.axis == .zoom {
        if in_momentum return;
        // Match SDL's precise wheel units for Cmd-scroll zooming, not for scrolling itself.
        scroll_gesture.remainder += (ifx scroll.inverted then -delta.y else delta.y) * 0.1;
        steps := cast(int) scroll_gesture.remainder;
        if steps != 0 {
            scroll_gesture.remainder -= cast(float) steps;
            adjust_zoom(steps);
        }
        return;
    }

    horizontal := scroll_gesture.axis == .horizontal;
    points := ifx horizontal then delta.x else delta.y;
    pixels := points * SDL_GetWindowPixelDensity(window) + scroll_gesture.remainder;
    whole_pixels := cast(s32) pixels;
    scroll_gesture.remainder = pixels - cast(float) whole_pixels;
    if whole_pixels == 0 return;

    if horizontal || scroll_gesture.shift then mouse.wheel_pixels.x += cast(float) whole_pixels;
    else                                      mouse.wheel_pixels.y += cast(float) whole_pixels;
    mouse.smooth_scroll = false;  // AppKit already supplies the momentum curve.
}

menu_item_at_index :: (menu: id, index: s64) -> id {
    get_item :: #type (id, Selector, s64) -> id #c_call;
    return (cast(get_item) objc_msgSend)(menu, selector("itemAtIndex:"), index);
}

configure_settings_menu_item :: (app: id) {
    main_menu := objc_msgSend_typed(app, selector("mainMenu"));
    menu_items := objc_msgSend_typed(main_menu, selector("itemArray"));
    app_menu_item := objc_msgSend_typed(menu_items, selector("firstObject"));
    app_menu := objc_msgSend_typed(app_menu_item, selector("submenu"));

    // SDL's Preferences placeholder has Cmd-, but no action. AppKit can rename its title.
    item_count :: #type (id, Selector) -> s64 #c_call;
    utf8_string :: #type (id, Selector) -> *u8 #c_call;
    count := (cast(item_count) objc_msgSend)(app_menu, selector("numberOfItems"));
    item: id;
    for 0..count-1 {
        candidate := menu_item_at_index(app_menu, it);
        if objc_msgSend_typed(candidate, selector("action")) continue;
        key := objc_msgSend_typed(candidate, selector("keyEquivalent"));
        if to_string((cast(utf8_string) objc_msgSend)(key, selector("UTF8String"))) != "," continue;
        item = candidate;
        break;
    }
    if !item return;

    open_settings_event_type = SDL_RegisterEvents(1);
    if !open_settings_event_type {
        log_error("Could not register the Settings menu event: %", SDL_GetErrorString());
        return;
    }

    // Use the class itself as the target; NSMenuItem does not retain its target.
    target := objc_allocateClassPair(objc_getClass("NSObject"), "FocusMenuActions");
    if !target {
        log_error("Could not create the Settings menu target");
        return;
    }
    OPEN_SETTINGS :: "focusOpenSettings:";
    objc_add_class_method(target, on_open_settings, OPEN_SETTINGS);
    objc_finalize_class(target);

    send_object(item, "setTarget:", xx target);
    set_action :: #type (id, Selector, Selector) #c_call;
    (cast(set_action) objc_msgSend)(item, selector("setAction:"), selector(OPEN_SETTINGS));
    // Cmd-, belongs to Focus's configurable keymap, not AppKit's menu dispatch.
    send_object(item, "setKeyEquivalent:", cocoa_string(""));
}

on_open_settings :: (target: id, _selector: Selector, sender: id) #c_call {
    // AppKit can run this action while SDL is pumping events. Edit from the main loop instead.
    event: SDL_Event;
    event.user.type = open_settings_event_type;
    SDL_PushEvent(*event);
}

save_dialog: struct {
    action_id: Deferred_Action_Id;
    completed: SDL_AtomicInt;
    path, error: *u8;
};

save_dialog_callback :: (userdata: *void, files: **u8, filter: s32) #c_call {
    // SDL owns files and its error string; copy before publishing the result to the main thread.
    if !files then save_dialog.error = SDL_strdup(SDL_GetError());
    else if files.* then save_dialog.path = SDL_strdup(files.*);
    SDL_SetAtomicInt(*save_dialog.completed, 1);
    wake_up_main_thread();
}

push_cocoa_pool :: () -> *void {
    return objc_msgSend_typed(objc_getClass("NSAutoreleasePool"), selector("new"));
}

pop_cocoa_pool :: (pool: *void) {
    objc_msgSend_typed(pool, selector("drain"));
}

cocoa_string :: (value: string) -> id {
    make_string :: #type (Class, Selector, *u8) -> id #c_call;
    return (cast(make_string) objc_msgSend)(objc_getClass("NSString"), selector("stringWithUTF8String:"), temp_c_string(value));
}

send_object :: (target: id, message: string, value: id) {
    send :: #type (id, Selector, id) #c_call;
    (cast(send) objc_msgSend)(target, selector(message), value);
}

#import "Objective_C";
#import "Process";
