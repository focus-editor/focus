startup_mark :: inline (label: string, detail := "") {
    if startup_trace_finished return;

    tick := SDL_GetPerformanceCounter();
    if startup_mark_count == startup_marks.count {
        // Keep the beginning and the latest checkpoint, even if the first frame keeps getting skipped.
        startup_mark_count -= 1;
        startup_marks_skipped += 1;
    }
    startup_marks[startup_mark_count] = .{tick, label, detail};
    startup_mark_count += 1;
}

finish_startup_trace :: inline (device: *SDL_GPUDevice) {
    if startup_trace_finished return;
    startup_mark("SDL_SubmitGPUCommandBuffer (first frame)");
    startup_trace_device = device;
    startup_trace_finished = true;
}

write_startup_trace_if_ready :: inline () {
    if startup_trace_finished && startup_mark_count > 0 then write_startup_trace();
}

#scope_file

Startup_Mark :: struct {
    tick: u64;
    label: string;
    detail: string;
}

startup_marks: [256] Startup_Mark;
startup_mark_count: int;
startup_marks_skipped: int;
startup_trace_finished: bool;
startup_trace_device: *SDL_GPUDevice;

write_startup_trace :: () {
    // Presentation can originate in the SDL event watch. Do not query or write from that callback.
    auto_release_temp();
    report: String_Builder;
    report.allocator = temp;

    print_to_builder(*report, "Focus % on % (%)\n", VERSION, OS, ifx DEBUG then "debug" else "release");
    sdl_version := SDL_GetVersion();
    print_to_builder(*report, "SDL %.%.% (%), video driver: %\n", sdl_version / 1000000, (sdl_version / 1000) % 1000, sdl_version % 1000,
                     to_string(SDL_GetRevision()), to_string(SDL_GetCurrentVideoDriver()));
    props := SDL_GetGPUDeviceProperties(startup_trace_device);
    print_to_builder(*report, "GPU backend: %\n", to_string(SDL_GetGPUDeviceDriver(startup_trace_device)));
    print_to_builder(*report, "Selected GPU: %\n", to_string(SDL_GetStringProperty(props, SDL_PROP_GPU_DEVICE_NAME_STRING, "unknown")));
    print_to_builder(*report, "GPU driver: % (version %, info %)\n",
                     to_string(SDL_GetStringProperty(props, SDL_PROP_GPU_DEVICE_DRIVER_NAME_STRING, "unknown")),
                     to_string(SDL_GetStringProperty(props, SDL_PROP_GPU_DEVICE_DRIVER_VERSION_STRING, "unknown")),
                     to_string(SDL_GetStringProperty(props, SDL_PROP_GPU_DEVICE_DRIVER_INFO_STRING, "unknown")));

    display_count: s32;
    displays := SDL_GetDisplays(*display_count);
    if displays {
        SDL_free(displays);
        print_to_builder(*report, "Displays: %\n", display_count);
    }
    print_to_builder(*report, "Window: % x % pixels, scale %\n", window_width, window_height, dpi_scale);
    #if OS == .WINDOWS then append_startup_dxgi_adapters(*report);

    append(*report, "\nTimestamps are relative to entry into main. First submission does not measure compositor scanout.\n");
    append(*report, "Elapsed (ms)\tDelta (ms)\tCheckpoint\n");
    ms_per_tick := 1000.0 / cast(float64) SDL_GetPerformanceFrequency();
    first := startup_marks[0].tick;
    previous := first;
    for mark, index : array_view(startup_marks, 0, startup_mark_count) {
        if startup_marks_skipped && index == startup_mark_count - 1 {
            print_to_builder(*report, "\t\t% checkpoints omitted\n", startup_marks_skipped);
        }
        elapsed := cast(float64) (mark.tick - first) * ms_per_tick;
        delta := cast(float64) (mark.tick - previous) * ms_per_tick;
        print_to_builder(*report, "%\t%\t%", formatFloat(elapsed, trailing_width = 3, zero_removal = .NO),
                         formatFloat(delta, trailing_width = 3, zero_removal = .NO), mark.label);
        if mark.detail then print_to_builder(*report, " (%)", mark.detail);
        append(*report, "\n");
        previous = mark.tick;
    }

    startup_mark_count = 0;
    executable_dir := path_strip_filename(get_path_of_running_executable());
    if !executable_dir {
        log_error("Couldn't locate the executable directory for the startup trace");
        return;
    }
    path := tprint("%startup-%.txt", executable_dir, OS);
    if !write_entire_file(path, *report) then log_error("Couldn't write startup trace to '%'", path);
}

#if OS == .WINDOWS {
    DXGI :: #import "dxgi";
    Win :: #import "Windows";

    append_startup_dxgi_adapters :: (report: *String_Builder) {
        // Use the DXGI module already loaded by SDL, after the measured startup is complete.
        module := Win.GetModuleHandleA("dxgi.dll");
        if !module return;
        Create_Factory :: #type (iid: *Win.GUID, factory: **DXGI.IDXGIFactory1) -> Win.HRESULT #c_call;
        create_factory := cast(Create_Factory) Win.GetProcAddress(module, "CreateDXGIFactory1");
        if !create_factory return;

        iid := Win.GUID.{0x770aae78, 0xf26f, 0x4dba, .[0xa8, 0x29, 0x25, 0x3c, 0x83, 0xd1, 0xb3, 0x87]}; // IDXGIFactory1
        factory: *DXGI.IDXGIFactory1;
        if create_factory(*iid, *factory) < 0 || !factory return;
        defer Win.IUnknown_Release(cast(*Win.IUnknown) factory);

        count: u32;
        software_count: u32;
        while true {
            adapter: *DXGI.IDXGIAdapter1;
            status := DXGI.IDXGIFactory1_EnumAdapters1(factory, count, *adapter);
            if cast(u32) status == DXGI.DXGI_ERROR_NOT_FOUND break;
            if status < 0 || !adapter return;
            defer Win.IUnknown_Release(cast(*Win.IUnknown) adapter);

            desc: DXGI.DXGI_ADAPTER_DESC1;
            if DXGI.IDXGIAdapter1_GetDesc1(adapter, *desc) < 0 return;
            if desc.Flags & cast(u32) DXGI.DXGI_ADAPTER_FLAG.SOFTWARE then software_count += 1;
            count += 1;
        }
        print_to_builder(report, "DXGI adapters: % (% software)\n", count, software_count);
    }
}
