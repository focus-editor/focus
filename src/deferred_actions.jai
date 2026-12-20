execute_deferred_actions :: () {
    while true {
        result := execute_top_action();
        if #complete result == {
            case .WAIT;     break;      // continue the main editor loop
            case .NEXT;                 // proceed without removing top action
            case .DONE;     remove_top_action();
            case .CANCEL;   clear_action_queue();
        }
    }
}

defer_action_switch_to_project :: (path: string) {
    clear_action_queue();
    push_action(.reload_workspace, .{ type = .reload_workspace, reload_workspace = .{ automatic = false } });
    push_action(.load_project_config, .{ type = .load_project_config, load_project_config = .{ path = copy_string(path) } });
    push_action(.abort_workspace_scanning);
    push_action(.wait_for_killed_command_to_stop);
    push_action(.kill_running_command);
    defer_action_save_all_buffers();
}

defer_action_reload_workspace :: (automatic: bool) {
    clear_action_queue();
    push_action(.reload_workspace, .{ type = .reload_workspace, reload_workspace = .{ automatic = automatic } });
    push_action(.wait_for_killed_command_to_stop);
    push_action(.kill_running_command);
    defer_action_save_all_buffers();
}

defer_action_close_project :: () {
    clear_action_queue();
    push_action(.reload_workspace, .{ type = .reload_workspace, reload_workspace = .{ automatic = false } });
    push_action(.close_project);
    push_action(.abort_workspace_scanning);
    push_action(.wait_for_killed_command_to_stop);
    push_action(.kill_running_command);
    defer_action_save_all_buffers();
}

defer_action_refresh_config_or_theme :: (path: string) {
    // Insert actions at the back of the queue without destroying the existing queue
    push_actions_back(.[
        .{.refresh_config_or_theme, .{ type = .refresh_config_or_theme, refresh_config_or_theme = .{ path = copy_string(path) } }},
        .{.wait_for_workspace_scanning_to_finish, .{}},
    ]);
}

defer_action_quit :: () {
    clear_action_queue();
    push_action(.quit);
    push_action(.wait_for_killed_command_to_stop);
    push_action(.kill_running_command);
    defer_action_save_all_buffers();
}

defer_action_build_command :: (command_id: s64) {
    if action_already_queued(.build_command) {
        log("Skipping build command because one is already queued");
        return;
    }

    push_actions_back(.[
        .{.build_command, .{ type = .build_command, build_command = .{ command_id = command_id } }},
        .{.wait_for_killed_command_to_stop, .{}},
        .{.kill_running_command, .{}},
        .{.wait_for_workspace_scanning_to_finish, .{}},
    ]);
}

defer_action_save_as :: (buffer_id: Buffer_Id) {
    push_action(.save_as, .{ type = .save_as, save_as = .{ buffer_id = buffer_id } });
}

defer_action_overwrite_buffer :: (buffer_id: Buffer_Id) {
    clear_action_queue();
    buffer := get_buffer(buffer_id);
    assert(buffer.has_file && buffer.file.full_path != "");
    push_action(.confirm_overwrite, .{ type = .confirm_overwrite, confirm_overwrite = .{ buffer_id = buffer_id, is_move = false, file_path = copy_string(buffer.file.full_path) } });
}

defer_action_move :: (buffer_id: Buffer_Id) {
    push_action(.save_as, .{ type = .save_as, save_as = .{ buffer_id = buffer_id, is_move = true } });
}

defer_action_delete :: (buffer_id: Buffer_Id) {
    push_action(.delete, .{ type = .delete, delete = .{ buffer_id = buffer_id } });
}

defer_action_close_pane :: (pane: *Editor_Pane) {
    if !pane return;
    push_action(.close_pane, .{ type = .close_pane, close_pane = .{ pane = pane } });
}

defer_action_close_editor :: (editor_id: Editor_Id) {
    push_action(.close_editor, .{ type = .close_editor, close_editor = .{ editor_id = editor_id } });
    editor, buffer := get_editor_and_buffer(editor_id);
    if is_unsaved(buffer) && num_editors_for_buffer_in_the_tree(editor.buffer_id) <= 1 then defer_action_save_buffers(.[editor.buffer_id]);
}

defer_action_close_editors_for_pane :: (pane: *Editor_Pane, except: Editor_Id = -1, notify := false) {
    if !pane return;
    push_action(.close_editors_for_pane, .{ type = .close_editors_for_pane, close_editors_for_pane = .{ pane = pane, except = except, notify = notify } });
}

defer_action_close_all_editors :: () {
    push_action(.close_all_editors);
}

defer_action_close_other_panes :: () {
    push_action(.close_other_panes);
}

defer_action_save_all_buffers :: () {
    unsaved_buffer_ids := get_unsaved_buffer_ids();
    push_action(.save_buffers, .{ type = .save_buffers, save_buffers = .{ buffer_ids = array_copy(unsaved_buffer_ids) } });
}

defer_action_save_buffers :: (buffer_ids: [] Buffer_Id) {
    push_action(.save_buffers, .{ type = .save_buffers, save_buffers = .{ buffer_ids = array_copy(buffer_ids) } });
}


Deferred_Action_Id :: #type,distinct s64;


#scope_file

push_action :: (kind: Deferred_Action.Kind, details: Deferred_Action.Details = .{}) {
    log("PUSH: %\n", kind);
    last_action_id += 1;

    array_add(*actions, .{ id = last_action_id, kind = kind, details = details});

    redraw_requested = true;  // if we push an action during drawing we have to redraw
}

push_actions_back :: (action_data: [] Deferred_Action_Data) {
    index := 0;

    for action_data {
        last_action_id += 1;
        array_insert_at(*actions, .{ id = last_action_id, kind = it.kind, details = it.details }, index);
        index += 1;
    }

    redraw_requested = true;
}

action_already_queued :: (kind: Deferred_Action.Kind) -> bool {
    for actions {
        if it.kind == kind return true;
    }
    return false;
}

execute_top_action :: () -> Action_Result {
    if !actions return .WAIT;

    action := actions[actions.count-1];

    if #complete action.kind == {
        case .quit;                                     return execute_quit(action);
        case .save_as;                                  return execute_save_as(action);
        case .save_buffers;                             return execute_save_buffers(action);
        case .delete;                                   return execute_delete(action);
        case .confirm_overwrite;                        return execute_confirm_overwrite(action);
        case .kill_running_command;                     return execute_kill_running_command(action);
        case .load_project_config;                      return execute_load_project_config(action);
        case .close_project;                            return execute_close_project(action);
        case .refresh_config_or_theme;                  return execute_refresh_config_or_theme(action);
        case .reload_workspace;                         return execute_reload_workspace(action);
        case .build_command;                            return execute_build_command(action);
        case .abort_workspace_scanning;                 return execute_abort_workspace_scanning(action);
        case .wait_for_workspace_scanning_to_finish;    return execute_wait_for_scanning(action);
        case .wait_for_killed_command_to_stop;          return execute_wait_for_killed_command_to_stop(action);
        case .close_editor;                             return execute_close_editor(action);
        case .close_editors_for_pane;                   return execute_close_editors_for_pane(action);
        case .close_all_editors;                        return execute_close_all_editors(action);
        case .close_pane;                               return execute_close_pane(action);
        case .close_other_panes;                        return execute_close_other_panes(action);
    }
}

remove_top_action :: () {
    action := pop(*actions);

    log("POP: %\n", action.kind);

    if #complete action.kind == {
        case .load_project_config;
            using action.details.load_project_config;
            if path { free(path); path = ""; }

        case .refresh_config_or_theme;
            using action.details.refresh_config_or_theme;
            if path { free(path); path = ""; }

        case .confirm_overwrite;
            using action.details.confirm_overwrite;
            if file_path { free(file_path); file_path = ""; }

        case .save_buffers;
            using action.details.save_buffers;
            array_free(buffer_ids);

        // Nothing to free
        case .quit;
        case .save_as;
        case .delete;
        case .kill_running_command;
        case .reload_workspace;
        case .close_project;
        case .build_command;
        case .abort_workspace_scanning;
        case .wait_for_workspace_scanning_to_finish;
        case .wait_for_killed_command_to_stop;
        case .close_editor;
        case .close_editors_for_pane;
        case .close_all_editors;
        case .close_pane;
        case .close_other_panes;
    }
}

clear_action_queue :: () {
    while actions  remove_top_action();
}

actions: [..] Deferred_Action;
last_action_id: Deferred_Action_Id = -1;

Deferred_Action :: struct {
    id: Deferred_Action_Id;
    kind: Kind;
    using details: Details;

    Details_Type :: enum {
        save_as;
        save_buffers;
        confirm_overwrite;
        delete;
        load_project_config;
        reload_workspace;
        refresh_config_or_theme;
        build_command;
        close_editor;
        close_editors_for_pane;
        close_pane;
    }

    Details :: union type: Details_Type {
        .save_as                ,, save_as:                 struct { buffer_id: Buffer_Id; is_move: bool; }
        .save_buffers           ,, save_buffers:            struct { buffer_ids: [] Buffer_Id; }
        .confirm_overwrite      ,, confirm_overwrite:       struct { buffer_id: Buffer_Id; is_move: bool; file_path: string; }
        .delete                 ,, delete:                  struct { buffer_id: Buffer_Id; }
        .load_project_config    ,, load_project_config:     struct { path: string; }
        .reload_workspace       ,, reload_workspace:        struct { automatic: bool; }
        .refresh_config_or_theme,, refresh_config_or_theme: struct { path: string; }
        .build_command          ,, build_command:           struct { command_id: s64; }
        .close_editor           ,, close_editor:            struct { editor_id: Editor_Id; }
        .close_editors_for_pane ,, close_editors_for_pane:  struct { pane: *Editor_Pane; except: Editor_Id; notify: bool; }
        .close_pane             ,, close_pane:              struct { pane: *Editor_Pane; }
    }

    Kind :: enum {
        quit;
        save_as;
        save_buffers;
        delete;
        confirm_overwrite;
        kill_running_command;
        build_command;
        load_project_config;
        close_project;
        reload_workspace;
        refresh_config_or_theme;
        abort_workspace_scanning;
        wait_for_workspace_scanning_to_finish;
        wait_for_killed_command_to_stop;
        close_editor;
        close_editors_for_pane;
        close_all_editors;
        close_pane;
        close_other_panes;
    }
}

Deferred_Action_Data :: struct {
    kind: Deferred_Action.Kind;
    details: Deferred_Action.Details;
}

Action_Result :: enum {
    DONE;
    NEXT;
    CANCEL;
    WAIT;
}


//
// Actual commands that do something:
//

execute_quit :: (action: Deferred_Action) -> Action_Result {
    should_quit = true;
    return .DONE;
}

execute_save_buffers :: (action: Deferred_Action) -> Action_Result {
    buffer_ids := action.details.save_buffers.buffer_ids;
    result := dialog_get_result(*unsaved_buffers_dialog, action.id);
    if #complete result == {
        case .UNINITTED;
            for buffer_ids {
                buffer := get_buffer(it);
                if !is_unsaved(buffer) remove it;
            }
            if buffer_ids {
                show_dialog(*unsaved_buffers_dialog, action.id, .{ buffer_ids = buffer_ids });
                return .WAIT;
            }
            return .DONE;

        case .OK_TO_ALL; #through;
        case .OK;
            buffer_ids_to_save := array_copy(buffer_ids,, temp);  // otherwise remove_top_action will destroy it
            remove_top_action();
            for < buffer_ids_to_save  save(it);
            return .NEXT;

        case .NO_TO_ALL; return .DONE;
        case .PENDING;   return .WAIT;
        case .CANCEL;    return .CANCEL;
    }
}

execute_save_as :: (action: Deferred_Action) -> Action_Result {
    using action.details.save_as;

    buffer := get_buffer(buffer_id);
    if is_move && !buffer.has_file then is_move = false;  // if we attempt to move a buffer without a file, save as instead

    _save_to_file_path :: (buffer: *Buffer, file_path: string, is_move: bool) -> Action_Result {
        if file_exists(file_path) {
            remove_top_action();
            push_action(.confirm_overwrite, .{ type = .confirm_overwrite, confirm_overwrite = .{ buffer_id = buffer.id, is_move = is_move, file_path = copy_string(file_path) } });
            return .NEXT;
        } else {
            found, directory, file := split_from_right(file_path, #char "/");
            if found && directory.count > 0 {
                success := make_directory_if_it_does_not_exist(directory, recursive=true);
                if !success {
                    add_user_error("Unable to make directory '%'", directory);
                    return .CANCEL;
                }
            }
            save_buffer_to_file(buffer, file_path);
            if buffer.error_when_saving {
                add_user_error("Unable to save file into '%'", file_path);
                return .CANCEL;
            }
            if is_move {
                deleted := delete_buffer_from_disk(buffer);
                if !deleted then add_user_error("Couldn't delete the original file '%'", buffer.file.full_path);
            }
            return .DONE;
        }
    }

    if context.config.settings.prefer_system_file_dialogs {
        #if OS == .WINDOWS {
            file_path, success := platform_get_save_file_name(get_buffer_name(buffer));
            if !success return .CANCEL;
            return _save_to_file_path(buffer, file_path, is_move);
        } else #if OS == .MACOS {
            location := ifx buffer.has_file then buffer.file.full_path else get_buffer_name(buffer);
            result, file_path := platform_get_save_file_name(action.id, location);
            if result == .PENDING return .WAIT;
            if result == .CANCEL return .CANCEL;
            return _save_to_file_path(buffer, file_path, is_move);
        }
    }

    result, file_path := open_file_dialog_get_result(action.id);
    if #complete result == {
        case .UNINITTED;
            show_open_file_dialog(ifx is_move then .move else .save, buffer_id, triggered_by = action.id);
            return .WAIT;

        case .SELECTED_PATH;
            return _save_to_file_path(buffer, file_path, is_move);

        case .PENDING;   return .WAIT;
        case .CANCEL;    return .CANCEL;
    }

    return .DONE;
}

execute_delete :: (action: Deferred_Action) -> Action_Result {
    using action.details.delete;

    _close_editors_for_buffer :: (buffer_id: Buffer_Id) {
        for editor : open_editors {
            if editor.buffer_id == buffer_id {
                pane := close_editor_by_id(editor.id);
                if context.config.settings.closing_last_editor_in_pane_should_close_pane && pane && !pane.editor_ids then close_pane(pane);
            }
        }
    }

    buffer := get_buffer(buffer_id);
    if buffer.readonly  { add_user_warning("Can't delete a readonly buffer"); return .CANCEL; }
    if !buffer.has_file { _close_editors_for_buffer(buffer_id); return .DONE; }  // no one cares it doesn't have a file, they just want it gone

    result := dialog_get_result(*delete_file_dialog, action.id);
    if #complete result == {
        case .UNINITTED;
            show_dialog(*delete_file_dialog, action.id, .{ buffer_id = buffer_id });
            return .WAIT;

        case .OK_TO_ALL; #through;
        case .OK;        #through;
        case .NO_TO_ALL;
            deleted := delete_buffer_from_disk(buffer);
            if !deleted {
                add_user_error("Couldn't delete file '%'", buffer.file.full_path);
                return .CANCEL;
            }
            add_success_message("File '%' has been deleted", buffer.file.full_path, dismiss_in_seconds = 3);
            _close_editors_for_buffer(buffer_id);
            return .DONE;

        case .PENDING;   return .WAIT;
        case .CANCEL;    return .CANCEL;
    }
}

execute_confirm_overwrite :: (action: Deferred_Action) -> Action_Result {
    using action.details.confirm_overwrite;

    result := dialog_get_result(*confirm_overwrite_dialog, action.id);
    if #complete result == {
        case .UNINITTED;
            show_dialog(*confirm_overwrite_dialog, action.id, .{ path = file_path });
            return .WAIT;

        case .OK_TO_ALL; #through;
        case .OK;        #through;
        case .NO_TO_ALL;  // there's no button "No" in the dialog, just listing here because of the #complete
            buffer := get_buffer(buffer_id);

            if buffer.has_file && platform_path_equals(buffer.file.full_path, file_path) {
                // The user selected the same file as a target. Just save.
                save_buffer(buffer);
            } else {
                save_buffer_to_file(buffer, file_path);
                if buffer.error_when_saving {
                    add_user_error("Unable to save file into '%'", file_path);
                    return .CANCEL;
                }
                if is_move {
                    deleted := delete_buffer_from_disk(buffer);
                    if !deleted then add_user_error("Couldn't delete the original file '%'", buffer.file.full_path);
                }
            }
            return .DONE;

        case .PENDING;   return .WAIT;
        case .CANCEL;    return .CANCEL;
    }
}

execute_kill_running_command :: (action: Deferred_Action) -> Action_Result {
    if !build_get_running_command_name() return .DONE;

    result := dialog_get_result(*kill_running_command_dialog, action.id);
    if #complete result == {
        case .UNINITTED;
            show_dialog(*kill_running_command_dialog, action.id, .{ });
            return .WAIT;

        case .OK_TO_ALL; #through;
        case .OK;        #through;
        case .NO_TO_ALL;
            build_kill_running_command();
            kill_running_command_dialog.result = .PENDING;
            redraw_requested = true;
            return .DONE;

        case .PENDING;   return .WAIT;
        case .CANCEL;    return .CANCEL;
    }
}

execute_load_project_config :: (action: Deferred_Action) -> Action_Result {
    path := action.details.load_project_config.path;

    loaded_project_config := load_config(path);
    if !loaded_project_config.loaded {
        add_user_error("Couldn't load project config from '%'", path, dismiss_in_seconds = 10, tag = .config);
        free_loaded_config(*loaded_project_config);
        return .CANCEL;
    }

    merge_and_apply_configs(*global_config, *loaded_project_config);

    return .DONE;
}

execute_close_project :: (action: Deferred_Action) -> Action_Result {
    global_config_path := get_global_config_path();

    loaded_global_config := load_config(global_config_path);
    if !loaded_global_config.loaded {
        add_user_error("Couldn't close project because the global config failed to load", dismiss_in_seconds = 10, tag = .config);
        free_loaded_config(*loaded_global_config);
        return .CANCEL;
    }

    merge_and_apply_configs(*loaded_global_config);

    return .DONE;
}

execute_refresh_config_or_theme :: (action: Deferred_Action) -> Action_Result {
    path := action.details.refresh_config_or_theme.path;
    if is_our_config_file(path) {
        refresh_config(path);
    } else if is_config_theme_dependency(path) {
        refresh_current_theme();
    }
    return .DONE;
}

execute_reload_workspace :: (action: Deferred_Action) -> Action_Result {
    reload_workspace(action.details.reload_workspace.automatic);
    return .CANCEL;  // final command
}

execute_build_command :: (action: Deferred_Action) -> Action_Result {
    command_id := action.details.build_command.command_id;
    command := ifx command_id > 0 then *context.config.build.commands[command_id-1] else *context.config.build.defaults;
    execute_build_command(command);
    return .CANCEL;  // final command
}

execute_abort_workspace_scanning :: (action: Deferred_Action) -> Action_Result {
    if !workspace_scan_complete then abort_workspace_scanning_and_shut_down_threads();
    return .DONE;
}

execute_wait_for_scanning :: (action: Deferred_Action) -> Action_Result {
    clear_user_messages(.build);
    if !workspace_scan_complete {
        add_user_warning("Waiting for the workspace scan to finish...", tag = .build);
        return .WAIT;
    }
    return .DONE;
}

execute_wait_for_killed_command_to_stop :: (action: Deferred_Action) -> Action_Result {
    if build_get_running_command_name() return .WAIT;
    return .DONE;
}

execute_close_editor :: (action: Deferred_Action) -> Action_Result {
    editor_id := action.details.close_editor.editor_id;
    pane := close_editor_by_id(editor_id);
    if context.config.settings.closing_last_editor_in_pane_should_close_pane && pane && !pane.editor_ids then close_pane(pane);
    return .DONE;
}

execute_close_editors_for_pane :: (action: Deferred_Action) -> Action_Result {
    using action.details.close_editors_for_pane;

    num_closed := 0;
    {
        editors_to_close: [..] Editor_Id;
        editors_to_close.allocator = temp;
        for pane.editor_ids {
            if it == except continue;
            array_add(*editors_to_close, it);
        }

        for editors_to_close {
            close_editor_by_id(it);
            num_closed += 1;
        }
    }
    if notify then add_success_message("Closed % editor%", num_closed, ifx num_closed != 1 then "s" else "", dismiss_in_seconds = 3);

    return .DONE;
}

execute_close_all_editors :: (action: Deferred_Action) -> Action_Result {
    close_all_editors();
    return .DONE;
}

execute_close_pane :: (action: Deferred_Action) -> Action_Result {
    pane := action.details.close_pane.pane;
    close_pane(pane);
    return .DONE;
}

execute_close_other_panes :: (action: Deferred_Action) -> Action_Result {
    close_other_panes();
    return .DONE;
}

