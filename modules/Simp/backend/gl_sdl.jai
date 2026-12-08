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

    // if (major > 4 || (major == 4 && minor >= 3)) && glDebugMessageCallback {
    //     glEnable(GL_DEBUG_OUTPUT);
    //     glEnable(GL_DEBUG_OUTPUT_SYNCHRONOUS);
    //     glDebugMessageCallback(sdl_gl_debug_message, null);
    // }
}

sdl_gl_debug_message :: (source: GLenum, kind: GLenum, id: GLuint, severity: GLenum,
                         length: GLsizei, message: *GLchar, user_data: *void) #c_call {
    if kind != GL_DEBUG_TYPE_ERROR return;

    storage_buffer: [2048] u8;
    storage: Temporary_Storage;
    storage.data = storage_buffer.data;
    storage.size = storage_buffer.count;

    callback_context: #Context;
    callback_context.temporary_storage = *storage;
    push_context callback_context {
        log_error("GL debug [%]: %", id, string.{xx length, message});
    }
}

DumpGLErrors :: (tag: string, loc := #caller_location) -> bool {
    error := glGetError();
    if error == GL_NO_ERROR return false;
    log_error("OpenGL error % in % at %", error, tag, loc);
    return true;
}