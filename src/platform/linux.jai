platform_apply_config :: () {
}

platform_setup :: inline () {
    app_id     :: "dev.focus-editor.focus";  // needs to be lower-case as (some?) Wayland compositors seem to lower-case app ids anyway and we need the desktop entry file name to match the app id
    app_ver_id :: 3;   // ID that we can increment if we need to change the desktop entry in any way
    ver_id     :: #run sprint("%-%", app_id, app_ver_id);
    ver_id_key :: #run sprint("X-Focus-Ver-Id=%", ver_id);

    focus_crash_report_directory = linux_data_dir_path;

    if !SDL_SetAppMetadata("Focus", temp_c_string(VERSION), app_id) {
        log_error("SDL_SetAppMetadata: %", SDL_GetErrorString());
    }

    signal(SIGPIPE, SIG_IGN);

    // A user desktop entry would shadow the launcher installed by the package.
    if file_exists(tprint("/usr/share/applications/%.desktop", app_id)) return;

    data_dir := platform_data_dir();
    defer free(data_dir);

    make_directory_if_it_does_not_exist(data_dir);

    icon_path := sprint("%/%.png", data_dir, ver_id);
    defer free(icon_path);
    if !file_exists(icon_path) write_entire_file(icon_path, icon_png);

    // The name of the desktop entry file must match the app id
    desktop_dir := tprint("%/applications", linux_xdg_base_path(.DATA_HOME));
    make_directory_if_it_does_not_exist(desktop_dir, recursive = true);
    desktop_entry_path := sprint("%/%.desktop", desktop_dir, app_id);
    defer free(desktop_entry_path);

    needs_new_desktop_entry := false;
    data, success := read_entire_file(desktop_entry_path);
    if success {
        pos := find_index_from_left(data, ver_id_key);
        if pos < 0 {
            needs_new_desktop_entry = true;
        } else {
            while (pos > 0) && (data[pos - 1] != #char "\n") {
                pos = find_index_from_left(data, ver_id_key, pos + 1);
            }
            if pos >= 0 {
                pos += ver_id_key.count;
                s := slice(data, pos, data.count - pos);
                needs_new_desktop_entry = (s.count == 0) || ((s.count > 0) && (s[0] != #char "\n"));
            } else {
                needs_new_desktop_entry = true;
            }
        }
    } else {
        needs_new_desktop_entry = true;
    }

    if needs_new_desktop_entry {
        desktop_entry_fmt := #string DONE
[Desktop Entry]
Version=1.0
Type=Application
Name=Focus editor (application icon entry)
Terminal=false
NoDisplay=true
DBusActivatable=false
Exec=focus
Icon=%
StartupWMClass=%
%
DONE;
        desktop_entry_data := sprint(desktop_entry_fmt, icon_path, app_id, ver_id_key);
        write_entire_file(desktop_entry_path, desktop_entry_data);
        free(desktop_entry_data);
    }
}

platform_data_dir :: () -> string {
    path := linux_data_dir_path();
    data_dir := ifx DEBUG then sprint("%/debug", path) else copy_string(path);
    make_directory_if_it_does_not_exist(data_dir, true);

    return data_dir;
}

platform_config_dir :: () -> string {
    config_dir := sprint("%/focus-editor", linux_xdg_base_path(.CONFIG_HOME));
    #if DEBUG {
        config_dir = sprint("%/debug", config_dir);
    }
    make_directory_if_it_does_not_exist(config_dir, true);

    return config_dir;
}

platform_set_window_icon :: (window: *SDL_Window) {
    width, height, channels: s32;
    pixels := stbi_load_from_memory(icon_png.data, xx icon_png.count, *width, *height, *channels, 4);
    if !pixels {
        log_error("Could not decode the Linux window icon.");
        return;
    }
    defer stbi_image_free(pixels);

    surface := SDL_CreateSurfaceFrom(width, height, .RGBA32, pixels, width * 4);
    if !surface {
        log_error("SDL_CreateSurfaceFrom (window icon): %", SDL_GetErrorString());
        return;
    }
    defer SDL_DestroySurface(surface);

    if !SDL_SetWindowIcon(window, surface) {
        log("SDL_SetWindowIcon: %", SDL_GetErrorString());
    }
}


platform_enumerate_logical_drives :: () -> [] string {
    logical_drives: [..]string;

    pw := getpwuid(getuid());
    array_add(*logical_drives, "/");
    array_add(*logical_drives, to_string(pw.pw_dir));

    return logical_drives;
}

platform_get_save_file_name :: (name := "") -> string, bool {
    return "", false;
}

platform_find_font_by_name :: (name: string, allocator := temp) -> bool, string {
    found, path := fc_find_font(name, allocator);
    return found, path;
}

platform_get_fonts_dir :: () -> string {
    return "/usr/share/fonts";
}

platform_open_in_explorer :: (path: string, reveal := false) {
    command := ifx reveal then context.config.linux.explorer_reveal_command else context.config.linux.explorer_command;
    if command {
        args := break_command_into_strings(replace(command, "%s", path,, temp));
        if !args {
            if reveal then add_user_error("Could not reveal '%' in the file manager: explorer_reveal_command is empty after parsing.", path);
            return;
        }
        error := launch_explorer_command(..args);
        if error {
            if reveal then add_user_error("Could not reveal '%' in the file manager: %", path, error);
            else log_error("%", error);
        }
        return;
    }

    if reveal {
        reveal_in_file_manager(path);
    } else {
        if !SDL_OpenURL(explorer_file_uri(path)) {
            log_error("Could not open '%' in the file manager: %", path, SDL_GetErrorString());
        }
    }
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

platform_set_border_color :: inline () {
}

platform_get_troubleshooting_info :: () -> string /* temp */ {
    push_allocator(temp);

    env_check :: (sb: *String_Builder, names: .. *u8) {
        for name : names {
            val := getenv(name);
            print_to_builder(sb, "  % : %\n", to_string(name), ifx val then to_string(val) else "<not set>");
        }
    }

    env_check_by_prefix :: (sb: *String_Builder, prefixes: .. *u8) {
        for prefix : prefixes {
            ptr := environ;
            while ptr.* {
                defer ptr += 1;
                parts := split(to_string(ptr.*), "=", 2,, allocator = temp);
                if parts.count != 2 continue;
                if !starts_with(parts[0], to_string(prefix)) continue;
                print_to_builder(sb, "  % : %\n", parts[0], parts[1]);
            }
        }
    }

    get_loaded_libs :: (sb: *String_Builder) {
        fd := open("/proc/self/maps", O_RDONLY);
        if fd < 0 {
            print_to_builder(sb, "Failed to open '/proc/self/maps': %\n", errno());
            return;
        }
        defer close(fd);

        data: [..] u8;
        buff: [4096] u8;
        while true {
            rs := read(fd, buff.data, buff.count);
            if rs < 0 {
                print_to_builder(sb, "Failed to read data from '/proc/self/maps': %\n", errno());
                return;
            }
            if !rs break;
            array_reserve(*data, data.count + rs);
            focus_memcpy(data.data + data.count, buff.data, rs);
            data.count += rs;
        }

        libs: [..] string;
        lines := split(to_string(data.data, data.count), "\n",, allocator = temp);
        for line : lines {
            parts := split(line, " ", 6,, allocator = temp);
            if parts.count != 6 continue;
            if parts[1].count != 4 continue;
            if parts[1][2] != #char "x" continue;

            lib := trim(parts[5]);
            if !starts_with(lib, "/") continue;

            found := false;
            for l : libs {
                if l == lib {
                    found = true;
                    break;
                }
            }
            if !found array_add(*libs, lib);
        }

        for libs  print_to_builder(sb, "  %\n", it);
    }

    sb: String_Builder;

    print_to_builder(*sb, "Kernel:\n");
    result, output := run_command("uname", "-a", capture_and_return_output = true);
    print_to_builder(*sb, "  %\n", ifx result.exit_code == 0 then trim(output) else tprint(">> failed to run `uname -a`: %", result));

    print_to_builder(*sb, "OS information:\n");
    os_data, ok := read_entire_file("/etc/os-release");
    if !ok {
        print_to_builder(*sb, "  >> failed to read '/etc/os-release'\n");
    } else {
        lines := split(os_data, "\n",, allocator = temp);
        for lines {
            line := trim(it);
            if line print_to_builder(*sb, "  %\n", line);
        }
    }
    print_to_builder(*sb, "\n");

    print_to_builder(*sb, "Interesting things in the environment:\n");
    env_check_by_prefix(*sb, "SDL_");
    env_check(*sb, "DISPLAY", "WAYLAND_DISPLAY");
    env_check(*sb, "DESKTOP_SESSION", "XDG_SESSION_DESKTOP", "XDG_CURRENT_DESKTOP");
    env_check(*sb, "XCURSOR_THEME", "XCURSOR_SIZE");
    env_check(*sb, "LD_LIBRARY_PATH", "LD_PRELOAD");
    env_check(*sb, "PATH");
    print_to_builder(*sb, "\n");

    print_to_builder(*sb, "Loaded libraries:\n");
    get_loaded_libs(*sb);
    print_to_builder(*sb, "\n");

    print_to_builder(*sb, "SDL information:\n");
    version := SDL_GetVersion();
    print_to_builder(*sb, "  runtime version    : %.%.%\n",
                     version / 1000000, (version / 1000) % 1000, version % 1000);
    video_driver := SDL_GetCurrentVideoDriver();
    print_to_builder(*sb, "  active video driver: %\n",
                     ifx video_driver then to_string(video_driver) else "<none>");
    print_to_builder(*sb, "\n");

    ret := builder_to_string(*sb);
    log("Troubleshooting data: % bytes", ret.count);
    return ret;
}

#scope_file

Linux_XDG_Directory :: enum {
    DATA_HOME;
    CONFIG_HOME;
}

linux_xdg_base_path :: (dir: Linux_XDG_Directory) -> string {
    env_name := ifx dir == .DATA_HOME then "XDG_DATA_HOME" else "XDG_CONFIG_HOME";
    env_path := getenv(env_name.data);
    if env_path {
        path := to_string(env_path);
        if path && path[0] == #char "/" {
            if path.count > 1 && path[path.count - 1] == #char "/" then path.count -= 1;
            return path;
        }
    }

    pw := getpwuid(getuid());
    if pw {
        home := to_string(pw.pw_dir);
        if home.count > 1 && home[home.count - 1] == #char "/" then home.count -= 1;
        subdir := ifx dir == .DATA_HOME then ".local/share" else ".config";
        return tprint("%/%", home, subdir);
    }

    return path_strip_filename(get_path_of_running_executable());
}

linux_data_dir_path :: () -> string {
    return tprint("%/focus-editor", linux_xdg_base_path(.DATA_HOME));
}

explorer_file_uri :: (path: string) -> *u8 {
    PREFIX :: "file://";
    HEX :: "0123456789ABCDEF";
    uri := talloc_string(PREFIX.count + path.count * 3 + 1);
    memcpy(uri.data, PREFIX.data, PREFIX.count);
    pos := PREFIX.count;
    for path {
        if is_alpha(it) || (#char "0" <= it && it <= #char "9") || it == #char "/" ||
            it == #char "-" || it == #char "." || it == #char "_" || it == #char "~" {
            uri[pos] = it;
            pos += 1;
        } else {
            uri[pos    ] = #char "%";
            uri[pos + 1] = HEX[it >> 4];
            uri[pos + 2] = HEX[it & 0xF];
            pos += 3;
        }
    }
    uri[pos] = 0;
    return uri.data;
}

reveal_in_file_manager :: (path: string) {
    if try_reveal_with_desktop_command(path) return;

    // The URI encoder escapes quotes and backslashes, so the URI can be placed in a GVariant string literal.
    uris := tprint("['%']", to_string(explorer_file_uri(path)));
    error := launch_explorer_command("gdbus", "call", "--session", "--timeout", "5",
        "--dest", "org.freedesktop.FileManager1", "--object-path", "/org/freedesktop/FileManager1",
        "--method", "org.freedesktop.FileManager1.ShowItems", uris, "''");
    if error then add_user_error("Could not reveal '%' in the file manager: %", path, error);
}

try_reveal_with_desktop_command :: (path: string) -> bool {
    result, output, errors := run_command("xdg-mime", "query", "default", "inode/directory", capture_and_return_output = true);
    defer free(output);
    defer free(errors);
    if result.type != .EXITED || result.exit_code != 0 return false;

    desktop_file := trim(output);
    if !ends_with(desktop_file, ".desktop") return false;
    if find_index_from_left(desktop_file, "/") < 0 {
        desktop_file = tprint("/usr/share/applications/%", desktop_file);
    }

    data, loaded := read_entire_file(desktop_file);
    if !loaded return false;
    defer free(data);

    remaining := data;
    while remaining {
        _, line:, remaining = split_from_left(remaining, cast(u8) #char "\n");
        if !begins_with(line, "Exec=") continue;
        args := break_command_into_strings(advance(line, 5));
        if !args return false;

        exec := args[0];
        name := advance(exec, find_index_from_right(exec, "/") + 1);
        if name == "dolphin" || name == "nautilus" {
            error := launch_explorer_command(exec, "--select", path);
            return !error;
        }
        return false;
    }
    return false;
}

launch_explorer_command :: (args: .. string) -> error: string {
    argv := NewArray(args.count + 1, *u8,, temp);
    for args argv[it_index] = temp_c_string(it);
    argv[args.count] = null;

    props := SDL_CreateProperties();
    defer SDL_DestroyProperties(props);
    if !props || !SDL_SetPointerProperty(props, SDL_PROP_PROCESS_CREATE_ARGS_POINTER, argv.data) ||
        !SDL_SetBooleanProperty(props, SDL_PROP_PROCESS_CREATE_BACKGROUND_BOOLEAN, true) {
        return tprint("Could not set up command '%': %", args[0], SDL_GetErrorString());
    }

    process := SDL_CreateProcessWithProperties(props);
    if !process return tprint("Could not launch command '%': %", args[0], SDL_GetErrorString());

    SDL_DestroyProcess(process);
    return "";
}

#import "POSIX";
#import "stb_image";
#load "linux_fontconfig.jai";

// Application icon
icon_png :: #run -> string {
    data, success := read_entire_file("images/focus.png");
    assert(success, "Failed to read Linux icon!");
    return data;
};

environ: **u8 #elsewhere;  // provided by the C runtime
