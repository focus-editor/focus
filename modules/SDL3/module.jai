#load "shared.jai";

#if OS == .WINDOWS {
    #load "windows.jai";
} else #if OS == .LINUX {
    #load "linux.jai";
    sdl3_libm :: #system_library,link_always "libm";
} else #if OS == .MACOS {
    #load "macos.jai";

    // The static SDL Cocoa/Metal build cannot pass these system dependencies to the linker.
    sdl3_cocoa      :: #system_library,link_always "Cocoa";

    sdl3_core_video :: #system_library,link_always "CoreVideo";
    sdl3_carbon     :: #system_library,link_always "Carbon";
    sdl3_foundation :: #system_library,link_always "Foundation";
    sdl3_iokit      :: #system_library,link_always "IOKit";
    sdl3_metal      :: #system_library,link_always "Metal";
    sdl3_quartzcore :: #system_library,link_always "QuartzCore";
}
