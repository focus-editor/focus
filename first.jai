MIN_COMPILER_VERSION :: Version_Info.{ major = 0, minor = 3, micro = 3  };
MAX_COMPILER_VERSION :: Version_Info.{ major = 0, minor = 3, micro = 99 };

// VERSION      :: #run -> string {
//     result, revision := run_command("git", "rev-parse", "--short", "HEAD", capture_and_return_output = true);
//     if revision return sprint("0.3.9-%", trim(revision));
//     return "0.3.9-dev";
// }
// RELEASE_DATE :: #run -> string {
//     current_time := to_calendar(current_time_consensus());
//     return calendar_to_string(current_time);
// }

// NOTE: Uncomment when releasing, comment out when not releasing
VERSION :: "0.3.9-sdl";
RELEASE_DATE :: "30 December 2026";

#run,stallable build();

build :: () {
    check_compiler_version();

    options := get_build_options();
    options.minimum_os_version = .{10, 14};
    #if OS == .MACOS options.minimum_os_version = MACOS_MINIMUM;
    options.temporary_storage_size = 4 * 1024 * 1024;  // for the main thread
    args := options.compile_time_command_line;

    import_path: [..] string;
    array_add(*import_path, "modules");
    array_add(*import_path, ..options.import_path);
    options.import_path = import_path;

    set_build_options_dc(.{do_output=false});

    optimized := false;
    windows7  := false;
    macos_build: enum { NATIVE; UNIVERSAL; SLICE; };
    package_format: string;
    set_optimization(*options, .DEBUG);
    options.arithmetic_overflow_check = .FATAL;
    build_dir := "build_debug";
    options.output_executable_name = "focus";

    success:, plugins_to_create:, args = parse_plugin_arguments(args);
    if !success {
        compiler_report("Failed to parse plugin arguments.\n");
        exit(1);
    }

    for arg: args {
        if arg == {
          case "release";
            optimized = true;
            build_dir = "build_release";
            set_optimization(*options, .OPTIMIZED);
            options.llvm_options.enable_split_modules = false;
            options.array_bounds_check = .ON;
            options.null_pointer_check = .ON;
            options.arithmetic_overflow_check = .OFF;
            options.stack_trace = false;
          case "debug";
          case "universal";
            if macos_build != .SLICE macos_build = .UNIVERSAL;
          case "__universal_slice";
            macos_build = .SLICE;
          case "no_output";
            options.output_type = .NO_OUTPUT;
          case "windows7";
            windows7 = true;
            options.output_executable_name = "focus_windows7";
          case "package=deb"; #through;
          case "package=rpm";
            if package_format {
                compiler_report("Specify only one package format\n");
                exit(1);
            }
            package_format = ifx arg == "package=deb" then "deb" else "rpm";
          case;
            compiler_report(tprint("Invalid build argument #%, '%'. Expected debug, release, universal, no_output, package=deb, package=rpm.\n", it_index+1, arg));
        }
    }

    if macos_build != .NATIVE && (OS != .MACOS || !optimized || options.output_type == .NO_OUTPUT) {
        compiler_report("Universal packaging requires a macOS release build with executable output.\n");
        exit(1);
    }

    if package_format && (OS != .LINUX || !optimized || options.output_type == .NO_OUTPUT) {
        compiler_report("Packaging requires a Linux release build with executable output.\n");
        exit(1);
    }

    other_binary: string;
    #if OS == .MACOS {
        if macos_build == .SLICE {
            options.output_executable_name = tprint("%-%", options.output_executable_name, MACOS_ARCH);
        } else if macos_build == .UNIVERSAL {
            // The embedded config hits Jai's cross-architecture limit for compile-time assembly.
            command: [..] string;
            array_add(*command, "/usr/bin/arch", tprint("-%", MACOS_OTHER_ARCH), get_toplevel_command_line()[0],
                      tprint("%/first.jai", #filepath), "-", "__universal_slice");
            array_add(*command, ..options.compile_time_command_line);
            if !run_macos_packaging_command(..command) {
                compiler_report(tprint("Could not build the % slice. Universal builds require Apple Silicon and Rosetta.\n", MACOS_OTHER_ARCH));
                exit(1);
            }
            other_binary = tprint("%/%-%", build_dir, options.output_executable_name, MACOS_OTHER_ARCH);
        }
    }

    set_working_directory(#filepath);
    if options.output_type != .NO_OUTPUT {
        built := build_shaders();
        if !built exit(1);
    }

    options.output_path = build_dir;
    make_directory_if_it_does_not_exist(build_dir);

    #if OS == .WINDOWS {
        options.use_custom_link_command = true;
    }

    w := compiler_create_workspace(options.output_executable_name);
    set_build_options(options, w);
    #if OS == .WINDOWS {
        set_build_options_dc(.{append_linker_arguments = .[
            "kernel32.lib", "user32.lib", "gdi32.lib", "winmm.lib",
            "imm32.lib", "ole32.lib", "oleaut32.lib", "version.lib",
            "uuid.lib", "advapi32.lib", "setupapi.lib", "shell32.lib",
            "oldnames.lib",
        ]}, w);

        // Disable runtime console
        if optimized {
            set_build_options_dc(.{append_linker_arguments=.["/SUBSYSTEM:windows", "/ENTRY:mainCRTStartup"]}, w);

            // For tracing release builds use this:
            // set_build_options_dc(.{append_linker_arguments=.["/SUBSYSTEM:windows", "/ENTRY:mainCRTStartup", "ws2_32.lib", "msvcprtd.lib"]}, w);
        } else {
            set_build_options_dc(.{append_linker_arguments=.["ws2_32.lib", "msvcprtd.lib"]}, w);
        }
    } else #if OS == .MACOS {
        if options.output_type != .NO_OUTPUT {
            File_Utilities :: #import "File_Utilities";
            result, runtime := run_command("xcrun", "--sdk", "macosx", "clang", "--print-libgcc-file-name", capture_and_return_output = true);
            runtime = trim(runtime);
            if result.type != .EXITED || result.exit_code != 0 || !File_Utilities.file_exists(runtime) {
                compiler_report("Could not locate Xcode's Clang runtime for static SDL linking.");
                exit(1);
            }
            set_build_options_dc(.{append_linker_arguments = .[runtime, "-weak_framework", "UniformTypeIdentifiers"]}, w);
        }
    }

    success = init_plugins(plugins_to_create, *plugins, w);
    if !success {
        compiler_report("A plugin init() failed. Exiting.\n");
        exit(1);
    }

    intercept_flags: Intercept_Flags;
    for plugins if it.before_intercept it.before_intercept(it, *intercept_flags);

    compiler_begin_intercept(w, intercept_flags);

    for plugins if it.add_source it.add_source(it);

    add_build_file("src/main.jai", w);

    build_constants := tprint(#string STRING
            VERSION         :: "%";
            RELEASE_DATE    :: "%";
            DEBUG           :: %;
            WINDOWS7        :: %;
            NO_OUTPUT_BUILD :: %;
        STRING,
            VERSION,
            RELEASE_DATE,
            ifx optimized then "false" else "true",
            ifx windows7  then "true"  else "false",
            options.output_type == .NO_OUTPUT,
    );
    add_build_string(build_constants, w);

    failed := false;
    while true {
        message := compiler_wait_for_message();
        if message.workspace != w continue;

        for plugins if it.message it.message(it, message);

        if message.kind == {
            case .TYPECHECKED;
                if options.output_type != .NO_OUTPUT {
                    typechecked := cast(*Message_Typechecked) message;
                    for typechecked.structs {
                        s := it.expression.defined_type;
                        if s.name == "Settings"  register_settings_members(s, it.expression);
                    }
                    for typechecked.declarations {
                        if it.expression.name == "ADDED_SETTINGS" {
                            register_added_settings(it.expression);
                        } else if it.expression.name == "RENAMED_SETTINGS" {
                            register_renamed_settings(it.expression);
                        }
                    }
                }

            case .PHASE;
                phase_message := cast(*Message_Phase) message;
                if phase_message.phase == {
                    case .ALL_TARGET_CODE_BUILT;
                        if options.output_type == .NO_OUTPUT  exit(0);
                        check_settings();

                    case .READY_FOR_CUSTOM_LINK_COMMAND;
                        failed = !run_custom_link(message.workspace, phase_message);
                        compiler_custom_link_command_is_complete(message.workspace);
                        if failed break;
                }

            case .COMPLETE;
                m := cast(*Message_Complete) message;
                if m.error_code == .COMPILATION_FAILED then failed = true;
                break;
        }
    }

    compiler_end_intercept(w);

    for plugins if it.finish   it.finish  (it);
    for plugins if it.shutdown it.shutdown(it);

    // Don't package a build that failed compilation.
    if failed exit(1);

    #if OS == .WINDOWS {
        exe_path := tprint("%/%.exe", build_dir, options.output_executable_name);

        ico_data := create_ico_file_from_bitmap_filename("images/focus.png");
        success = set_icon_by_data(exe_path, ico_data);
        if !success {
            log_error("ERROR: Couldn't set icon for '%'\n", exe_path);
        }

        manifest_options: Manifest_Options;
        success = add_manifest_to_executable(exe_path, manifest_options);
        if !success {
            log_error("ERROR: Couldn't add manifest to executable '%'\n", exe_path);
        }
    } else #if OS == .MACOS {
        if !optimized || macos_build == .SLICE return;
        if !package_macos(tprint("%/%", build_dir, options.output_executable_name), other_binary) exit(1);
    } else #if OS == .LINUX {
        if !package_format return;

        script := tprint("%/packaging/build-%.sh", #filepath, package_format);
        binary := tprint("%/%/%", #filepath, build_dir, options.output_executable_name);
        result := run_command("sh", script, binary, VERSION);
        if result.type != .EXITED || result.exit_code != 0 {
            compiler_report(tprint("% packaging failed. See the packaging script output above.\n", package_format));
            exit(1);
        }
    }
}

build_shaders :: () -> bool {
    #if OS == .WINDOWS {
        return build_shader_set("src/shaders/compiled/windows", "dxil", .[]);
    } else #if OS == .LINUX {
        return build_shader_set(SPIRV_SHADER_DIR, "spv", SPIRV_FLAGS);
    } else #if OS == .MACOS {
        return build_shader_set("src/shaders/compiled/macos", "msl", SPIRV_FLAGS, convert_to_msl = true);
    }
}

SPIRV_SHADER_DIR :: "src/shaders/compiled/linux";
SPIRV_FLAGS :: string.["-spirv", "-DFOCUS_SPIRV=1"];

build_shader_set :: (shader_dir: string, shader_ext: string, dxc_flags: [] string, convert_to_msl := false) -> bool {
    File_Utilities :: #import "File_Utilities";
    Hash :: #import "Hash";

    Shader :: struct {
        name:    string;
        profile: string;
        entry:   string;
    }

    MAIN :: "src/shaders/main.hlsl";
    SHADERS :: Shader.[
        .{"main.vs",         "vs_6_0", "vs_main"},
        .{"main.solid",      "ps_6_0", "ps_solid"},
        .{"main.text",       "ps_6_0", "ps_text"},
        .{"main.text_lcd_r", "ps_6_0", "ps_text_lcd_r"},
        .{"main.text_lcd_b", "ps_6_0", "ps_text_lcd_b"},
        .{"main.rounded",    "ps_6_0", "ps_rounded"},
        .{"main.gradient",   "ps_6_0", "ps_gradient"},
    ];

    source, source_ok := read_entire_file(MAIN);
    if !source_ok {
        compiler_report(tprint("Could not read shader source '%'.", MAIN));
        return false;
    }
    defer free(source);

    input_hash := Hash.fnv1a_hash(source.data, source.count);
    for flag : dxc_flags {
        line := tprint("%\n", flag);
        input_hash = Hash.fnv1a_hash(line.data, line.count, input_hash);
    }

    MSL_FLAG :: "--msl";
    if convert_to_msl then input_hash = Hash.fnv1a_hash(MSL_FLAG.data, MSL_FLAG.count, input_hash);

    outputs: [SHADERS.count] string;
    for shader : SHADERS {
        output := tprint("%/%.%", shader_dir, shader.name, shader_ext);
        outputs[it_index] = output;
        entry := tprint("%\n%\n%\n", output, shader.profile, shader.entry);
        input_hash = Hash.fnv1a_hash(entry.data, entry.count, input_hash);
    }

    stamp_path := tprint("%/shaders.stamp", shader_dir);
    stamp, has_stamp := read_entire_file(stamp_path, log_errors = false);
    defer free(stamp);
    if has_stamp && stamp && stamp == shader_cache_stamp(input_hash, outputs) return true;

    if convert_to_msl && !build_shader_set(SPIRV_SHADER_DIR, "spv", dxc_flags) return false;

    if !make_directory_if_it_does_not_exist(shader_dir, recursive = true) {
        compiler_report(tprint("Could not create shader output directory '%'.", shader_dir));
        return false;
    }

    for shader : SHADERS {
        output := outputs[it_index];
        temp_output := tprint("%.tmp", output);
        defer file_delete(temp_output);

        print("Compiling shader %\n", output);
        args: [..] string;
        args.allocator = temp;
        tool := ifx convert_to_msl then "spirv-cross" else "dxc";
        if convert_to_msl {
            array_add(*args, tool, tprint("%/%.spv", SPIRV_SHADER_DIR, shader.name), MSL_FLAG, "--output", temp_output);
        } else {
            array_add(*args, tool, "-T", shader.profile, "-E", shader.entry, "-Fo", temp_output, MAIN);
            array_add(*args, ..dxc_flags);
        }
        result := run_command(..args);
        if result.type == .FAILED_TO_LAUNCH {
            compiler_report(tprint("Compiled shaders are missing or out of date. Put % on PATH to regenerate them.", tool));
            return false;
        }
        if result.type != .EXITED || result.exit_code != 0 {
            compiler_report(tprint("% failed for '%' (entry '%', result %, exit code %).", tool, MAIN, shader.entry, result.type, result.exit_code));
            return false;
        }

        if !File_Utilities.atomic_file_replace_or_just_rename_if_destination_file_does_not_exist(temp_output, output) {
            compiler_report(tprint("Could not install compiled shader '%'.", output));
            return false;
        }
    }

    // Include the outputs in the stamp so a partial rebuild can't validate old bytecode.
    new_stamp := shader_cache_stamp(input_hash, outputs);
    temp_stamp := tprint("%.tmp", stamp_path);
    defer file_delete(temp_stamp);
    if !new_stamp || !write_entire_file(temp_stamp, new_stamp) ||
       !File_Utilities.atomic_file_replace_or_just_rename_if_destination_file_does_not_exist(temp_stamp, stamp_path) {
        compiler_report(tprint("Could not update shader cache stamp '%'.", stamp_path));
        return false;
    }
    return true;
}

shader_cache_stamp :: (hash: u64, outputs: [] string) -> string {
    Hash :: #import "Hash";
    for path : outputs {
        data, ok := read_entire_file(path, log_errors = false);
        defer free(data);
        if !ok || !data return "";
        hash = Hash.fnv1a_hash(data.data, data.count, hash);
    }
    return tprint("focus-shaders-v1:%\n", hash);
}

check_compiler_version :: () {
    version_info: Version_Info;
    version_str := compiler_get_version_info(*version_info);

    min_version_str := tprint("%.%.%", MIN_COMPILER_VERSION.major, MIN_COMPILER_VERSION.minor, MIN_COMPILER_VERSION.micro);
    max_version_str := tprint("%.%.%", MAX_COMPILER_VERSION.major, MAX_COMPILER_VERSION.minor, MAX_COMPILER_VERSION.micro);

    if version_less(version_info, MIN_COMPILER_VERSION) {
        error := tprint("Compiler version '%' is below the minimum required version '%'", version_str, min_version_str);
        compiler_report(error);
    }

    if version_less(MAX_COMPILER_VERSION, version_info) {
        error := tprint("Compiler version '%' is above the maximum supported version '%'", version_str, max_version_str);
        compiler_report(error);
    }
}

version_less :: (a: Version_Info, b: Version_Info) -> bool {
    if a.major != b.major return a.major < b.major;
    if a.minor != b.minor return a.minor < b.minor;
    return a.micro < b.micro;
}

register_settings_members :: (settings: *Type_Info_Struct, code_struct: *Code_Struct) {
    for settings.members {
        version := get_member_version_from_notes(it);
        if !version {
            compiler_report(tprint("Settings member \"%\" must have a version annotation!\n", it.name), make_location(code_struct));
        }
        array_add(*settings_info.setting_members, .{version, it.name});
    }
    settings_info.settings_node = code_struct;
}

get_member_version_from_notes :: (member: Type_Info_Struct_Member) -> int {
    for member.notes {
        if it && it[0] == #char "v" {
            s := it;
            advance(*s, 1);
            v, ok := parse_int(*s);
            if ok  return v;
        }
    }
    return 0;
}

register_added_settings :: (decl: Code_Declaration) {
    literal := cast(*Code_Literal) decl.expression;
    assert(literal.kind == .LITERAL && literal.value_type == .ARRAY);
    for literal.array_literal_info.array_members {
        entry := cast(*Code_Literal) it;
        arguments := entry.struct_literal_info.arguments;
        // Maybe there's a way to just get the value of ADDED_SETTINGS, which would be easier to use than
        // what we're doing here, which is parsing the the code nodes of its literal.
        version := 0;
        for arguments {
            literal := cast(*Code_Literal) it;
            i := it_index % 3; // Number of members for Added_Settings
            if i == {
                case 0;  version = literal._s64;
                case 1;  array_add(*settings_info.present_in_migrator, .{ version, literal._string});
                case;    // Remainder of struct members which we don't care about.
            }
        }
    }
}

register_renamed_settings :: (decl: Code_Declaration) {
    literal := cast(*Code_Literal) decl.expression;
    assert(literal.kind == .LITERAL && literal.value_type == .ARRAY);
    for literal.array_literal_info.array_members {
        entry := cast(*Code_Literal) it;
        arguments := entry.struct_literal_info.arguments;
        version := 0;
        for arguments {
            literal := cast(*Code_Literal) it;
            i := it_index % 5; // Number of members for Renamed_Settings
            if i == {
                case 0;  version = literal._s64;
                case 1;  // Old name, which we don't care about.
                case 2;  array_add(*settings_info.present_in_migrator, .{ version, literal._string});
                case;    // Remainder of struct members which we don't care about.
            }
        }
    }
}

check_settings :: () {
    for member: settings_info.setting_members {
        if member.version == 1  continue;

        found := false;
        for settings_info.present_in_migrator {
            if it.name == member.name {
                if member.version != it.version {
                    compiler_report(tprint("Setting member version for \"%\" in config.jai did not match version in config_migrator.jai (% != %)\n", member.name, member.version, it.version), make_location(settings_info.settings_node));
                }
                found = true;
                break;
            }
        }

        if !found {
            compiler_report(tprint("Could not find entry in config_migrator.jai for \"%\".  It should appear in ADDED_SETTINGS or RENAMED_SETTINGS! Be sure to increment CURRENT_CONFIG_VERSION if you haven't already. Also consider adding the setting to the default config.\n", member.name), make_location(settings_info.settings_node));
        }
    }
}

settings_info: struct {
    settings_node: *Code_Node;
    setting_members: [..] Version_Lookup;
    present_in_migrator: [..] Version_Lookup;

    Version_Lookup :: struct {
        version: int;
        name: string;
    }
}

plugins: [..] *Metaprogram_Plugin;

#import "Compiler";
#import "Basic";
#import "File";
#import "Metaprogram_Plugins";
#import "Process";
#import "String";

#if OS == .WINDOWS {
    /*
     * Generate a link command that uses static CRT libraries only.
     *
     * We do this by iterating over the extra linker arguments/system library list and translating
     * any non-static CRT .lib to the static version (see `crt_lib_to_static()`).
     *
     * Ideally we would like to simply modify the original linker command that the compiler generates
     * however there is currently no way to retrieve it. We simply emulate the linker command here.
     *
     * - ileonte, 2025.01.16
     */
    run_custom_link :: (w: Workspace, m: *Message_Phase) -> bool {
        build_opts := get_build_options(w);
        vs_library_path, vs_linker_path := find_visual_studio_in_a_ridiculous_garbage_way();
        win_kit_path, win_kit_ver := find_windows_kit_root();
        compiler_obj_path := path_decomp(m.compiler_generated_object_files[0]);
        link_exe := tprint("%\\link.exe", vs_linker_path);

        link_command: [..] string;

        array_add(*link_command, link_exe);
        array_add(*link_command, "/nologo");
        for m.compiler_generated_object_files
            array_add(*link_command, it);
        array_add(*link_command, tprint("/OUT:%/%.exe", build_opts.output_path, build_opts.output_executable_name));
        array_add(*link_command, "/MACHINE:AMD64", "/INCREMENTAL:NO", "/DEBUG");
        array_add(*link_command, tprint("/IMPLIB:%/%.lib", compiler_obj_path, build_opts.output_executable_name));
        array_add(*link_command, tprint("/LIBPATH:%", vs_library_path));
        array_add(*link_command, tprint("/LIBPATH:%/um/x64", win_kit_path));
        array_add(*link_command, tprint("/LIBPATH:%/ucrt/x64", win_kit_path));
        array_add(*link_command, "/NODEFAULTLIB");
        for build_opts.additional_linker_arguments
            array_add(*link_command, crt_lib_to_static(it));
        for m.system_libraries
            array_add(*link_command, crt_lib_to_static(it));
        for m.user_libraries {
            if ends_with(it, "freetype.lib")  array_add(*link_command, "modules/freetype-bin/windows/freetype.lib");
            else  array_add(*link_command, it);
        }

        print("Running custom link command: %\n", get_quoted_command_string(link_command));
        result := run_command(..link_command);
        if result.exit_code != 0 {
            compiler_report(tprint("Error: Link step failed! (Exit code: %)", result.exit_code));
            return false;
        }

        return true;
    }

    // https://learn.microsoft.com/en-us/cpp/c-runtime-library/crt-library-features?view=msvc-160
    crt_lib_to_static :: (original: string) -> string {
        original_lower := to_lower_copy(original);
        translated := original;
        if original_lower == {
            // UCRT
            case "ucrt.lib";       translated = "libucrt.lib";
            case "ucrtd.lib";      translated = "libucrtd.lib";

            // VCRUNTIME
            case "vcruntime.lib";  translated = "libvcruntime.lib";
            case "vcruntimed.lib"; translated = "libvcruntimed.lib";

            // CRT
            case "msvcrt.lib";     translated = "libcmt.lib";
            case "msvcrtd.lib";    translated = "libcmtd.lib";

            // C++ standard lib
            case "msvcprt.lib";    translated = "libcpmt.lib";
            case "msvcprtd.lib";   translated = "libcpmtd.lib";
        }
        return translated;
    }

    #import "Ico_File";
    #import "Windows_Resources";
} else #if OS == .MACOS {
    run_custom_link :: (w: Workspace, m: *Message_Phase) -> bool {
        compiler_report("You should not be here!");
        return false;
    }

    MACOS_INTEL_MINIMUM :: Build_Options.Os_Version.{10, 14};
    MACOS_ARM_MINIMUM   :: Build_Options.Os_Version.{11, 0};
    #if CPU == .ARM64 {
        MACOS_ARCH       :: "arm64";
        MACOS_OTHER_ARCH :: "x86_64";
        MACOS_MINIMUM    :: MACOS_ARM_MINIMUM;
    } else {
        MACOS_ARCH       :: "x86_64";
        MACOS_OTHER_ARCH :: "arm64";
        MACOS_MINIMUM    :: MACOS_INTEL_MINIMUM;
    }

    package_macos :: (binary: string, other_binary: string) -> bool {
        POSIX :: #import "POSIX";

        result, staging := run_command("mktemp", "-d", ".focus-dmg.XXXXXX", capture_and_return_output = true);
        staging = trim(staging);
        if result.type != .EXITED || result.exit_code != 0 || !staging {
            log_error("Could not create a temporary directory for the macOS package.");
            return false;
        }
        defer run_command("rm", "-rf", staging);

        volume := tprint("%/volume", staging);
        app := tprint("%/Focus.app", volume);
        contents := tprint("%/Contents", app);
        resources := tprint("%/Resources", contents);
        executable := tprint("%/MacOS/Focus", contents);
        if !run_macos_packaging_command("mkdir", "-p", tprint("%/MacOS", contents), resources) return false;
        if other_binary {
            if !run_macos_packaging_command("xcrun", "lipo", "-create", binary, other_binary, "-output", executable) return false;
        } else if !run_macos_packaging_command("cp", "-p", binary, executable) return false;
        if !run_macos_packaging_command("sips", "-s", "format", "icns", "images/mac.png", "--out", tprint("%/icon_data.icns", resources)) return false;

        minimum_os := ifx other_binary then MACOS_INTEL_MINIMUM else MACOS_MINIMUM;
        arm_minimum := ifx other_binary then tprint(ARM64_MINIMUM_PLIST, MACOS_ARM_MINIMUM.major, MACOS_ARM_MINIMUM.minor) else "";
        if !write_entire_file(tprint("%/Info.plist", contents), tprint(INFO_PLIST_CONTENTS, VERSION, VERSION, minimum_os.major, minimum_os.minor, arm_minimum)) {
            log_error("Could not write Info.plist for the Focus app bundle.");
            return false;
        }

        if !run_macos_packaging_command("cp", "LICENSE", tprint("%/LICENSE.txt", resources)) return false;
        notice_result, notices := run_command("sh", "packaging/write-notices.sh", "macos", capture_and_return_output = true);
        if notice_result.type != .EXITED || notice_result.exit_code != 0 || !write_entire_file(tprint("%/Third-Party-Notices.txt", resources), notices) {
            log_error("Could not include third-party notices in the Focus app bundle.");
            return false;
        }
        if !run_macos_packaging_command("ln", "-s", "/Applications", tprint("%/Applications", volume)) return false;

        if other_binary && !run_macos_packaging_command("codesign", "--force", "--sign", "-", app) return false;
        suffix := ifx other_binary then "" else ifx CPU == .X64 then "-Intel" else "-Apple";
        file_name := tprint("Focus-%1%2.dmg", VERSION, suffix);
        image := tprint("%/%", staging, file_name);
        if !run_macos_packaging_command("hdiutil", "create", "-volname", tprint("Focus %", VERSION), "-srcfolder", volume, "-format", "UDZO", image) return false;

        // Replace the release image only after hdiutil successfully creates a new one.
        if POSIX.rename(temp_c_string(image), temp_c_string(file_name)) != 0 {
            log_error("Could not publish '%'.", file_name);
            return false;
        }
        return true;
    }

    run_macos_packaging_command :: (args: .. string) -> bool {
        result := run_command(..args);
        if result.type == .EXITED && result.exit_code == 0 return true;
        log_error("macOS packaging failed running '%' (result %, exit code %).", args[0], result.type, result.exit_code);
        return false;
    }

    ARM64_MINIMUM_PLIST :: #string STRING
        <key>LSMinimumSystemVersionByArchitecture</key>
        <dict>
            <key>arm64</key>
            <string>%.%</string>
        </dict>

    STRING

    INFO_PLIST_CONTENTS :: #string STRING
<?xml version="1.0" ?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist>
    <dict>
        <key>CFBundleDevelopmentRegion</key>
        <string>en-US</string>

        <key>CFBundleDisplayName</key>
        <string>Focus</string>

        <key>CFBundleExecutable</key>
        <string>Focus</string>

        <key>CFBundleIconFile</key>
        <string>icon_data.icns</string>

        <key>CFBundleIdentifier</key>
        <string>dev.focus-editor</string>

        <key>CFBundleInfoDictionaryVersion</key>
        <string>6.0</string>

        <key>CFBundleName</key>
        <string>Focus</string>

        <key>CFBundlePackageType</key>
        <string>APPL</string>

        <key>CFBundleShortVersionString</key>
        <string>%</string>

        <key>CFBundleVersion</key>
        <string>%</string>

        <key>LSMinimumSystemVersion</key>
        <string>%.%</string>

%        <key>NSHumanReadableCopyright</key>
        <string>© 2027 Ivan Ivanov</string>

        <key>NSHighResolutionCapable</key>
        <true/>

        <key>CFBundleDocumentTypes</key>
        <array>
            <dict>
                <key>CFBundleTypeName</key>
                <string>Text Document</string>
                <key>CFBundleTypeRole</key>
                <string>Editor</string>
                <key>LSItemContentTypes</key>
                <array>
                    <string>public.text</string>
                </array>
                <key>NSDocumentClass</key>
                <string>Document</string>
            </dict>
            <dict>
                <key>CFBundleTypeName</key>
                <string>Text Document</string>
                <key>CFBundleTypeRole</key>
                <string>Editor</string>
                <key>LSItemContentTypes</key>
                <array>
                    <string>public.plain-text</string>
                </array>
                <key>NSDocumentClass</key>
                <string>Document</string>
            </dict>
            <dict>
                <key>CFBundleTypeName</key>
                <string>Unknown document</string>
                <key>CFBundleTypeRole</key>
                <string>Editor</string>
                <key>LSItemContentTypes</key>
                <array>
                    <string>public.data</string>
                </array>
                <key>NSDocumentClass</key>
                <string>Document</string>
            </dict>
        </array>
    </dict>
</plist>
STRING
} else #if OS == .LINUX {
    run_custom_link :: (w: Workspace, m: *Message_Phase) -> bool {
        compiler_report("You should not be here!");
        return false;
    }
}
