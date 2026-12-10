Quad_Style :: enum {
    solid    :: 0;
    rounded  :: 1;
    gradient :: 2;
}

init_renderer :: (window: *SDL_Window) {
    vertices.allocator = focus_allocator;
    batches.allocator  = focus_allocator;

    device = SDL_CreateGPUDevice(SHADER_FORMAT, DEBUG, DRIVER_NAME);
    if !device then panic_messagebox("SDL_CreateGPUDevice (%) failed: %", DRIVER_NAME, SDL_GetErrorString());

    check_sdl(SDL_ClaimWindowForGPUDevice(device, window), "SDL_ClaimWindowForGPUDevice");

    format := SDL_GetGPUSwapchainTextureFormat(device, window);
    vertex_shader := create_shader(VS_CODE, "vs_main", .VERTEX, uniform_count = 1);
    defer SDL_ReleaseGPUShader(device, vertex_shader);

    pipelines[xx Quad_Style.solid]    = create_pipeline(vertex_shader, PS_CODE_SOLID,    "ps_solid",    format);
    pipelines[xx Quad_Style.rounded]  = create_pipeline(vertex_shader, PS_CODE_ROUNDED,  "ps_rounded",  format);
    pipelines[xx Quad_Style.gradient] = create_pipeline(vertex_shader, PS_CODE_GRADIENT, "ps_gradient", format);
}

deinit_renderer :: (window: *SDL_Window) {
    check_sdl(SDL_WaitForGPUIdle(device), "SDL_WaitForGPUIdle");

    if vertex_buffer   then SDL_ReleaseGPUBuffer(device, vertex_buffer);
    if transfer_buffer then SDL_ReleaseGPUTransferBuffer(device, transfer_buffer);
    for pipelines  SDL_ReleaseGPUGraphicsPipeline(device, it);

    SDL_ReleaseWindowFromGPUDevice(device, window);
    SDL_DestroyGPUDevice(device);

    array_free(vertices);
    array_free(batches);
}

begin_frame :: () {
    array_reset_keeping_memory(*vertices);
    array_reset_keeping_memory(*batches);
    render_reset_scissor();
}

render_set_scissor :: (rect: SDL_Rect) {
    scissor = rect;
}

render_reset_scissor :: () {
    scissor = .{ 0, 0, S32_MAX, S32_MAX };
}

emit_quad :: (rect: Rect, tl: Vector4, tr: Vector4, bl: Vector4, br: Vector4, $style: Quad_Style = .solid, center: Vector2 = .{}, params: Vector4 = .{}) {
    if rect.w <= 0 || rect.h <= 0 || scissor.w <= 0 || scissor.h <= 0 return;

    x0 := rect.x;
    y0 := rect.y;
    x1 := x0 + rect.w;
    y1 := y0 + rect.h;

    top_left     := Vertex.{.{x0, y0}, tl, .{0, 0}, params};
    top_right    := Vertex.{.{x1, y0}, tr, .{1, 0}, params};
    bottom_left  := Vertex.{.{x0, y1}, bl, .{0, 1}, params};
    bottom_right := Vertex.{.{x1, y1}, br, .{1, 1}, params};

    #if style == .rounded {
        top_left.local     = top_left.position     - center;
        top_right.local    = top_right.position    - center;
        bottom_left.local  = bottom_left.position  - center;
        bottom_right.local = bottom_right.position - center;
    }

    first_vertex := vertices.count;
    if (first_vertex + 6) * size_of(Vertex) > S32_MAX {
        panic_messagebox("Frame vertex stream exceeds % bytes", S32_MAX);
    }

    // Keep Simp's diagonal for four-corner color interpolation.
    array_add(*vertices, bottom_right, bottom_left, top_right,
                         top_right, bottom_left, top_left);

    if batches.count {
        last := batches.data + batches.count - 1;
        clip := last.clip;
        if last.style == style && clip.x == scissor.x && clip.y == scissor.y &&
                                  clip.w == scissor.w && clip.h == scissor.h {
            last.vertex_count += 6;
            return;
        }
    }

    array_add(*batches, Draw_Batch.{style, scissor, xx first_vertex, 6});
}

present_frame :: (window: *SDL_Window, background: Vector4, wait_for_swapchain: bool) -> bool {
    cmd := SDL_AcquireGPUCommandBuffer(device);
    check_sdl(cmd != null, "SDL_AcquireGPUCommandBuffer");

    target: *SDL_GPUTexture;
    width, height: u32;
    acquired := ifx wait_for_swapchain
        then SDL_WaitAndAcquireGPUSwapchainTexture(cmd, window, *target, *width, *height)
        else SDL_AcquireGPUSwapchainTexture(cmd, window, *target, *width, *height);
    check_sdl(acquired, "Acquire swapchain texture");

    if !target {
        check_sdl(SDL_CancelGPUCommandBuffer(cmd), "SDL_CancelGPUCommandBuffer");
        return false;
    }

    if vertices.count {
        upload_vertices(cmd);

        pixel_to_clip := Vector4.{2.0 / cast(float) width, -2.0 / cast(float) height, 0, 0};
        SDL_PushGPUVertexUniformData(cmd, 0, *pixel_to_clip, size_of(Vector4));
    }

    color_target := SDL_GPUColorTargetInfo.{
        texture = target,
        clear_color = .{background.x, background.y, background.z, background.w},
        load_op = .CLEAR,
        store_op = .STORE,
    };
    pass := SDL_BeginGPURenderPass(cmd, *color_target, 1, null);
    check_sdl(pass != null, "SDL_BeginGPURenderPass");

    if batches.count {
        binding := SDL_GPUBufferBinding.{buffer = vertex_buffer};
        SDL_BindGPUVertexBuffers(pass, 0, *binding, 1);

        w := cast(s64) width;
        h := cast(s64) height;
        bound_pipeline: *SDL_GPUGraphicsPipeline;

        for batch : batches {
            clip := batch.clip;
            x0 := clamp(cast(s64) clip.x,          0, w);
            y0 := clamp(cast(s64) clip.y,          0, h);
            x1 := clamp(cast(s64) clip.x + clip.w, 0, w);
            y1 := clamp(cast(s64) clip.y + clip.h, 0, h);
            if x1 <= x0 || y1 <= y0 continue;

            pipeline := pipelines[xx batch.style];
            if pipeline != bound_pipeline {
                SDL_BindGPUGraphicsPipeline(pass, pipeline);
                bound_pipeline = pipeline;
            }

            scissor := SDL_Rect.{xx x0, xx y0, xx (x1 - x0), xx (y1 - y0)};
            SDL_SetGPUScissor(pass, *scissor);
            SDL_DrawGPUPrimitives(pass, batch.vertex_count, 1, batch.first_vertex, 0);
        }
    }

    SDL_EndGPURenderPass(pass);
    check_sdl(SDL_SubmitGPUCommandBuffer(cmd), "SDL_SubmitGPUCommandBuffer");
    return true;
}

#scope_file

DRIVER_NAME   :: "direct3d12";
SHADER_FORMAT :: SDL_GPU_SHADERFORMAT_DXIL;

Vertex :: struct {
    position: Vector2;
    color:    Vector4;
    local:    Vector2;
    params:   Vector4;
}
#assert size_of(Vertex) == 48;

Draw_Batch :: struct {
    style:        Quad_Style;
    clip:         SDL_Rect;
    first_vertex: u32;
    vertex_count: u32;
}

device:          *SDL_GPUDevice;
vertex_buffer:   *SDL_GPUBuffer;
transfer_buffer: *SDL_GPUTransferBuffer;
buffer_capacity: u32;
pipelines:       [3] *SDL_GPUGraphicsPipeline;

vertices:  [..] Vertex;
batches:   [..] Draw_Batch;
scissor: SDL_Rect;

VS_CODE          :: #run read_shader("editor_shapes.vs.dxil");
PS_CODE_SOLID    :: #run read_shader("editor_shapes.solid.dxil");
PS_CODE_ROUNDED  :: #run read_shader("editor_shapes.rounded.dxil");
PS_CODE_GRADIENT :: #run read_shader("editor_shapes.gradient.dxil");

read_shader :: (name: string) -> string {
    #if OS == .WINDOWS {
        path := tprint("%/shaders/compiled/windows/%", #filepath, name);
    } else if OS == .LINUX {
        path := tprint("%/shaders/compiled/linux/%", #filepath, name);
    } else if OS == .MACOS {
        path := tprint("%/shaders/compiled/macos/%", #filepath, name);
    }
    data, ok := read_entire_file(path);
    assert(ok && data.count > 0, "Could not read shader: %", path);
    return data;
}

create_shader :: (code: string, entry: string, stage: SDL_GPUShaderStage, uniform_count: u32 = 0) -> *SDL_GPUShader {
    info := SDL_GPUShaderCreateInfo.{
        code_size = xx code.count,
        code = code.data,
        entrypoint = temp_c_string(entry),
        format = SHADER_FORMAT,
        stage = stage,
        num_uniform_buffers = uniform_count,
    };
    shader := SDL_CreateGPUShader(device, *info);
    if !shader {
        panic_messagebox("SDL_CreateGPUShader (%) failed: %", entry, SDL_GetErrorString());
    }
    return shader;
}

create_pipeline :: (vertex: *SDL_GPUShader, code: string, entry: string, format: SDL_GPUTextureFormat) -> *SDL_GPUGraphicsPipeline {
    fragment := create_shader(code, entry, .FRAGMENT);
    defer SDL_ReleaseGPUShader(device, fragment);

    buffer := SDL_GPUVertexBufferDescription.{slot = 0, pitch = size_of(Vertex), input_rate = .VERTEX};
    attributes: [4] SDL_GPUVertexAttribute = .[
        .{0, 0, .FLOAT2,  0},
        .{1, 0, .FLOAT4,  8},
        .{2, 0, .FLOAT2, 24},
        .{3, 0, .FLOAT4, 32},
    ];

    target := SDL_GPUColorTargetDescription.{
        format = format,
        blend_state = .{
            enable_blend = true,
            src_color_blendfactor = .SRC_ALPHA,
            dst_color_blendfactor = .ONE_MINUS_SRC_ALPHA,
            color_blend_op        = .ADD,
            src_alpha_blendfactor = .ONE,
            dst_alpha_blendfactor = .ONE_MINUS_SRC_ALPHA,
            alpha_blend_op        = .ADD,
        },
    };

    info := SDL_GPUGraphicsPipelineCreateInfo.{
        vertex_shader   = vertex,
        fragment_shader = fragment,
        vertex_input_state = .{
            vertex_buffer_descriptions = *buffer,
            num_vertex_buffers         = 1,
            vertex_attributes          = attributes.data,
            num_vertex_attributes      = 4,
        },
        primitive_type    = .TRIANGLELIST,
        rasterizer_state  = .{fill_mode = .FILL, cull_mode = .NONE, enable_depth_clip = true},
        multisample_state = .{sample_count = ._1},
        target_info       = .{color_target_descriptions = *target, num_color_targets = 1},
    };

    pipeline := SDL_CreateGPUGraphicsPipeline(device, *info);
    if !pipeline {
        panic_messagebox("SDL_CreateGPUGraphicsPipeline (%) failed: %", entry, SDL_GetErrorString());
    }
    return pipeline;
}

upload_vertices :: (cmd: *SDL_GPUCommandBuffer) {
    bytes := vertices.count * size_of(Vertex);
    reserve_vertex_buffers(xx bytes);

    mapped := SDL_MapGPUTransferBuffer(device, transfer_buffer, true);
    check_sdl(mapped != null, "SDL_MapGPUTransferBuffer");
    focus_memcpy(mapped, vertices.data, bytes);
    SDL_UnmapGPUTransferBuffer(device, transfer_buffer);

    pass := SDL_BeginGPUCopyPass(cmd);
    check_sdl(pass != null, "SDL_BeginGPUCopyPass");
    source := SDL_GPUTransferBufferLocation.{transfer_buffer = transfer_buffer};
    dest := SDL_GPUBufferRegion.{buffer = vertex_buffer, size = xx bytes};
    SDL_UploadToGPUBuffer(pass, *source, *dest, true);
    SDL_EndGPUCopyPass(pass);
}

reserve_vertex_buffers :: (bytes: u32) {
    if bytes <= buffer_capacity return;

    capacity := max(cast(s64) bytes, min(cast(s64) buffer_capacity * 2, cast(s64) S32_MAX));
    capacity = max(capacity, 64 * 1024);

    if vertex_buffer   then SDL_ReleaseGPUBuffer(device, vertex_buffer);
    if transfer_buffer then SDL_ReleaseGPUTransferBuffer(device, transfer_buffer);

    vertex_info := SDL_GPUBufferCreateInfo.{usage = SDL_GPU_BUFFERUSAGE_VERTEX, size = xx capacity};
    vertex_buffer = SDL_CreateGPUBuffer(device, *vertex_info);
    check_sdl(vertex_buffer != null, "SDL_CreateGPUBuffer");

    transfer_info := SDL_GPUTransferBufferCreateInfo.{usage = .UPLOAD, size = xx capacity};
    transfer_buffer = SDL_CreateGPUTransferBuffer(device, *transfer_info);
    check_sdl(transfer_buffer != null, "SDL_CreateGPUTransferBuffer");

    buffer_capacity = xx capacity;
}
