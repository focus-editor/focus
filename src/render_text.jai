get_font_at_size :: (name: string, font_data: string, pixel_height: int, hinting := true, anti_aliasing := Font_Anti_Aliasing.lcd) -> *Dynamic_Font {
    for font : font_faces {
        if font.name == name && font.character_height == pixel_height && font.hinting == hinting && font.anti_aliasing == anti_aliasing return font;
    }

    if !font_data || font_data.count > S32_MAX return null;

    if !ft_library {
        error := FT_Init_FreeType(*ft_library);
        if error then panic_messagebox("FT_Init_FreeType failed: %", error);
        startup_mark("FT_Init_FreeType");
    }

    face: FT_Face;
    if FT_New_Memory_Face(ft_library, font_data.data, xx font_data.count, 0, *face) return null;
    if FT_Set_Pixel_Sizes(face, 0, xx pixel_height) || FT_Select_Charmap(face, .UNICODE) {
        FT_Done_Face(face);
        return null;
    }

    push_allocator(focus_allocator);
    font := New(Dynamic_Font);
    font.name = copy_string(name);
    font.face = face;
    font.hinting = hinting;
    font.anti_aliasing = anti_aliasing;
    font.has_kerning = FT_HAS_KERNING(face);
    font.character_height = pixel_height;
    font.glyphs.allocator = focus_allocator;
    font.prepared.allocator = focus_allocator;

    y_scale := cast(float64) face.size.metrics.y_scale / (64.0 * 65536.0);
    font.default_line_spacing = cast(int) floor(y_scale * face.height + 0.5);

    em_glyph := FT_Get_Char_Index(face, #char "M");
    if em_glyph && !FT_Load_Glyph(face, em_glyph, FT_LOAD_DEFAULT) {
        font.em_width  = round_font_metric(face.glyph.metrics.width);
        font.x_advance = round_font_metric(face.glyph.metrics.horiAdvance);
    }

    font.missing_glyph = FT_Get_Char_Index(face, 0xFFFD);
    if !font.missing_glyph then font.missing_glyph = FT_Get_Char_Index(face, 0x2022);  // bullet
    if !font.missing_glyph then font.missing_glyph = FT_Get_Char_Index(face, #char "?");

    array_add(*font_faces, font);
    return font;
}

deinit_text :: () {
    for font : font_faces {
        FT_Done_Face(font.face);
        table_reset(*font.glyphs);
        array_free(font.prepared);
        free(font.name);
        free(font);
    }
    array_free(font_faces);
    if ft_library then FT_Done_FreeType(ft_library);
}

prepare_text :: (font: *Dynamic_Font, text: string) -> int {
    array_reset_keeping_memory(*font.prepared);
    return layout_text(font, text, prepare = true);
}

get_text_width :: (font: *Dynamic_Font, text: string) -> int {
    return layout_text(font, text, prepare = false);
}

get_cursor_pos_for_width :: (font: *Dynamic_Font, text: string, requested_width: int) -> s32 {
    if !text || requested_width <= 0 return 0;

    width: int;
    previous: u32;
    p   := text.data;
    end := p + text.count;
    while p < end {
        glyph := find_glyph(font, character_utf8_to_utf32(p, end - p));
        advance := glyph.advance + glyph_kerning(font, previous, glyph.index);
        next := unicode_next_character(p);

        width += advance;
        if width >= requested_width {
            if width - requested_width <= advance / 2 {
                return xx (next - text.data);
            } else {
                return xx (p - text.data);
            }
        }
        previous = glyph.index;
        p = next;
    }
    return xx text.count;
}

draw_prepared_text :: (font: *Dynamic_Font, x: int, y: int, color: u8, highlights: [] bool = .[], highlight_color: u8 = 0) {
    normal      := COLOR_MAP[color];
    highlighted := COLOR_MAP[highlight_color];
    for item : font.prepared {
        rgba := normal;
        if highlights && highlights[item.byte_offset] then rgba = highlighted;
        emit_glyph(item.glyph, cast(float) (x + item.x), cast(float) y, rgba);
    }
}

draw_text :: (font: *Dynamic_Font, x: int, y: int, text: string, color: u8) -> int {
    width := prepare_text(font, text);
    draw_prepared_text(font, x, y, color);
    return width;
}

draw_text_with_highlights :: (font: *Dynamic_Font, x: int, y: int, text: string, color: u8, highlights: [] bool = .[], highlight_color: u8 = 0) -> int {
    assert(text.count == highlights.count);
    width := prepare_text(font, text);
    draw_prepared_text(font, x, y, color, highlights, highlight_color);
    return width;
}

draw_code_lines :: (font: *Dynamic_Font, x: int, y: int, char_advance: float, line_height: float, lines: [] Code_Line, selections: [] Offset_Range, tab_size: s32, start_col: s32, $is_colored := true) {
    show_tabs := context.config.settings.show_tab_characters_in_selection;
    baseline := cast(float) y;

    for line : lines {
        sx  := cast(float) x + line.tab_spaces * char_advance;
        col := start_col + line.tab_spaces;
        p   := line.line.data;
        end := p + line.line.count;

        while p < end {
            codepoint := character_utf8_to_utf32(p, end - p);
            byte_offset := p - line.line.data;
            p = unicode_next_character(p);

            if codepoint == #char "\t" {
                if show_tabs && is_selected_byte(line.start_offset + byte_offset, selections) {
                    rgba := COLOR_MAP[0];
                    rgba.w = 0.2;
                    emit_glyph(find_glyph(font, codepoint), sx, baseline, rgba);
                }

                cells := tab_size - col % tab_size;
                col += cells;
                sx  += cells * char_advance;
            } else {
                #if is_colored {
                    rgba := COLOR_MAP[cast(int) line.tokens[byte_offset]];
                } else {
                    rgba := COLOR_MAP[0];
                }
                glyph := find_glyph(font, codepoint);
                if glyph.page then emit_glyph(glyph, sx, baseline, rgba);

                col += 1;
                sx  += char_advance;
            }
        }

        baseline -= line_height;
    }
}


Dynamic_Font :: struct {
    name: string;
    face: FT_Face;
    hinting: bool;
    anti_aliasing: Font_Anti_Aliasing;
    has_kerning: bool;
    missing_glyph: u32;

    character_height: int;
    default_line_spacing: int;
    em_width:  int;
    x_advance: int;

    glyphs: Table(u32, Glyph);
    prepared: [..] Positioned_Glyph;
}

Code_Line :: struct {
    line: string;
    start_offset: s32;
    tab_spaces:   s32;
    tokens: [] Token_Type;
}

#scope_file

Glyph :: struct {
    page: *Text_Atlas_Page;
    index:     u32;
    atlas_x:   s32;
    atlas_y:   s32;
    width:      s32;
    height:    s32;
    bearing_x: s32;
    ascent:    s32;
    advance:   int;
    lcd:       bool;
}

Positioned_Glyph :: struct {
    glyph: Glyph;
    x: int;
    byte_offset: int;
}

ft_library: FT_Library;
font_faces: [..] *Dynamic_Font;

layout_text :: (font: *Dynamic_Font, text: string, $prepare := false) -> width: int {
    if !text return 0;

    x: int;
    previous: u32;
    p := text.data;
    end := p + text.count;
    while p < end {
        glyph := find_glyph(font, character_utf8_to_utf32(p, end - p));
        x += glyph_kerning(font, previous, glyph.index);
        #if prepare {
            if glyph.page then array_add(*font.prepared, Positioned_Glyph.{ glyph, x, p - text.data });
        }
        x += glyph.advance;
        previous = glyph.index;
        p = unicode_next_character(p);
    }
    return x;
}

glyph_kerning :: inline (font: *Dynamic_Font, left: u32, right: u32) -> int {
    if !font.has_kerning || !left || !right return 0;

    delta: FT_Vector;
    if FT_Get_Kerning(font.face, left, right, xx FT_Kerning_Mode.DEFAULT, *delta) return 0;
    return delta.x >> 6;
}

find_glyph :: (font: *Dynamic_Font, codepoint: u32) -> Glyph {
    found, glyph := table_find(*font.glyphs, codepoint);
    if found return glyph;

    lookup := codepoint;
    if lookup == #char "\t" then lookup = #char "→";
    if lookup == #char "\n" then lookup = #char "¶";

    face := font.face;
    glyph.index = FT_Get_Char_Index(face, lookup);
    if !glyph.index then glyph.index = font.missing_glyph;

    flags: s32 = FT_LOAD_NO_BITMAP;
    if !font.hinting then flags |= FT_LOAD_NO_HINTING;

    load_error := FT_Load_Glyph(face, glyph.index, flags);
    if !load_error {
        slot := face.glyph;
        glyph.advance = slot.advance.x >> 6;
        glyph.ascent = xx (slot.metrics.horiBearingY >> 6);

        lcd := font.anti_aliasing == .lcd;
        render_mode := ifx lcd then FT_Render_Mode.LCD else .NORMAL;
        pixel_mode  := ifx lcd then FT_Pixel_Mode.LCD  else .GRAY;
        render_error := FT_Render_Glyph(slot, render_mode);
        if !render_error {
            bitmap := slot.bitmap;
            if bitmap.width && bitmap.rows && bitmap.pixel_mode == cast(u8) pixel_mode {
                glyph.bearing_x = slot.bitmap_left;
                glyph.width  = xx bitmap.width;
                glyph.height = xx bitmap.rows;
                glyph.lcd    = lcd;
                glyph.page, glyph.atlas_x, glyph.atlas_y = store_glyph_mask(bitmap.buffer, glyph.width, glyph.height, bitmap.pitch);
            }
        }
    }

    table_add(*font.glyphs, codepoint, glyph);
    return glyph;
}

emit_glyph :: inline (glyph: Glyph, x: float, baseline: float, color: Vector4) {
    if !glyph.page return;

    width := glyph.width;
    if glyph.lcd {
        assert(width % 3 == 0);
        width /= 3;
    }

    rect := Rect.{
        x = x + cast(float) glyph.bearing_x,
        y = baseline + cast(float) (glyph.ascent - glyph.height),
        w = xx width,
        h = xx glyph.height,
    };

    uv := Vector4.{
        cast(float) glyph.atlas_x / TEXT_ATLAS_WIDTH,
        cast(float) glyph.atlas_y / TEXT_ATLAS_HEIGHT,
        cast(float) (glyph.atlas_x + glyph.width) / TEXT_ATLAS_WIDTH,
        cast(float) (glyph.atlas_y + glyph.height) / TEXT_ATLAS_HEIGHT,
    };

    emit_quad(rect_to_render_pixels(rect), color, color, color, color, style = .text, page = glyph.page, uv = uv, lcd = glyph.lcd);
}

is_selected_byte :: inline (offset: int, selections: [] Offset_Range) -> bool {
    for selections {
        if offset >= it.start && offset < it.end return true;
    }
    return false;
}

round_font_metric :: inline (x: int) -> int {
    if x >= 0 return (x + 0x1f) >> 6;
    return -(((-x) + 0x1f) >> 6);
}

