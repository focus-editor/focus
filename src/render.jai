Quad_Style :: enum {
    solid    :: 0;
    rounded  :: 1;
    gradient :: 2;
    text     :: 3;
}

init_renderer :: (window: *SDL_Window) {
    vertices.allocator   = focus_allocator;
    batches.allocator    = focus_allocator;
    text_pages.allocator = focus_allocator;

    device = SDL_CreateGPUDevice(SHADER_FORMAT, DEBUG, DRIVER_NAME);
    if !device then panic_messagebox("SDL_CreateGPUDevice (%) failed: %", DRIVER_NAME, SDL_GetErrorString());
    startup_mark("SDL_CreateGPUDevice", DRIVER_NAME);

    check_sdl(SDL_ClaimWindowForGPUDevice(device, window), "SDL_ClaimWindowForGPUDevice");
    startup_mark("SDL_ClaimWindowForGPUDevice");
    #if OS == .MACOS {
        // Scrolling feels smoother on macOS with VSync enabled.
        check_sdl(SDL_SetGPUSwapchainParameters(device, window, .SDR, .VSYNC), "Set VSync presentation");
    } else {
        supports_immediate := SDL_WindowSupportsGPUPresentMode(device, window, .IMMEDIATE);
        startup_mark("SDL_WindowSupportsGPUPresentMode (immediate)");
        if supports_immediate {
            check_sdl(SDL_SetGPUSwapchainParameters(device, window, .SDR, .IMMEDIATE), "Set immediate presentation");
        }
    }
    startup_mark("Configure swapchain presentation mode");
    check_sdl(SDL_SetGPUAllowedFramesInFlight(device, 1), "SDL_SetGPUAllowedFramesInFlight");
    startup_mark("SDL_SetGPUAllowedFramesInFlight");

    format := SDL_GetGPUSwapchainTextureFormat(device, window);
    startup_mark("SDL_GetGPUSwapchainTextureFormat");
    vertex_shader := create_shader(MAIN_VS_CODE, "vs_main", .VERTEX, uniform_count = 1);
    defer SDL_ReleaseGPUShader(device, vertex_shader);

    pipelines[xx Quad_Style.solid]    = create_pipeline(vertex_shader, MAIN_PS_CODE_SOLID,    "ps_solid",    format);
    pipelines[xx Quad_Style.rounded]  = create_pipeline(vertex_shader, MAIN_PS_CODE_ROUNDED,  "ps_rounded",  format);
    pipelines[xx Quad_Style.gradient] = create_pipeline(vertex_shader, MAIN_PS_CODE_GRADIENT, "ps_gradient", format);
    pipelines[xx Quad_Style.text]     = create_pipeline(vertex_shader, MAIN_PS_CODE_TEXT,     "ps_text",     format, sampler_count = 1);

    lcd_pipelines[0] = create_pipeline(vertex_shader, MAIN_PS_CODE_TEXT_LCD_R, "ps_text_lcd_r", format, sampler_count = 1, color_write_mask = SDL_GPU_COLORCOMPONENT_R);
    lcd_pipelines[1] = create_pipeline(vertex_shader, MAIN_PS_CODE_TEXT_LCD_G, "ps_text",       format, sampler_count = 1, color_write_mask = SDL_GPU_COLORCOMPONENT_G);
    lcd_pipelines[2] = create_pipeline(vertex_shader, MAIN_PS_CODE_TEXT_LCD_B, "ps_text_lcd_b", format, sampler_count = 1, color_write_mask = SDL_GPU_COLORCOMPONENT_B);

    sampler_info := SDL_GPUSamplerCreateInfo.{
        min_filter      = .NEAREST,
        mag_filter      = .NEAREST,
        mipmap_mode     = .NEAREST,
        address_mode_u  = .CLAMP_TO_EDGE,
        address_mode_v  = .CLAMP_TO_EDGE,
        address_mode_w  = .CLAMP_TO_EDGE,
    };
    text_sampler = SDL_CreateGPUSampler(device, *sampler_info);
    check_sdl(text_sampler != null, "SDL_CreateGPUSampler (text)");
    startup_mark("SDL_CreateGPUSampler (text)");
}

deinit_renderer :: (window: *SDL_Window) {
    check_sdl(SDL_WaitForGPUIdle(device), "SDL_WaitForGPUIdle");

    if vertex_buffer   then SDL_ReleaseGPUBuffer(device, vertex_buffer);
    if transfer_buffer then SDL_ReleaseGPUTransferBuffer(device, transfer_buffer);

    for pipelines      SDL_ReleaseGPUGraphicsPipeline(device, it);
    for lcd_pipelines  SDL_ReleaseGPUGraphicsPipeline(device, it);

    SDL_ReleaseGPUSampler(device, text_sampler);
    if text_transfer_buffer then SDL_ReleaseGPUTransferBuffer(device, text_transfer_buffer);
    for page : text_pages {
        if page.texture then SDL_ReleaseGPUTexture(device, page.texture);
        free(page,, focus_allocator);
    }
    array_free(text_pages);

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

emit_quad :: (rect: Rect, tl: Vector4, tr: Vector4, bl: Vector4, br: Vector4, $style: Quad_Style = .solid, center: Vector2 = .{}, params: Vector4 = .{}, page: *Text_Atlas_Page = null, uv: Vector4 = .{}, lcd := false) {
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
    } else #if style == .text {
        assert(page != null);
        top_left.local      = .{uv.x, uv.y};
        top_right.local     = .{uv.z, uv.y};
        bottom_left.local   = .{uv.x, uv.w};
        bottom_right.local  = .{uv.z, uv.w};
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
        if last.style == style && last.page == page && last.lcd == lcd && clip.x == scissor.x && clip.y == scissor.y && clip.w == scissor.w && clip.h == scissor.h {
            last.vertex_count += 6;
            return;
        }
    }

    array_add(*batches, Draw_Batch.{style, scissor, xx first_vertex, 6, page, lcd});
}

present_frame :: (window: *SDL_Window, background: Vector4, wait_for_swapchain: bool) -> bool {
    cmd := SDL_AcquireGPUCommandBuffer(device);
    check_sdl(cmd != null, "SDL_AcquireGPUCommandBuffer");
    startup_mark("SDL_AcquireGPUCommandBuffer");

    target: *SDL_GPUTexture;
    width, height: u32;
    acquired := ifx wait_for_swapchain
        then SDL_WaitAndAcquireGPUSwapchainTexture(cmd, window, *target, *width, *height)
        else SDL_AcquireGPUSwapchainTexture(cmd, window, *target, *width, *height);
    check_sdl(acquired, "Acquire swapchain texture");
    startup_mark(ifx wait_for_swapchain then "SDL_WaitAndAcquireGPUSwapchainTexture" else "SDL_AcquireGPUSwapchainTexture");

    if !target {
        check_sdl(SDL_CancelGPUCommandBuffer(cmd), "SDL_CancelGPUCommandBuffer");
        startup_mark("No swapchain texture, cancel command buffer");
        return false;
    }

    if vertices.count {
        copy_pass := SDL_BeginGPUCopyPass(cmd);
        check_sdl(copy_pass != null, "SDL_BeginGPUCopyPass");
        upload_vertices(copy_pass);
        startup_mark("Record vertex buffer upload");
        upload_text_pages(copy_pass);
        startup_mark("Record glyph atlas upload");
        SDL_EndGPUCopyPass(copy_pass);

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
        bound_page: *Text_Atlas_Page;

        for batch : batches {
            clip := batch.clip;
            x0 := clamp(cast(s64) clip.x,          0, w);
            y0 := clamp(cast(s64) clip.y,          0, h);
            x1 := clamp(cast(s64) clip.x + clip.w, 0, w);
            y1 := clamp(cast(s64) clip.y + clip.h, 0, h);
            if x1 <= x0 || y1 <= y0 continue;

            scissor := SDL_Rect.{xx x0, xx y0, xx (x1 - x0), xx (y1 - y0)};
            SDL_SetGPUScissor(pass, *scissor);

            draw_count := ifx batch.lcd then lcd_pipelines.count else 1;
            for channel : 0 .. draw_count - 1 {
                pipeline := ifx batch.lcd then lcd_pipelines[channel] else pipelines[xx batch.style];
                if pipeline != bound_pipeline {
                    SDL_BindGPUGraphicsPipeline(pass, pipeline);
                    bound_pipeline = pipeline;
                    bound_page = null;
                }

                if batch.page && batch.page != bound_page {
                    text_binding := SDL_GPUTextureSamplerBinding.{ texture = batch.page.texture, sampler = text_sampler };
                    SDL_BindGPUFragmentSamplers(pass, 0, *text_binding, 1);
                    bound_page = batch.page;
                }

                SDL_DrawGPUPrimitives(pass, batch.vertex_count, 1, batch.first_vertex, 0);
            }
        }
    }

    SDL_EndGPURenderPass(pass);
    startup_mark("Record GPU render pass");
    check_sdl(SDL_SubmitGPUCommandBuffer(cmd), "SDL_SubmitGPUCommandBuffer");
    finish_startup_trace(device);
    return true;
}

TEXT_ATLAS_WIDTH    :: 2048;
TEXT_ATLAS_HEIGHT   :: 2048;

Text_Atlas_Page :: struct {
    pixels: [TEXT_ATLAS_WIDTH * TEXT_ATLAS_HEIGHT] u8;
    texture: *SDL_GPUTexture;

    next_x, next_y: s32;
    row_height: s32;
    dirty: bool;
}

store_glyph_mask :: (pixels: *u8, width: s32, height: s32, pitch: s32) -> *Text_Atlas_Page, s32, s32 {
    if width <= 0 || height <= 0 || width > TEXT_ATLAS_WIDTH || height > TEXT_ATLAS_HEIGHT return null, 0, 0;

    page: *Text_Atlas_Page;
    if text_pages.count {
        page = text_pages[text_pages.count - 1];
        if page.next_x + width > TEXT_ATLAS_WIDTH {
            page.next_x = 0;
            page.next_y += page.row_height;
            page.row_height = 0;
        }
    }

    if !page || page.next_y + height > TEXT_ATLAS_HEIGHT {
        page = New(Text_Atlas_Page,, focus_allocator);
        array_add(*text_pages, page);
    }

    x := page.next_x;
    y := page.next_y;
    src := pixels;
    if pitch < 0 then src -= (height - 1) * pitch;

    dst := page.pixels.data + y * TEXT_ATLAS_WIDTH + x;
    for 0 .. height - 1 {
        focus_memcpy(dst, src, width);
        dst += TEXT_ATLAS_WIDTH;
        src += pitch;
    }

    page.next_x += width;
    page.row_height = max(page.row_height, height);
    page.dirty = true;
    return page, x, y;
}

#scope_file

#if OS == .WINDOWS {
    DRIVER_NAME   :: "direct3d12";
    SHADER_FORMAT :: SDL_GPU_SHADERFORMAT_DXIL;
    SHADER_DIR    :: "windows";
    SHADER_EXT    :: "dxil";
} else #if OS == .LINUX {
    DRIVER_NAME   :: "vulkan";
    SHADER_FORMAT :: SDL_GPU_SHADERFORMAT_SPIRV;
    SHADER_DIR    :: "linux";
    SHADER_EXT    :: "spv";
} else #if OS == .MACOS {
    DRIVER_NAME   :: "metal";
    SHADER_FORMAT :: SDL_GPU_SHADERFORMAT_MSL;
    SHADER_DIR    :: "macos";
    SHADER_EXT    :: "msl";
}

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
    page:         *Text_Atlas_Page;
    lcd:          bool;
}

device:          *SDL_GPUDevice;
vertex_buffer:   *SDL_GPUBuffer;
transfer_buffer: *SDL_GPUTransferBuffer;
buffer_capacity: u32;

NUM_PIPELINES :: #run enum_highest_value(Quad_Style) + 1;
pipelines:       [NUM_PIPELINES] *SDL_GPUGraphicsPipeline;
lcd_pipelines:   [3] *SDL_GPUGraphicsPipeline;

text_sampler:           *SDL_GPUSampler;
text_transfer_buffer:   *SDL_GPUTransferBuffer;
text_pages:             [..] *Text_Atlas_Page;

vertices:  [..] Vertex;
batches:   [..] Draw_Batch;
scissor: SDL_Rect;

MAIN_VS_CODE            :: #run read_shader("main.vs");
MAIN_PS_CODE_SOLID      :: #run read_shader("main.solid");
MAIN_PS_CODE_ROUNDED    :: #run read_shader("main.rounded");
MAIN_PS_CODE_GRADIENT   :: #run read_shader("main.gradient");
MAIN_PS_CODE_TEXT       :: #run read_shader("main.text");
MAIN_PS_CODE_TEXT_LCD_R :: #run read_shader("main.text_lcd_r");
MAIN_PS_CODE_TEXT_LCD_G :: MAIN_PS_CODE_TEXT;
MAIN_PS_CODE_TEXT_LCD_B :: #run read_shader("main.text_lcd_b");

read_shader :: (name: string) -> string {
    path := tprint("%/shaders/compiled/%/%.%", #filepath, SHADER_DIR, name, SHADER_EXT);
    data, ok := read_entire_file(path);
    assert(ok && data.count > 0, "Could not read shader: %", path);
    return data;
}

create_shader :: (code: string, entry: string, stage: SDL_GPUShaderStage, uniform_count: u32 = 0, sampler_count: u32 = 0) -> *SDL_GPUShader {
    info := SDL_GPUShaderCreateInfo.{
        code_size = xx code.count,
        code = code.data,
        entrypoint = temp_c_string(entry),
        format = SHADER_FORMAT,
        stage = stage,
        num_samplers = sampler_count,
        num_uniform_buffers = uniform_count,
    };
    shader := SDL_CreateGPUShader(device, *info);
    if !shader {
        panic_messagebox("SDL_CreateGPUShader (%) failed: %", entry, SDL_GetErrorString());
    }
    startup_mark("SDL_CreateGPUShader", entry);
    return shader;
}

create_pipeline :: (vertex: *SDL_GPUShader, code: string, entry: string, format: SDL_GPUTextureFormat, sampler_count: u32 = 0, color_write_mask: SDL_GPUColorComponentFlags = 0) -> *SDL_GPUGraphicsPipeline {
    fragment := create_shader(code, entry, .FRAGMENT, sampler_count = sampler_count);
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
            src_color_blendfactor   = .SRC_ALPHA,
            dst_color_blendfactor   = .ONE_MINUS_SRC_ALPHA,
            color_blend_op          = .ADD,
            src_alpha_blendfactor   = .ONE,
            dst_alpha_blendfactor   = .ONE_MINUS_SRC_ALPHA,
            alpha_blend_op          = .ADD,
            enable_color_write_mask = color_write_mask != 0,
            color_write_mask        = color_write_mask,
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
    startup_mark("SDL_CreateGPUGraphicsPipeline", entry);
    return pipeline;
}

upload_vertices :: (pass: *SDL_GPUCopyPass) {
    bytes := vertices.count * size_of(Vertex);
    reserve_vertex_buffers(xx bytes);

    mapped := SDL_MapGPUTransferBuffer(device, transfer_buffer, true);
    check_sdl(mapped != null, "SDL_MapGPUTransferBuffer");
    focus_memcpy(mapped, vertices.data, bytes);
    SDL_UnmapGPUTransferBuffer(device, transfer_buffer);

    source := SDL_GPUTransferBufferLocation.{transfer_buffer = transfer_buffer};
    dest := SDL_GPUBufferRegion.{buffer = vertex_buffer, size = xx bytes};
    SDL_UploadToGPUBuffer(pass, *source, *dest, true);
}

upload_text_pages :: (pass: *SDL_GPUCopyPass) {
    for batch : batches {
        page := batch.page;
        if !page || !page.dirty continue;

        if !page.texture {
            info := SDL_GPUTextureCreateInfo.{
                type                    = ._2D,
                format                  = .R8_UNORM,
                usage                   = SDL_GPU_TEXTUREUSAGE_SAMPLER,
                width                   = TEXT_ATLAS_WIDTH,
                height                  = TEXT_ATLAS_HEIGHT,
                layer_count_or_depth    = 1,
                num_levels              = 1,
                sample_count            = ._1,
            };
            page.texture = SDL_CreateGPUTexture(device, *info);
            check_sdl(page.texture != null, "SDL_CreateGPUTexture (text atlas)");
        }

        if !text_transfer_buffer {
            info := SDL_GPUTransferBufferCreateInfo.{
                usage = .UPLOAD,
                size  = TEXT_ATLAS_WIDTH * TEXT_ATLAS_HEIGHT,
            };
            text_transfer_buffer = SDL_CreateGPUTransferBuffer(device, *info);
            check_sdl(text_transfer_buffer != null, "SDL_CreateGPUTransferBuffer (text atlas)");
        }

        used_rows := page.next_y + page.row_height;
        assert(used_rows > 0 && used_rows <= TEXT_ATLAS_HEIGHT);
        bytes := cast(int) used_rows * TEXT_ATLAS_WIDTH;

        mapped := SDL_MapGPUTransferBuffer(device, text_transfer_buffer, true);
        check_sdl(mapped != null, "SDL_MapGPUTransferBuffer (text atlas)");
        focus_memcpy(mapped, page.pixels.data, bytes);
        SDL_UnmapGPUTransferBuffer(device, text_transfer_buffer);

        src := SDL_GPUTextureTransferInfo.{
            transfer_buffer = text_transfer_buffer,
            pixels_per_row  = TEXT_ATLAS_WIDTH,
            rows_per_layer  = xx used_rows,
        };
        dst := SDL_GPUTextureRegion.{
            texture = page.texture,
            w       = TEXT_ATLAS_WIDTH,
            h       = xx used_rows,
            d       = 1,
        };

        SDL_UploadToGPUTexture(pass, *src, *dst, true);
        page.dirty = false;
    }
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
