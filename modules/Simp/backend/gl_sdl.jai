#load "gl_core.jai";

sdl_gl: GL_Procs;
using sdl_gl;

load_sdl_gl :: () {
    for member : type_info(GL_Procs).members {
        if member.flags & .CONSTANT continue;
        if member.type.type != .PROCEDURE &&
           !(member.flags & .PROCEDURE_WITH_VOID_POINTER_TYPE_INFO) continue;

        slot := cast(*SDL.SDL_FunctionPointer) (cast(*u8) *sdl_gl + member.offset_in_bytes);
        slot.* = SDL.SDL_GL_GetProcAddress(member.name.data);
    }

    assert(glGetIntegerv != null && glGetError != null, "Couldn't load OpenGL through SDL");

    major, minor: s32;
    glGetIntegerv(GL_MAJOR_VERSION, *major);
    glGetIntegerv(GL_MINOR_VERSION, *minor);
    assert(major > 3 || (major == 3 && minor >= 3), "Simp requires OpenGL 3.3 core, got %.%", major, minor);
}

DumpGLErrors :: (tag: string, loc := #caller_location) -> bool {
    error := glGetError();
    if error == GL_NO_ERROR return false;
    log_error("OpenGL error % in % at %", error, tag, loc);
    return true;
}