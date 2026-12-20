#import "Basic";
#import "Bindings_Generator";
#import "Compiler";
#import "File";
#import "File_Utilities";
#import "String";

#if OS == .WINDOWS {
    Windows :: #import "Windows";
}

SDL_HEADERS :: string.[
    "SDL3/SDL_main.h",
    "SDL3/SDL_init.h",
    "SDL3/SDL_version.h",
    "SDL3/SDL_error.h",
    "SDL3/SDL_hints.h",
    "SDL3/SDL_properties.h",
    "SDL3/SDL_video.h",
    "SDL3/SDL_events.h",
    "SDL3/SDL_keyboard.h",
    "SDL3/SDL_mouse.h",
    "SDL3/SDL_clipboard.h",
    "SDL3/SDL_dialog.h",
    "SDL3/SDL_messagebox.h",
    "SDL3/SDL_timer.h",
    "SDL3/SDL_gpu.h",
];

#run,stallable {
    set_build_options_dc(.{do_output = false});

    args := get_build_options().compile_time_command_line;
    if !generate_sdl3(args) {
        compiler_set_workspace_status(.FAILED);
    }
}

generate_sdl3 :: (args: [] string) -> bool {
    if args.count < 3 {
        log_error("Usage: jai generate.jai - <SDL source root> <archive directory> <output.jai> [-vulkan]");
        return false;
    }

    state: Visitor_State;
    raw_vulkan := false;
    for args {
        if it_index < 3 continue;
        if it == {
            case "-vulkan";      raw_vulkan = true;
            case;
                log_error("Unknown option: %", it);
                return false;
        }
    }

    #if OS == .WINDOWS {
        LIBRARY_NAME   :: "SDL3-static";
        LIBRARY_SUFFIX :: ".lib";
    } else #if OS == .LINUX || OS == .MACOS {
        LIBRARY_NAME   :: "libSDL3";
        LIBRARY_SUFFIX :: ".a";
    } else {
        #assert(false);
    }

    source_root, source_ok := get_absolute_path(args[0]);
    archive_dir, archive_ok := get_absolute_path(args[1]);
    if !source_ok || !archive_ok {
        log_error("Could not resolve the SDL source or archive directory.");
        return false;
    }

    include_dir := tprint("%/include", source_root);
    if !file_exists(tprint("%/SDL3/SDL_version.h", include_dir)) {
        log_error("SDL3 headers not found under %", include_dir);
        return false;
    }

    archive_path := tprint("%/%%", archive_dir, LIBRARY_NAME, LIBRARY_SUFFIX);
    if !file_exists(archive_path) {
        log_error("Static SDL archive not found: %", archive_path);
        return false;
    }

    opts: Generate_Bindings_Options;

    #if OS == .WINDOWS {
        msvc_include := to_string(Windows.getenv("INCLUDE"));
        if !msvc_include {
            log_error("INCLUDE is empty. Run from an x64 Visual Studio developer shell.");
            return false;
        }

        array_add(*opts.system_include_paths, ..get_default_system_include_paths());
        for split(msvc_include, ";") {
            if it array_add(*opts.system_include_paths, it);
        }
    }

    array_add(*opts.library_search_paths, archive_dir);
    array_add(*opts.libraries, .{filename = LIBRARY_NAME, identifier = "sdl3"});
    opts.static_library_suffix = LIBRARY_SUFFIX;

    array_add(*opts.include_paths, include_dir);
    array_add(*opts.source_files, ..SDL_HEADERS);
    array_add(*opts.extra_clang_arguments, "-x", "c", "-DSDL_MAIN_HANDLED=1");
    if raw_vulkan array_add(*opts.source_files, "SDL3/SDL_vulkan.h");

    opts.strip_flags |= .INLINED_FUNCTIONS;
    opts.try_to_preserve_comments = false;
    opts.visitor_with_data = visit_sdl3;
    opts.visitor_data = *state;
    opts.footer = "\n#assert(size_of(SDL_Event) == 128);\n";

    // Raw output can be generated outside the module before splitting it into shared/platform files.
    #if OS == .WINDOWS     LIBRARY_PATH :: "bin/windows_x64/SDL3-static";
    else #if OS == .LINUX  LIBRARY_PATH :: "bin/linux_x64/libSDL3";
    else #if OS == .MACOS  LIBRARY_PATH :: "bin/macos/libSDL3";
    opts.generate_library_declarations = false;
    opts.footer = tprint("%\nsdl3 :: #library,no_dll \"%\";\n", opts.footer, LIBRARY_PATH);

    return generate_bindings(opts, args[2]);
}

Visitor_State :: struct {
    event_type:  *Enum;
}

visit_sdl3 :: (decl: *Declaration, parent: *Declaration, data: *void) -> Declaration_Visit_Result {
    state := cast(*Visitor_State) data;

    if !parent {
        // shared.jai supplies the Jai flag enums and their named constants.
        if (decl.kind == .TYPEDEF && (decl.name == "SDL_InitFlags" || decl.name == "SDL_WindowFlags")) ||
           (decl.kind == .MACRO_DEFINITION && (begins_with(decl.name, "SDL_INIT_") || begins_with(decl.name, "SDL_WINDOW_"))) ||
           (begins_with(decl.name, "SDL_WINDOWPOS_") && !ends_with(decl.name, "_MASK")) {
            decl.decl_flags |= .OMIT_FROM_OUTPUT;
            return .STOP;
        }

        if decl.kind == .ENUM && decl.name == "SDL_EventType" {
            state.event_type = cast(*Enum) decl;
        }
    } else if parent.name == "SDL_Event" &&
              decl.kind == .DECLARATION && decl.name == "type" {
        assert(state.event_type && state.event_type.type.size == decl.type.size);
        change_type_to_enum(decl, state.event_type);
    }

    return .RECURSE;
}
