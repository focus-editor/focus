Pointer_Image :: enum u16 {
    NORMAL    :: 0;  // Normal arrow for pointing at stuff, or whatever.
    PRESSABLE :: 1;
    LOCKED    :: 2;  // No action can currently be performed.

    DRAGGING_HORIZONTAL   :: 3;
    DRAGGING_VERTICAL     :: 4;
    DRAGGING_FREE         :: 5;

    DRAGGING_NW_SE        :: 6;
    DRAGGING_NE_SW        :: 7;

    TEXT_SELECT           :: 8;
}

set_pointer_image :: (image: Pointer_Image) {
    requested_pointer = image;
}

pointer_end_frame :: () {
    image := requested_pointer;
    requested_pointer = .NORMAL;

    if image == applied_pointer return;

    cursor := pointers[image];
    if !cursor {
        cursor = SDL_CreateSystemCursor(CURSOR_IDS[image]);
        if !cursor return;
        pointers[image] = cursor;
    }

    if SDL_SetCursor(cursor) then applied_pointer = image;
}

deinit_mouse_pointers :: () {
    for cursor : pointers {
        if cursor then SDL_DestroyCursor(cursor);
    }
}


#scope_file

CURSOR_IDS :: SDL_SystemCursor.[
    .DEFAULT,      // NORMAL
    .POINTER,      // PRESSABLE
    .NOT_ALLOWED,  // LOCKED
    .EW_RESIZE,    // DRAGGING_HORIZONTAL
    .NS_RESIZE,    // DRAGGING_VERTICAL
    .MOVE,         // DRAGGING_FREE
    .NWSE_RESIZE,  // DRAGGING_NW_SE
    .NESW_RESIZE,  // DRAGGING_NE_SW
    .TEXT,         // TEXT_SELECT
];


pointers: [CURSOR_IDS.count] *SDL_Cursor;
requested_pointer: Pointer_Image = .NORMAL;
applied_pointer: Pointer_Image = .NORMAL;

