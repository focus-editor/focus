#load "shared.jai";

#if OS == .WINDOWS {
    #load "windows.jai";
} else #if OS == .LINUX {
    #load "linux.jai";
    sdl3_libm :: #system_library,link_always "libm";
} else #if OS == .MACOS {
    #load "macos.jai";
}
