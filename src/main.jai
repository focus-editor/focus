main :: () {
    startup_mark("main entered");
    do_initial_setup();
    run_main_loop();
    do_teardown();
}

do_initial_setup :: () {
    #if DEBUG && OS != .LINUX {
        UA :: #import "Unmapping_Allocator";
        context.allocator = UA.get_unmapping_allocator();
    }

    focus_allocator = context.allocator;  // to be used as a default allocator where we need it

    #if CPU == .X64 {
        cpu_info = get_cpu_info();

        // Meow hash relies on AES instruction support, so fall back to a standard hash function
        if !check_feature(cpu_info.feature_leaves, x86_Feature_Flag.AES) then calculate_hash = fallback_hash;
    }

    startup_mark("Allocator and CPU setup");
    platform_setup();
    startup_mark("Platform setup");

    // Remember important directories
    config_dir = platform_config_dir();
    data_dir   = platform_data_dir();
    assert(config_dir.count > 0, "Empty config dir");
    assert(!ends_with(config_dir, "/"), "Config dir '%' ends with a '/'. This is a bug.", config_dir);
    assert(data_dir.count > 0, "Empty data dir");
    assert(!ends_with(data_dir, "/"), "Data dir '%' ends with a '/'. This is a bug.", data_dir);
    platform_get_fonts_dir();  // warm-up the fonts dir so that the config highlighter can later use it without heap allocations
    startup_mark("Resolve config, data and font directories");

    temp_dir     = sprint("%/temp",     data_dir);
    projects_dir = sprint("%/projects", config_dir);
    themes_dir   = sprint("%/themes",   config_dir);

    projects_dir_existed := file_exists(projects_dir);

    if !make_directory_if_it_does_not_exist(projects_dir) then panic_messagebox("Couldn't create folder %. Is the directory writable?", projects_dir);
    if !make_directory_if_it_does_not_exist(temp_dir)     then panic_messagebox("Couldn't create folder % for temporary files. Is the directory writable?", temp_dir);
    if !make_directory_if_it_does_not_exist(themes_dir)   then panic_messagebox("Couldn't create folder % for themes. Is the directory writable?", themes_dir);
    if !projects_dir_existed then write_entire_file(tprint("%/Example Project.focus-config", projects_dir), EXAMPLE_PROJECT_FILE_DATA);

    startup_mark("Create data directories and example project if missing");
    fill_in_missing_default_themes();
    startup_mark("Populate default themes");

    init_file_tables();
    startup_mark("Initialize file tables");
    init_file_watcher();
    startup_mark("Initialize file watcher");

    init_editors();
    init_buffers();
    startup_mark("Initialize editors and buffers");

    focus_executable_args = get_command_line_arguments();

    load_configs_and_start_session(focus_executable_args);
    should_reload_workspace = false;

    window_generic_title = ifx DEBUG then "Focus (DEBUG MODE)" else "Focus";
    create_main_window();

    {
        editor_id := get_visible_editor_id(editors.active_pane);
        found, editor := find_editor(editor_id);
        buffer_id := ifx found then editor.buffer_id else -1;
        update_window_title(buffer_id);
    }

    startup_mark("Set initial window title");
    if context.config.settings.maximize_on_start {
        SDL_MaximizeWindow(window);
        startup_mark("SDL_MaximizeWindow");
    }
    check_sdl(SDL_ShowWindow(window), "SDL_ShowWindow");
    startup_mark("SDL_ShowWindow returned");

    init_workspace();
    startup_mark("Initialize workspace");
    init_build_system();
    startup_mark("Initialize build system");

    window_width, window_height = get_window_pixel_size();
    screen = make_rect(0, 0, window_width, window_height);
    startup_mark("Get initial window size in pixels");

    // Init logger after we know the session dir and the config
    init_logger();
    startup_mark("Initialize logger");

    #if CPU == .X64 {
        if !check_feature(cpu_info.feature_leaves, x86_Feature_Flag.AES) then log_error("CPU doesn't support AES instructions. A slower hash function will be used.");
    }

    repetition_tester();  // used for development. No-op in production

    startup_mark("Development checks");
    // Requires the session to be created and the configs to be loaded
    start_workspace_scan();
    startup_mark("Start workspace scan");

    dpi_scale = get_window_display_scale();
    startup_mark("Get initial display scale");
    refresh_fonts();
    startup_mark("Refresh startup fonts");

    check_sdl(SDL_StartTextInput(window), "SDL_StartTextInput");
    startup_mark("SDL_StartTextInput");
}

do_teardown :: () {
    deinit_logger();  // closes log file handles
    deinit_file_watcher();

    clear_pending_file_drop();
    array_free(file_drop.pending_files);

    #if OS == .MACOS then platform_remove_scroll_monitor();
    SDL_StopTextInput(window);
    deinit_mouse_pointers();
    deinit_text();
    deinit_renderer(window);
    SDL_DestroyWindow(window);
    SDL_Quit();
}

run_main_loop :: () {
    window_id := SDL_GetWindowID(window);

    check_sdl(SDL_AddEventWatch(window_event_watch, *context), "SDL_AddEventWatch");
    defer SDL_RemoveEventWatch(window_event_watch, *context);
    startup_mark("Install SDL window event watch");

    last_shift_press: u64;
    shift_released := true;

    while true {
        startup_mark("Main loop iteration begins");
        should_wait := !redraw_requested;
        redraw_requested = false;  // window event watch could set it while we wait, so clear it here and not after waiting

        if should_wait {
            timeout_ms := cast(s32) ifx cursors_blinking then 50 else 1000;
            allow_window_event_redraw = true;
            SDL_WaitEventTimeout(null, timeout_ms);
            allow_window_event_redraw = false;
            startup_mark("SDL_WaitEventTimeout returned");
        }

        update_frame_time();

        workspace_update();
        startup_mark("Update workspace");
        finder_update();
        startup_mark("Update finder");

        for * editor : open_editors {
            editor.cursor_moved = false;
        }

        quit_requested      := false;
        window_size_changed := false;

        begin_mouse_frame();

        event: SDL_Event;
        shortcut_character: u32;
        startup_mark("SDL event polling begins");
        while true {
            allow_window_event_redraw = true;
            got_event := SDL_PollEvent(*event);
            allow_window_event_redraw = false;
            if !got_event break;
            previous_shortcut_character := shortcut_character;
            shortcut_character = 0;
            #if OS == .MACOS {
                if platform_handle_menu_event(*event) continue;
                if platform_handle_scroll_event(*event) continue;
            }

            if event.type == {
                case .QUIT;
                    quit_requested = true;

                case .WINDOW_CLOSE_REQUESTED;
                    if event.window.windowID == window_id then quit_requested = true;

                case .WINDOW_PIXEL_SIZE_CHANGED;    #through;
                case .WINDOW_DISPLAY_SCALE_CHANGED;
                    if event.window.windowID == window_id then window_size_changed = true;

                case .WINDOW_FOCUS_LOST;
                    if event.window.windowID != window_id continue;
                    if !SDL_CursorVisible() then SDL_ShowCursor();
                    reset_mouse_state();
                    array_reset_keeping_memory(*active_hold_actions);
                    editor_smooth_scroll.direction = .none;
                    clear_all_lingering_actions();
                    reset_key_sequence_input();
                    last_shift_press = 0;
                    shift_released = true;

                case .KEY_UP;
                    if event.key.windowID != window_id continue;
                    mods := event_mods(*event);
                    mouse.mods = mods;
                    if binding_key(event.key.key) == SDLK_LSHIFT && (mods & SDL_KMOD_SHIFT) == 0 then shift_released = true;
                    editors_release_hold_actions(*event);
                    maybe_deactivate_lingering_actions(mods);

                case .KEY_DOWN;
                    if event.key.windowID != window_id continue;
                    mouse.mods = event_mods(*event);

                    // Handle double shift to search
                    if context.config.settings.double_shift_to_search_in_workspace &&
                       !event.key.repeat &&
                       shift_released &&
                       binding_key(event.key.key) == SDLK_LSHIFT &&
                       event_mods(*event) == SDL_KMOD_SHIFT {
                        shift_released = false;
                        if last_shift_press != 0 && event.key.timestamp - last_shift_press < 200_000_000 {
                            if finder_is_open() {
                                finder_close();
                            } else {
                                finder_open_from_editor();
                            }
                            last_shift_press = 0;
                            reset_key_sequence_input();
                            continue;
                        }
                        last_shift_press = event.key.timestamp;
                    }

                    if event.key.repeat && key_sequence_input_in_progress() continue;

                    if dispatch_input_event(*event) {
                        shortcut_character = SDL_GetKeyFromScancode(event.key.scancode, event.key.mod, false);
                    }

                case .TEXT_INPUT;
                    if event.text.windowID != window_id || key_sequence_input_in_progress() continue;
                    // A handled key can also generate text. Only suppress the matching character in the immediately following event.
                    if previous_shortcut_character && event.text.text {
                        text := event.text.text;
                        if SDL_StepUTF8(*text, null) == previous_shortcut_character && text.* == 0 continue;
                    }
                    dispatch_input_event(*event);

                case .MOUSE_BUTTON_DOWN;
                    if event.button.windowID != window_id continue;
                    if dispatch_input_event(*event) continue;
                    update_mouse_button(event.button);

                case .MOUSE_BUTTON_UP;
                    if event.button.windowID != window_id continue;
                    update_mouse_button(event.button);
                    editors_release_hold_actions(*event);

                case .MOUSE_WHEEL;
                    if event.wheel.windowID != window_id continue;
                    handle_mouse_wheel(event.wheel);

                case .MOUSE_MOTION;
                    if event.motion.windowID != window_id || SDL_CursorVisible() continue;
                    SDL_ShowCursor();

                case .WINDOW_MOUSE_LEAVE;
                    if event.window.windowID != window_id || SDL_CursorVisible() continue;
                    SDL_ShowCursor();

                case .DROP_BEGIN;
                    if !is_main_window_drop(event.drop.windowID, window_id) continue;
                    clear_pending_file_drop();

                case .DROP_POSITION;
                    if event.drop.windowID != window_id continue;
                    file_drop.position = .{ event.drop.x, event.drop.y };
                    file_drop.has_position = true;

                case .DROP_FILE;
                    if !is_main_window_drop(event.drop.windowID, window_id) || !event.drop.data continue;
                    array_add(*file_drop.pending_files, copy_string(to_string(event.drop.data)));

                case .DROP_COMPLETE;
                    if !is_main_window_drop(event.drop.windowID, window_id) continue;
                    finish_file_drop();
            }
        }

        startup_mark("SDL event polling and dispatch complete");
        mouse.scroll_x_delta = cast(s32) mouse.wheel_pixels.x;
        mouse.scroll_y_delta = cast(s32) mouse.wheel_pixels.y;

        if window_size_changed {
            width, height := get_window_pixel_size();
            startup_mark("Get resized window dimensions");
            update_window_size(width, height);
            startup_mark("Apply window size change");
        }

        if quit_requested then defer_action_quit();

        execute_deferred_actions();
        startup_mark("Execute deferred actions");

        if should_reload_workspace {
            // TODO: this is a temporary solution around the limitation of the deferred action system.
            // We can't currently properly defer actions from within deferred actions, therefore
            // we can't execute the refresh config action and defer a workspace reload from within it.
            // The deferred action system will need to be redesigned.
            defer_action_reload_workspace(automatic = true);
            should_reload_workspace = false;
        }

        build_system_update();
        maybe_revert_temporary_theme();
        startup_mark("Update build system and preview theme");

        refresh_open_buffers();
        startup_mark("Refresh open buffers");
        do_registry_cleanup();
        startup_mark("Clean up registry");

        update_mouse_pointer();
        startup_mark("Update mouse pointer");

        draw_frame();

        pointer_end_frame();
        write_startup_trace_if_ready();

        maybe_save_cursor_history();

        cleanup_old_config_snapshots();

        reset_temporary_storage();

        if should_quit break;

        if to_float64_seconds(current_time_monotonic() - frame_time) <= QUICK_FRAME_DT {
            // It should be ok to sleep a bit after a quick frame to avoid pegging the core.
            sleep_milliseconds(2);
        }
    }
}

dispatch_input_event :: (event: *SDL_Event) -> handled: bool {
    handled := false;
    lingering_action_activated_this_frame = false;

    if #complete active_global_widget == {
        case .editors;                      handled = editors_handle_event(event);
        case .build_panel;                  handled = editors_handle_event(event);
        case .finder;                       handled = finder_handle_event(event);
        case .open_file_dialog;             handled = open_file_dialog_handle_event(event);
        case .delete_file_dialog;           handled = dialog_handle_event(*delete_file_dialog, event);
        case .go_to_line_dialog;            handled = go_to_line_dialog_handle_event(event);
        case .switch_to_project_dialog;     handled = switch_to_project_dialog_handle_event(event);
        case .unsaved_buffers_dialog;       handled = dialog_handle_event(*unsaved_buffers_dialog, event);
        case .confirm_overwrite_dialog;     handled = dialog_handle_event(*confirm_overwrite_dialog, event);
        case .commands_dialog;              handled = dialog_handle_event(*commands_dialog, event);
        case .kill_running_command_dialog;  handled = dialog_handle_event(*kill_running_command_dialog, event);
        case .theme_dialog;                 handled = dialog_handle_event(*theme_dialog, event);
        case .language_dialog;              handled = dialog_handle_event(*language_dialog, event);
    }

    if !handled && is_key_or_button_press(event) {
        action := map_event_to_action(event, Action_Editors);
        handled = handle_common_editor_action(action, event = event);
    }

    if !handled && is_key_or_button_press(event) {
        action := map_event_to_action(event, Action_Build);
        handled = maybe_execute_a_build_command(action);
    }

    handled = key_sequence_input_process_event(event, handled);
    if handled && !lingering_action_activated_this_frame then clear_all_lingering_actions();

    return handled;
}

create_main_window :: () {
    SDL_SetMainReady();
    startup_mark("SDL_SetMainReady");

    check_sdl(SDL_Init(.VIDEO), "SDL_Init");
    startup_mark("SDL_Init(VIDEO)");
    #if OS == .MACOS {
        platform_configure_menus();
        startup_mark("Configure native menus");
    }

    wake_event_type = SDL_RegisterEvents(1);
    check_sdl(wake_event_type != 0, "SDL_RegisterEvents");
    startup_mark("SDL_RegisterEvents");

    settings := context.config.settings;
    bounds := get_startup_display_bounds(settings.open_on_the_biggest_monitor);
    startup_mark("Choose startup display and bounds");

    w: s32 = ifx settings.window_width  > 0 then cast(s32) settings.window_width  else bounds.w * 2 / 3;
    h: s32 = ifx settings.window_height > 0 then cast(s32) settings.window_height else bounds.h * 2 / 3;
    x: s32 = ifx settings.window_x != -1000 then cast(s32) settings.window_x else bounds.x + (bounds.w - w) / 2;
    y: s32 = ifx settings.window_y != -1000 then cast(s32) settings.window_y else bounds.y + (bounds.h - h) / 2;

    window = SDL_CreateWindow(temp_c_string(window_generic_title), w, h, .RESIZABLE | .HIDDEN | .HIGH_PIXEL_DENSITY);
    check_sdl(window != null, "SDL_CreateWindow");
    startup_mark("SDL_CreateWindow (hidden)");
    SDL_SetWindowPosition(window, x, y);
    startup_mark("SDL_SetWindowPosition");
    #if OS == .LINUX {
        platform_set_window_icon(window);
        startup_mark("Set window icon");
    }
    #if OS == .MACOS {
        platform_install_scroll_monitor();
        startup_mark("Install scroll monitor");
        platform_install_lookup();
        startup_mark("Install native lookup");
    }

    init_renderer(window);
    #if OS == .MACOS {
        platform_configure_metal_layer(window);
        startup_mark("Configure Metal layer");
    }

    platform_set_border_color();
    startup_mark("Set window border color");
}

get_startup_display_bounds :: (open_on_biggest: bool) -> SDL_Rect {
    bounds: SDL_Rect;
    check_sdl(SDL_GetDisplayBounds(SDL_GetPrimaryDisplay(), *bounds), "SDL_GetDisplayBounds");
    if !open_on_biggest return bounds;

    count: s32;
    displays := SDL_GetDisplays(*count);
    if !displays return bounds;
    defer SDL_free(displays);

    best_area := cast(s64) bounds.w * bounds.h;
    for 0..count-1 {
        candidate: SDL_Rect;
        if !SDL_GetDisplayBounds(displays[it], *candidate) continue;

        area := cast(s64) candidate.w * candidate.h;
        if area > best_area {
            bounds = candidate;
            best_area = area;
        }
    }

    return bounds;
}

get_window_display_scale :: () -> float {
    scale := SDL_GetWindowDisplayScale(window);
    return ifx scale > 0 then scale else 1.0;
}

get_window_pixel_size :: () -> s32, s32 {
    w, h: s32;
    check_sdl(SDL_GetWindowSizeInPixels(window, *w, *h), "SDL_GetWindowSizeInPixels");
    return w, h;
}

wake_up_main_thread :: () #no_context {
    event: SDL_Event;
    event.user.type = wake_event_type;
    SDL_PushEvent(*event);
}

check_sdl :: (ok: bool, operation: string) {
    if !ok then panic_messagebox("% failed: %", operation, SDL_GetErrorString());
}

window_event_watch :: (userdata: *void, event: *SDL_Event) -> bool #c_call {
    if event.type != .WINDOW_EXPOSED || event.window.data1 != 1 return true;
    if !SDL_IsMainThread() return true;
    if !allow_window_event_redraw return true;
    if SDL_GetWindowFromID(event.window.windowID) != window return true;

    jai_context := cast(*#Context) userdata;
    push_context jai_context.* {
        redraw_window();
    }

    return true;
}

redraw_window :: () {
    if !allow_window_event_redraw return;
    allow_window_event_redraw = false;
    defer allow_window_event_redraw = true;

    width, height := get_window_pixel_size();
    if width < MIN_WINDOW_WIDTH || height < MIN_WINDOW_HEIGHT return;

    for * editor : open_editors {
        if get_buffer(editor.buffer_id).dirty {
            redraw_requested = true;
            return;
        }
    }

    startup_mark("SDL expose event redraw begins");
    auto_release_temp();
    update_frame_time();
    update_window_size(width, height);
    startup_mark("Apply window size from expose event");
    draw_frame(handle_input = false, wait_for_swapchain = false);
}

update_frame_time :: () {
    current_time := current_time_monotonic();
    frame_dt   = min(to_float64_seconds(current_time - frame_time), MAX_FRAME_DT);
    frame_time = current_time;
    frame_time64 = to_float64_seconds(frame_time);
}

update_window_size :: (w: s64, h: s64) {
    window_width  = w;
    window_height = h;
    screen = make_rect(0, 0, window_width, window_height);
    new_dpi_scale := get_window_display_scale();
    if new_dpi_scale != dpi_scale {
        dpi_scale = new_dpi_scale;
        refresh_fonts();
    }
}

handle_common_editor_action :: (action: Action_Editors, placement: Editor_Placement = .in_place, event: *SDL_Event = null) -> handled: bool {
    if action == {
        case .quit;                                             defer_action_quit();                                return true;

        case .open_another_editor_instance;                     open_another_editor_instance();                     return true;

        case .zoom_in;                                          zoom_in();                                          return true;
        case .zoom_out;                                         zoom_out();                                         return true;
        case .reset_zoom;                                       reset_zoom();                                       return true;

        case .open_project;                                     print("UNIMPLEMENTED\n");  /* !!!!!!!!!!!! */       return true;
        case .switch_to_project;                                show_dialog(*switch_to_project_dialog);             return true;
        case .close_project;                                    close_project();                                    return true;
        case .reload_workspace;                                 defer_action_reload_workspace(automatic = false);   return true;

        case .choose_theme;                                     show_dialog(*theme_dialog);                         return true;
        case .edit_current_theme;                               edit_current_theme(placement);                      return true;

        case .open_directory_with_project_files;                platform_open_in_explorer(projects_dir);            return true;
        case .open_global_config;                               editors_open_global_config(placement);              return true;
        case .open_project_config;                              editors_open_project_config(placement);             return true;
        case .show_default_config_readonly;                     editors_show_default_config(placement);             return true;
        case .show_troubleshooting_information;                 editors_show_troubleshooting_info(placement);       return true;

        case .go_to_line;                                       show_go_to_line_dialog();                           return true;
        case .create_new_file;                                  editors_create_new_file(placement);                 return true;
        case .create_new_file_in_side_pane;                     editors_create_new_file(.on_the_side);              return true;

        case .go_to_next_build_error;                           go_to_next_build_error(.in_place);                  return true;
        case .go_to_next_build_error_in_side_pane;              go_to_next_build_error(.on_the_side);               return true;
        case .go_to_previous_build_error;                       go_to_previous_build_error(.in_place);              return true;
        case .go_to_previous_build_error_in_side_pane;          go_to_previous_build_error(.on_the_side);           return true;

        case .open_file_by_name;                                show_open_file_dialog(.search);                     return true;
        case .navigate_to_file;                                 show_open_file_dialog(.navigate);                   return true;
        case .navigate_to_file_from_root;                       show_open_file_dialog(.navigate, from_root = true); return true;
        case .switch_between_open_files;                        show_open_file_dialog(.open_editors);               return true;

        case .show_commands;                                    show_dialog(*commands_dialog);                      return true;
        case .toggle_fullscreen;                                action_toggle_fullscreen();                         return true;
        case .toggle_status_bar;                                show_status_bar = !show_status_bar;                 return true;

        case .cursor_go_back;                                   action_cursor_go_back();                            return true;
        case .cursor_go_forward;                                action_cursor_go_forward();                         return true;

        case .go_to_previous_buffer;                            action_go_to_previous_buffer(event);                return true;
        case .go_to_next_buffer;                                action_go_to_next_buffer(event);                    return true;

        case .build_toggle_build_panel;                         action_toggle_build_panel();                        return true;
        case .build_toggle_build_panel_focus;                   action_toggle_build_panel_focus();                  return true;

        case .build_kill_running_command;                       build_kill_running_command();                       return true;
        case .build_clear_build_output;                         build_clear_output();                               return true;

        case .switch_to_left_pane;                              switch_to_pane(.left);                              return true;
        case .switch_to_right_pane;                             switch_to_pane(.right);                             return true;
        case .switch_to_top_pane;                               switch_to_pane(.top);                               return true;
        case .switch_to_bottom_pane;                            switch_to_pane(.bottom);                            return true;
        case .switch_to_side_pane;                              switch_to_pane(.on_the_side);                       return true;

        case .switch_to_pane_1;                                 switch_to_pane_by_number(1);                        return true;
        case .switch_to_pane_2;                                 switch_to_pane_by_number(2);                        return true;
        case .switch_to_pane_3;                                 switch_to_pane_by_number(3);                        return true;
        case .switch_to_pane_4;                                 switch_to_pane_by_number(4);                        return true;
        case .switch_to_pane_5;                                 switch_to_pane_by_number(5);                        return true;
        case .switch_to_pane_6;                                 switch_to_pane_by_number(6);                        return true;
        case .switch_to_pane_7;                                 switch_to_pane_by_number(7);                        return true;
        case .switch_to_pane_8;                                 switch_to_pane_by_number(8);                        return true;
        case .switch_to_pane_9;                                 switch_to_pane_by_number(9);                        return true;

        case .split_left;                                       split_active_pane(.left);                           return true;
        case .split_right;                                      split_active_pane(.right);                          return true;
        case .split_top;                                        split_active_pane(.top);                            return true;
        case .split_bottom;                                     split_active_pane(.bottom);                         return true;

        case .reopen_closed_editor;                             action_reopen_closed_editor();                      return true;
        case .keep_editor;                                      action_keep_editor();                               return true;

        case .rotate_panes_clockwise;                           rotate_panes(editors.root, .clockwise);             return true;
        case .rotate_panes_counterclockwise;                    rotate_panes(editors.root, .counterclockwise);      return true;

        case .center_pane_splitter;                             center_pane_splitter();                             return true;
        case .center_all_pane_splitters;                        center_all_pane_splitters();                        return true;

        // TODO: search_in_buffer
        case .search_in_workspace;
            if active_global_widget == .editors then finder_open_from_editor(); else finder_open();                 return true;
    }
    return false;
}

maybe_execute_a_build_command :: (action: Action_Build) -> handled: bool {
    if action == INVALID_KEYMAP_ACTION return false;

    command_id := cast(s64) action;
    assert(command_id <= context.config.build.commands.count, "A keymap was bound to a nonexistent build command %. Number of build commands: %. This is a bug", command_id, context.config.build.commands.count);

    if context.config.settings.save_all_file_backed_buffers_on_build {
        for * buffer : open_buffers {
            if buffer.modified && buffer.has_file {
                save_buffer(buffer);
            }
        }
    } else if context.config.settings.save_current_buffer_on_build {
        editor, buffer := get_visible_editor_and_buffer();
        if editor && buffer.has_file save_buffer(buffer);
    }

    defer_action_build_command(command_id);

    return true;
}

load_configs_and_start_session :: (args: [] string) {
    init(*config_snapshots.lock);

    global_config_path := get_global_config_path();

    // Create global config if it doesn't exist
    if !file_exists(global_config_path) {
        success := write_entire_file(global_config_path, DEFAULT_CONFIG_FILE_DATA);
        if !success {
            error_msg := tprint("Couldn't create a new config file '%'.\nIs the directory writable?", global_config_path);
            log_error(error_msg);
            add_user_error(error_msg);
        }
    }

    startup_mark("Check or create global config");
    // Load global config
    log("Loading global config '%'", global_config_path);
    loaded_global_config := load_config(global_config_path);
    if !loaded_global_config.loaded {
        log_error("Falling back to default config as global config '%' failed to load", global_config_path);

        fallback := load_default_config_fallback(global_config_path);

        // Remember the invalid disk contents already processed, not the fallback defaults
        fallback.hash = loaded_global_config.hash;

        free_loaded_config(*loaded_global_config);
        loaded_global_config = fallback;

        assert(loaded_global_config.loaded);
    }

    startup_mark("Read and parse global config");
    project_config_path: string;
    project_config_source: string;

    dirs_from_args: [..] string;
    dirs_from_args.allocator = temp;

    files_from_args: [..] string;
    files_from_args.allocator = temp;

    args := focus_executable_args;
    if args.count == 3 && args[1] == "-project" {
        // - `focus -project "Project Name"` or `focus -project <path/to/project>` will load a project. No other arguments are allowed.
        project := args[2];
        if ends_with_nocase(project, ".focus-config") {
            project_config_path = project;
            project_config_source = "path to the config file was passed in the -project argument";
        } else {
            project_config_path = tprint("%/%.focus-config", projects_dir, project);
            project_config_source = "path to the config file was derived from the project name passed in the -project argument";
        }
    } else if args.count >= 2 {
        // - `focus <path1> <path2> ...` will open files or add directories to the workspace
        for path : array_view(args, 1, args.count - 1) {
            is_dir, success := is_directory(path);
            if success && is_dir {
                dir := trim_right(path, "\\/");

                // If we passed a dir in and it has a .focus-config file in it, load it as a project
                potential_config_path := find_focus_config_file_in_directory(dir);
                if !project_config_path && file_exists(potential_config_path) {
                    project_config_path = potential_config_path;
                    project_config_source = "it's a .focus-config file in a directory passed in as an argument";
                } else {
                    array_add(*dirs_from_args, dir);
                }
            } else if path == "-project" {
                add_user_error("The '-project' command line argument is used incorrectly.\nCorrect usage: focus -project <project name or path>.\nNo other arguments are allowed in this case.");
            } else if starts_with(path, "-") {
                add_user_error("Invalid command line parameter '%'.", path);
            } else {
                array_add(*files_from_args, path);
            }
        }
    }

    startup_mark("Resolve startup arguments");
    // Start a session
    if args.count == 1 {  // no arguments passed to the editor
        session = maybe_load_previous_session();
        startup_mark("Create session and check previous sessions");

        // Maybe load most recent project
        if loaded_global_config.parsed_config.settings.load_most_recent_project_on_start {
            most_recent_projects := get_most_recent_projects();
            if most_recent_projects {
                project_config_path = most_recent_projects[0];
                project_config_source = "it's the most recent project and 'load_most_recent_project_on_start' is set in the global config";
            }
            startup_mark("Read recent projects");
        }
    } else {
        session = start_fresh_session();
        startup_mark("Create fresh session");
    }

    // Load project config, if present
    loaded_project_config_ptr: *Loaded_Config = null;
    if project_config_path {
        log("Loading project config '%' (%)", project_config_path, project_config_source);
        loaded_project_config := load_config(project_config_path);
        if !loaded_project_config.loaded {
            add_user_error("Couldn't load project '%'\n(%)", project_config_path, project_config_source);
        }
        // Get a pointer to indicate we attempted to load it regardless of errors,
        // because passing null to the merge_and_apply_configs function indicates there's no project config at all
        loaded_project_config_ptr = *loaded_project_config;
        startup_mark("Read and parse project config");
    }

    merge_and_apply_configs(*loaded_global_config, loaded_project_config_ptr);
    startup_mark("Merge and apply config");

    // Add dirs and files
    for < dir : dirs_from_args  add_workspace_member(dir, at_front = true);
    startup_mark("Add command-line directories");

    for < path : files_from_args {
        opened := false;

        if file_exists(path) {
            editors_open_file(path);
            opened = true;
        } else {
            // Maybe the path contains a line number
            found_colon, file, line_str := split_from_right(path, ":",, temp);
            if found_colon {
                line, success := parse_int(*line_str);
                if success && line >= 0 && file_exists(file) && !is_directory(file) {
                    editors_open_file(file, line = line);
                    opened = true;
                }
            }
        }

        if !opened add_user_error("Invalid command line parameter '%'.\nAttempted to load it as a file or a directory, but it doesn't seem to exist.", path);
        startup_mark("Open command-line file");
    }
}

action_toggle_fullscreen :: () {
    is_fullscreen := (SDL_GetWindowFlags(window) & SDL_WINDOW_FULLSCREEN) != 0;
    if !SDL_SetWindowFullscreen(window, !is_fullscreen) {
        log_error("SDL_SetWindowFullscreen: %", SDL_GetErrorString());
    }
}

open_another_editor_instance :: () {
    new_window_process := Process.{};
    #if OS == .WINDOWS {
        kill_children := false;
    } else {
        // Not killing children is not yet implemented on non-Windows systems
        kill_children := true;
    }
    create_process(*new_window_process, .. focus_executable_args, "", capture_and_return_output = false, arg_quoting = Process_Argument_Quoting.QUOTE_IF_NEEDED, kill_process_if_parent_exits = kill_children);
}

panic :: (format_string: string, args: .. Any, exit_code : s32 = 1) {
    log_error(format_string, ..args);
    exit(exit_code);
} @PrintLike

panic_messagebox :: (format_string: string, args: .. Any) {
    #if OS == .WINDOWS {
        message := tprint(format_string, ..args);
        MessageBoxW(null, utf8_to_wide(message,, allocator = temp), utf8_to_wide("Fatal Error",, allocator = temp), MB_OK);
        exit(1);
    } else {
        panic(format_string, ..args);
    }
} @PrintLike

unimplemented :: (loc := #caller_location) {
    print("!!!! Unimplemented at %\n", loc);
}

mouse_buttons :: inline () -> [5] *Mouse_Button_State {
    return .[ *mouse.left, *mouse.middle, *mouse.right, *mouse.x1, *mouse.x2 ];
}

begin_mouse_frame :: () {
    mouse.wheel_pixels = .{};
    mouse.smooth_scroll = context.config.settings.smooth_scrolling;
    for button : mouse_buttons() {
        button.just_pressed  = false;
        button.just_released = false;
        button.just_double_clicked = false;
        button.just_triple_clicked = false;
    }
}

reset_mouse_state :: () {
    for button : mouse_buttons() button.* = .{};
    mouse.mods = 0;
    mouse.wheel_y_mode = .none;
    mouse.wheel_zoom_remainder = 0;
    mouse.wheel_pixels = .{};
    mouse.smooth_scroll = context.config.settings.smooth_scrolling;
    #if OS == .MACOS then platform_reset_scroll_gesture();
}

update_mouse_button :: (event: SDL_MouseButtonEvent) {
    buttons := mouse_buttons();
    index := cast(int) event.button - 1;  // SDL button indices start at 1
    if index < 0 || index >= buttons.count return;

    button := buttons[index];
    if event.down {
        button.is_down = true;
        button.just_pressed = true;
        click := ifx event.clicks > 0 then (event.clicks - 1) % 3 + 1 else 1;
        button.just_double_clicked = click == 2;
        button.just_triple_clicked = click == 3;
        button.last_down_pos = .{ event.x, event.y };
    } else {
        // A shortcut may have consumed the press
        if button.is_down then button.just_released = true;
        button.is_down = false;
        button.is_dragging = false;
    }
}

handle_mouse_wheel :: (wheel: SDL_MouseWheelEvent) {
    if wheel.x == 0 && wheel.y == 0 return;

    if mouse.wheel_y_mode == .none || frame_time64 - mouse.last_wheel_time64 > 0.25 {
        zoom_mod := ifx OS == .MACOS then SDL_KMOD_GUI else SDL_KMOD_CTRL;
        mouse.wheel_y_mode = ifx (mouse.mods & zoom_mod) != 0 then .zooming else .scrolling;
        mouse.wheel_zoom_remainder = 0;
    }

    mouse.last_wheel_time64 = frame_time64;

    if mouse.wheel_y_mode == .zooming {
        y := ifx wheel.direction == .FLIPPED then -wheel.y else wheel.y;
        mouse.wheel_zoom_remainder += y;
        steps := cast(int) mouse.wheel_zoom_remainder;
        if steps != 0 {
            mouse.wheel_zoom_remainder -= cast(float) steps;
            adjust_zoom(steps);
        }
        return;
    }

    distance := WHEEL_SCROLL_LINES * get_line_height();

    mouse.wheel_pixels.x -= wheel.x * distance;
    if mouse.mods & SDL_KMOD_SHIFT {
        mouse.wheel_pixels.x += wheel.y * distance;
    } else {
        mouse.wheel_pixels.y += wheel.y * distance;
    }
}

window_point_to_pixels :: (x: float, y: float) -> Vector2 {
    w, h: s32;
    if !SDL_GetWindowSize(window, *w, *h) || w <= 0 || h <= 0 return .{ -1, -1 };

    scale_x := cast(float) window_width  / cast(float) w;
    scale_y := cast(float) window_height / cast(float) h;

    return .{ x * scale_x, cast(float) window_height - y * scale_y };
}

update_mouse_pointer :: () {
    if SDL_GetMouseFocus() != window && !(SDL_GetWindowFlags(window) & SDL_WINDOW_MOUSE_CAPTURE) {
        mouse.pointer = .{ -1, -1 };
        return;
    }

    p: Vector2;
    SDL_GetMouseState(*p.x, *p.y);
    mouse.pointer = window_point_to_pixels(p.x, p.y);

    for button : mouse_buttons() {
        button.is_dragging = button.is_down && !button.just_pressed && p != button.last_down_pos;
    }
}

shift_pressed :: inline () -> bool {
    return (SDL_GetModState() & SDL_KMOD_SHIFT) != 0;
}

ctrl_or_cmd_pressed :: inline () -> bool {
    #if OS == .MACOS {
        return (SDL_GetModState() & SDL_KMOD_GUI) != 0;
    } else {
        return (SDL_GetModState() & SDL_KMOD_CTRL) != 0;
    }
}

current_time_consensus_backwards_compatible :: () -> Apollo_Time {
    #if WINDOWS7 {
        #assert OS == .WINDOWS;
        // GetSystemTimePreciseAsFileTime is only supported in Windows 8+
        // and that's what Apollo_Time uses.
        // TODO: remove when we drop support for Windows 7
        ft_now: FILETIME;
        GetSystemTimeAsFileTime(*ft_now);

        apollo := filetime_to_apollo(ft_now);
        return apollo;
    } else {
        return current_time_consensus();
    }
}

fill_in_missing_default_themes :: () {
    for theme : BUILTIN_THEMES {
        theme_file := tprint("%/%.focus-theme", themes_dir, theme.name);
        if !file_exists(theme_file) then write_entire_file(theme_file, theme.contents);
    }
}

is_main_window_drop :: (drop_window_id: SDL_WindowID, window_id: SDL_WindowID) -> bool {
    // Cocoa sends windowless drop events for files opened through Finder.
    return drop_window_id == window_id || (OS == .MACOS && drop_window_id == 0);
}

clear_pending_file_drop :: () {
    for path : file_drop.pending_files  free(path);
    array_reset_keeping_memory(*file_drop.pending_files);
    file_drop.has_position = false;
}

finish_file_drop :: () {
    defer clear_pending_file_drop();
    if !file_drop.pending_files return;

    pane: *Editor_Pane;
    if file_drop.has_position && editors_get_layout() == .Multi {
        p := window_point_to_pixels(file_drop.position.x, file_drop.position.y);
        for gather_leaf_pane_rects() {
            if point_within(p, it.rect) {
                pane = it.pane;
                break;
            }
        }
    }

    for path : file_drop.pending_files {
        if pane {
            editors_open_file_in_pane(path, pane);
        } else {
            editors_open_file(path);
        }
    }
}

calculate_hash: (bytes: [] u8) -> u64 = calculate_meow_hash;

// Important directories
config_dir:   string;
data_dir:     string;
temp_dir:     string;
projects_dir: string;
themes_dir:   string;

focus_executable_args: [] string;

window: *SDL_Window;
wake_event_type: u32;

window_generic_title: string = ---;
window_width  := 0;
window_height := 0;
dpi_scale := 1.0;

redraw_requested := true;  // set to true to render the first frame
should_quit      := false;

should_reload_workspace := false;

frame_time:   Apollo_Time;          // ever-increasing time since start in seconds
frame_time64: float64;              // for when we don't need as much precision
frame_dt: float64 = MAX_FRAME_DT;   // time delta since the last frame
MAX_FRAME_DT:   float64 : (1.0 / 60);
QUICK_FRAME_DT: float64 : (1.0 / 300);  // sorry 300Hz monitor users

EDIT_GROUP_TIMEOUT :: 0.3;  // for undo/redo

screen: Rect;  // contains the current working area rect for convenience

mouse: Mouse_State;

Mouse_State :: struct {
    pointer: Vector2;
    scroll_x_delta: s32; // These values are only set if the mousewheel is being used to scroll:
    scroll_y_delta: s32; // if it's being used for something else then these will be zero.
    smooth_scroll: bool;

    left:   Mouse_Button_State;
    right:  Mouse_Button_State;
    middle: Mouse_Button_State;
    x1: Mouse_Button_State;
    x2: Mouse_Button_State;

    mods: SDL_Keymod;

    wheel_pixels: Vector2;
    wheel_zoom_remainder: float;
    last_wheel_time64: float64;
    wheel_y_mode : enum {
        none;
        scrolling;
        zooming;
    }
}

Mouse_Button_State :: struct {
    is_down:             bool;
    is_dragging:         bool;
    just_pressed:        bool;
    just_released:       bool;
    just_double_clicked: bool;
    just_triple_clicked: bool;

    last_down_pos: Vector2;
}

WHEEL_SCROLL_LINES :: 6;

workspace_members: [..] Workspace_Member;
unique_project_dirs: [..] string;

Workspace_Member :: struct {
    path: string;
    name: string;           // a view into path
    path_prefix_len: s64;   // display prefix for directory members
    is_directory: bool;
}

active_global_widget: Active_Global_Widget = .editors;

Active_Global_Widget :: enum {
    editors;
    finder;
    build_panel;
    open_file_dialog;
    delete_file_dialog;
    go_to_line_dialog;
    commands_dialog;
    switch_to_project_dialog;
    unsaved_buffers_dialog;
    confirm_overwrite_dialog;
    kill_running_command_dialog;
    theme_dialog;
    language_dialog;
}

Builtin_Theme :: struct {
    name: string;
    contents: string;
}

BUILTIN_THEMES :: #run -> [] Builtin_Theme {
    themes: [..] Builtin_Theme;

    visitor :: (info: *File_Visit_Info, themes: *[..] Builtin_Theme) {
        full_path := info.full_name;
        path, basename, extension, name := path_decomp(full_path);
        if extension != "focus-theme" return;
        file_contents, success := read_entire_file(full_path);
        if !success return;
        array_add(themes, Builtin_Theme.{ name = basename, contents = file_contents });
    }
    visit_files("config/themes", recursive = false, *themes, visitor, visit_files = true, visit_directories = false);

    return themes;
}

file_drop: struct {
    pending_files: [..] string;
    position: Vector2;
    has_position: bool;
};

#if CPU == .X64 {
    cpu_info: Cpu_X86;
}

focus_allocator: Allocator;


#load "actions.jai";
#load "layout.jai";
#load "editors.jai";
#load "buffer.jai";
#load "build_system.jai";
#load "draw.jai";
#load "pointer_image.jai";
#load "files.jai";
#load "file_watcher.jai";
#load "fonts.jai";
#load "workspace.jai";
#load "config.jai";
#load "config_parser.jai";
#load "config_migrator.jai";
#load "config_snapshot.jai";
#load "colors.jai";
#load "keymap.jai";
#load "session.jai";
#load "startup_trace.jai";
#load "projects.jai";
#load "hash.jai";
#load "user_messages.jai";
#load "deferred_actions.jai";
#load "history.jai";
#load "registry.jai";
#load "render.jai";
#load "render_text.jai";

#load "utils/array.jai";
#load "utils/aho_corasick.jai";
#load "utils/char.jai";
#load "utils/fifo_queue.jai";
#load "utils/fuzzy_match.jai";
#load "utils/ring_buffer.jai";
#load "utils/utils.jai";
#load "utils/unicode.jai";
#load "utils/rw_lock.jai";
#load "utils/threadsafe_table.jai";

#load "widgets/generic_choice_dialog.jai";
#load "widgets/generic_confirm_dialog.jai";
#load "widgets/text_input.jai";
#load "widgets/open_file_dialog.jai";
#load "widgets/delete_file_dialog.jai";
#load "widgets/go_to_line_dialog.jai";
#load "widgets/finder.jai";
#load "widgets/unsaved_buffers.jai";
#load "widgets/commands.jai";
#load "widgets/switch_to_project.jai";
#load "widgets/confirm_overwrite.jai";
#load "widgets/kill_running_command.jai";
#load "widgets/theme_dialog.jai";
#load "widgets/language_dialog.jai";
#load "widgets/color_preview.jai";
#load "widgets/color_picker.jai";

#load "langs/common.jai";
#load "langs/jai.jai";
#load "langs/c.jai";
#load "langs/cpp.jai";
#load "langs/css.jai";
#load "langs/csharp.jai";
#load "langs/d.jai";
#load "langs/dart.jai";
#load "langs/focus_config.jai";
#load "langs/glsl.jai";
#load "langs/hlsl.jai";
#load "langs/golang.jai";
#load "langs/java.jai";
#load "langs/js.jai";
#load "langs/json.jai";
#load "langs/toml.jai";
#load "langs/lua.jai";
#load "langs/luau.jai";
#load "langs/odin.jai";
#load "langs/powershell.jai";
#load "langs/python.jai";
#load "langs/renpy.jai";
#load "langs/shell.jai";
#load "langs/xml.jai";
#load "langs/todo.jai";
#load "langs/yang.jai";
#load "langs/zig.jai";
#load "langs/uxntal.jai";
#load "langs/rust.jai";
#load "langs/markdown.jai";
#load "langs/batch.jai";
#load "langs/swift.jai";
#load "langs/ini.jai";
#load "langs/diff.jai";

#load "repetition_tester.jai";

#if OS == .WINDOWS {
    #load "platform/windows.jai";
    #import "Windows_Utf8";
} else #if OS == .LINUX {
    #load "platform/linux.jai";
} else #if OS == .MACOS {
    #load "platform/macos.jai";
} else {
    #assert false, "Unsupported OS";
}

#if CPU == .X64 {
    #import "Machine_X64";
}

using Basic :: #import "Basic"()(MEMORY_DEBUGGER = DEBUG);
#import "Atomics";
#import "Bucket_Array";
#import "Compiler";
#import "File";
#import "File_Utilities";
#import "File_Watcher";
#import "Flat_Pool";
#import "freetype";
#import "Math";
#import "Process";
#import "Reflection";
#import "Sloppy_Math";
#import "System";
#import "String";
#import "Sort";
#import "Thread";
#import "Text_File_Handler";
#import "Unicode";
#import "Hash_Table";

re   :: #import "uniform";
Hash :: #import "Hash";

// NOTE to future self: remove `.NeverCapture` from `BASE_REGEX_FLAGS` if we ever want to have
//                      find-and-replace with regex capture support
BASE_REGEX_FLAGS : re.ParseFlags : (.LikePerl | .NeverCapture) & ~.OneLine;

// #if DEBUG {
//     #import "Tracy";
// }

File_Async :: #import "File_Async";

#import "SDL3";

MAX_BUFFER_SIZE_FOR_HIGHLIGHTS :: 5 * 1024 * 1024;

MIN_WINDOW_WIDTH  :: 100;
MIN_WINDOW_HEIGHT :: 100;

DOUBLE_CLICK_SPEED     :: 0.3;  // how many seconds between clicks to consider it a double click

#if OS == .LINUX {
    /*
     * EXTREME JANK - nuke once the Jai standard library no longer depends on libc
     */
    libc :: #system_library "libc";
    focus_memcpy :: (dst: *void, src: *void, size: s64) -> *void #foreign libc "memmove";

    // For now this is commented out, just in case this is needed in the future I will leave it here :)
    // Does not compile otherwise since jai beta 0.2.022 added "libc" in module "System"
    //
    // libc :: #system_library "libc";
} else {
    focus_memcpy :: memcpy;
}

#if OS == .MACOS && CPU == .ARM64 {
    // Freetype needs this when linking. I don't know...
    #program_export
    __chkstk_darwin :: () #c_call {}
}


#scope_file

allow_window_event_redraw := false;

