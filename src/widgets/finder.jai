init_finder :: () {
    num_cpus := get_num_cpus();
    num_threads := max(num_cpus - 1, 1);

    thread_group = Thread_Group.{};
    init(*thread_group, num_threads, group_proc = search_threadproc, temporary_storage_size = 1024 * 1024, group_name = "Finder");
    thread_group.logging = false;
    for * thread_group.worker_info { it.thread.starting_context.logger_data = context.logger_data; }

    start(*thread_group);

    finder.initted = true;
    if !is_empty(finder.input.text) then finder.need_to_refresh_results = true;
}

deinit_finder :: () {
    if finder.initted shutdown(*thread_group);

    // These tasks are also tracked in outstanding_tasks.
    array_reset_keeping_memory(*finder.request.completed_tasks);

    while outstanding_tasks.count {
        free_task(outstanding_tasks[outstanding_tasks.count - 1]);
    }

    reset_search_request(*finder.request, "", "", "");
    reset_results();
    text_input_fully_clear(*finder.input);
    finder.initted = false;
}

finder_handle_event :: (event: *SDL_Event) -> handled: bool {
    if !event return false;

    using finder;

    if event.type == .KEY_DOWN {
        handled := text_input_handle_event(get_active_input(), event);
        if handled { start_new_search(); return true; }

        action, mapping := map_event_to_action(event, Action_Search_Dialog);
        if action == {
            case .toggle_expand;            toggle_expand();                                        return true;
            case .toggle_case_sensitive;    finder_toggle_case_sensitive();                         return true;
            case .toggle_whole_word;        finder_toggle_whole_word();                             return true;
            case .toggle_regex_search;      finder_toggle_regex_search();                           return true;

            case .move_up;                  move_cursor(-1, wrap = true);                           return true;
            case .move_down;                move_cursor( 1, wrap = true);                           return true;
            case .move_up_fast;             move_cursor(-5);                                        return true;
            case .move_down_fast;           move_cursor( 5);                                        return true;
            case .move_up_one_page;         move_cursor(-per_page);                                 return true;
            case .move_down_one_page;       move_cursor( per_page);                                 return true;

            case .escape;                     #through;
            case .close_dialog;               finder_close();                                       return true;
            case .focus_next_ui_element;      finder_go_to_next_input();                            return true;
            case .focus_previous_ui_element;  finder_go_to_previous_input();                        return true;

            case .open_entry;               finder_open_selected_result(.in_place);                 return true;
            case .open_entry_in_side_pane;  finder_open_selected_result(.on_the_side);              return true;

            case .switch_to_left_pane;      finder_open_selected_result(.left);                     return true;
            case .switch_to_right_pane;     finder_open_selected_result(.right);                    return true;
            case .switch_to_top_pane;       finder_open_selected_result(.top);                      return true;
            case .switch_to_bottom_pane;    finder_open_selected_result(.bottom);                   return true;

            case .switch_to_pane_1;         finder_open_selected_result_in_pane(1);                 return true;
            case .switch_to_pane_2;         finder_open_selected_result_in_pane(2);                 return true;
            case .switch_to_pane_3;         finder_open_selected_result_in_pane(3);                 return true;
            case .switch_to_pane_4;         finder_open_selected_result_in_pane(4);                 return true;
            case .switch_to_pane_5;         finder_open_selected_result_in_pane(5);                 return true;
            case .switch_to_pane_6;         finder_open_selected_result_in_pane(6);                 return true;
            case .switch_to_pane_7;         finder_open_selected_result_in_pane(7);                 return true;
            case .switch_to_pane_8;         finder_open_selected_result_in_pane(8);                 return true;
            case .switch_to_pane_9;         finder_open_selected_result_in_pane(9);                 return true;
        }
        return false;

    } else if event.type == .TEXT_INPUT {
        text_input_type_text(get_active_input(), event.text.text);
        start_new_search();
        return true;
    }
    return false;
}

finder_is_open :: () -> bool {
    return active_global_widget == .finder;
}

finder_open :: () {
    active_global_widget = .finder;

    using finder;
    input.cursor.sel = 0;
    input.cursor.pos = xx input.text.count;

    active_input = .input;
    case_sensitive_toggled_manually = false;

    maybe_refresh_results();
}

finder_close :: () {
    activate_editors();
}

finder_activate_input :: inline (input: Finder.Active_Input) {
    finder.active_input = input;
}

finder_go_to_next_input :: () {
    NUM_INPUTS :: #run enum_highest_value(Finder.Active_Input) + 1;
    next_input := (cast(u32) finder.active_input + 1) % NUM_INPUTS;
    finder_activate_input(cast(Finder.Active_Input) next_input);
}

finder_go_to_previous_input :: () {
    NUM_INPUTS :: #run enum_highest_value(Finder.Active_Input) + 1;
    current_input := cast(u32) finder.active_input;
    next_input := ifx current_input == 0 then NUM_INPUTS - 1 else current_input - 1;
    finder_activate_input(cast(Finder.Active_Input) next_input);
}

finder_open_from_editor :: () {
    editor, buffer := get_active_editor_and_buffer();

    // If there was some text selected that doesn't span more than one line, use it for search
    if editor && editor.cursors.count == 1 {
        cursor := editor.cursors[0];
        selected_text := get_selected_string(cursor, buffer);
        if selected_text && selected_text != to_string(finder.input.text) && offset_to_real_line(buffer, cursor.pos) == offset_to_real_line(buffer, cursor.sel) {
            replace_text(*finder.input, selected_text);
            reset_results();
            start_new_search();
        }
    }

    finder_open();
}

finder_update :: () {
    using finder;
    if !initted return;

    maybe_refresh_results();

    if !outstanding_tasks return;

    tasks := get_completed_work(*thread_group);
    for tasks {
        task := cast(*Search_Task) it;

        if request.id != task.request_id {
            // Old task, ignore
            free_task(task);
            continue;
        }

        array_add(*request.completed_tasks, task);
        request.num_tasks_left -= 1;
        if request.num_tasks_left == 0 {
            old_selected := -1;
            old_match: Search_Result;
            if request.preserve_result_position && selected >= 0 && selected < results.count {
                old_selected = selected;
                old_match = results[selected];
            }

            // Received all data, collect all results for displaying
            total_results := 0;
            result_limit_reached = false;
            for request.completed_tasks {
                total_results += it.results.count;
                if it.results.count == it.max_results then result_limit_reached = true;
            }

            array_resize(*results, total_results, initialize = false);
            i := 0;
            for request.completed_tasks {
                if !it.results continue;
                focus_memcpy(results.data + i, it.results.data, it.results.count * size_of(Search_Result));
                i += it.results.count;
            }

            compare_search_results :: (r1: Search_Result, r2: Search_Result) -> s64 {
                return cast,no_check(s64) r1.sort_key - cast,no_check(s64) r2.sort_key;
            }

            quick_sort(results, compare_search_results);

            if needle then free(needle);
            needle = copy_string(request.needle);

            // Clean up task data
            for request.completed_tasks free_task(it);
            array_reset_keeping_memory(*request.completed_tasks);

            restore_result_position(old_selected, old_match);
            request.in_progress = false;
        }
    }

    if request.in_progress || (finder_is_open() && need_to_refresh_results) then redraw_requested = true;
}

finder_open_selected_result :: (placement: Editor_Placement, selected_num := -1) {
    using finder;
    if request.in_progress || need_to_refresh_results return;
    if selected_num >= 0 then selected = selected_num;
    if selected >= results.count return;

    result := results[selected];
    editors_open_buffer(result.buffer_id, placement);
    jump_to_search_result(result);
}

finder_open_selected_result_in_pane :: (number: s64) {
    using finder;
    if request.in_progress || need_to_refresh_results return;
    if selected >= results.count return;

    target_pane := editors_find_pane_by_number(number);
    if !target_pane {
        add_user_error("Pane number % doesn't exist", number, dismiss_in_seconds = 3);
        return;
    }

    result := finder.results[finder.selected];
    editors_open_buffer_in_pane(result.buffer_id, target_pane);
    jump_to_search_result(result);
}

jump_to_search_result :: (result: Search_Result) {
    activate_editors();
    editor, buffer := get_active_editor_and_buffer();
    match_start := min(result.match_offset,                      xx buffer.bytes.count);  // buffer could've changed, so offset may not be valid any more
    match_end   := min(result.match_offset + result.match_count, xx buffer.bytes.count);
    cursor := leave_only_original_cursor(editor);
    cursor.sel = xx match_start;
    cursor.pos = xx match_end;

    editor.scroll_to_cursor = .yes;
}

finder_toggle_whole_word :: () {
    using finder;

    whole_word = !whole_word;
    start_new_search(force = true);
}

finder_toggle_case_sensitive :: () {
    using finder;

    case_sensitive = !case_sensitive;
    case_sensitive_toggled_manually = true;

    start_new_search(force = true);
}

finder_toggle_regex_search :: () {
    using finder;

    regex_search = !regex_search;
    start_new_search(force = true);
}

#scope_file

get_active_input :: () -> *Text_Input {
    using finder;

    if #complete active_input == {
        case .input;    return *input;
        case .include;  return *include;
        case .exclude;  return *exclude;
    }
}

move_cursor :: (delta: s64, wrap := false, snap := true) {
    using finder;
    if !results return;

    selected += delta;

    if wrap {
        if selected < 0 then selected = max(0, results.count - 1);
        if selected >= results.count then selected = 0;
    } else {
        if selected < 0 then selected = 0;
        if selected >= results.count then selected = results.count - 1;
    }
    scroll_to_cursor = ifx snap then Scroll_Mode.snap else .yes;
}

maybe_refresh_results :: () {
    using finder;
    if !initted || !finder_is_open() || !need_to_refresh_results || request.in_progress return;
    need_to_refresh_results = false;

    start_new_search(force = true);
    if !request.in_progress && results then reset_results();
}

restore_result_position :: (old_selected: int, old_match: Search_Result) {
    using finder;

    selected_by_mouse = -1;
    if old_selected < 0 || !results {
        selected = 0;
        scroll_to_cursor = .no;
        scroll_y = 0;
        scroll_anim.target = 0;
        return;
    }

    selected = clamp(old_selected, 0, results.count - 1);
    best_distance := S64_MAX;
    for result : results {
        if result.buffer_id != old_match.buffer_id continue;
        distance := abs(cast(s64) result.match_offset - old_match.match_offset);
        if distance == 0 && result.match_count == old_match.match_count {
            selected = it_index;
            break;
        }
        if distance < best_distance {
            best_distance = distance;
            selected = it_index;
        }
    }

    old_y := old_selected * row_height - scroll_y;
    if selected != old_selected && old_y < viewport_height && old_y + row_height > 0 {
        delta := cast(s32) ((selected - old_selected) * row_height);
        scroll_y += delta;
        scroll_anim.start  += delta;
        scroll_anim.target += delta;
    }
}

start_new_search :: (force := false) {
    using finder;

    if !initted return;

    new_needle, new_include, new_exclude := to_string(input.text), to_string(include.text), to_string(exclude.text);

    if !new_needle {
        reset_search_request(*request, new_needle, new_include, new_exclude);
        reset_results();
        return;
    }

    if context.config.settings.search_is_case_sensitive_when_uppercase_present && !case_sensitive_toggled_manually {
        case_sensitive = contains_uppercase_ascii(new_needle);
    }

    same_query := request.needle         == new_needle     &&
                  request.include        == new_include    &&
                  request.exclude        == new_exclude    &&
                  request.case_sensitive == case_sensitive &&
                  request.whole_word     == whole_word     &&
                  request.regex_search   == regex_search;
    if !force && same_query return;

    if regex_search {
        regex: re.Regexp;

        flags := BASE_REGEX_FLAGS;
        if !case_sensitive flags |= .FoldCase;

        regex, regex_is_valid = re.compile(new_needle, flags);
        if !regex_is_valid {
            reset_search_request(*request, "", "", "");
            reset_results();
            return;
        }

        re.uninit(*regex);
    }

    request.case_sensitive = case_sensitive;
    request.whole_word     = whole_word;
    request.regex_search   = regex_search;
    reset_search_request(*request, new_needle, new_include, new_exclude);
    request.preserve_result_position = same_query;
    need_to_refresh_results = false;

    num_threads := thread_group.worker_info.count;
    assert(num_threads > 0);

    buffer_ptrs_snapshot := get_immutable_buffer_ptrs_snapshot();
    if !buffer_ptrs_snapshot {
        reset_results();
        return;
    }

    max_results := context.config.settings.search_max_results;
    num_tasks := min(num_threads, buffer_ptrs_snapshot.count, max_results);
    buffers_per_task := buffer_ptrs_snapshot.count / num_tasks;
    extra_buffers := buffer_ptrs_snapshot.count % num_tasks;
    results_per_task := max_results / num_tasks;
    extra_results := max_results % num_tasks;
    buffer_start_index := 0;

    task_needle := request.needle;
    if !request.case_sensitive && !request.regex_search {
        task_needle = to_lower_copy(task_needle,, temp);
    }

    for 0..num_tasks-1 {
        task := New(Search_Task);
        task.request_id = request.id;
        task.needle  = copy_string(task_needle);
        task.include = copy_string(request.include);
        task.exclude = copy_string(request.exclude);
        task.skip_table = array_copy(request.skip_table);
        task.buffer_ptrs_snapshot = buffer_ptrs_snapshot;
        task.buffer_start_index = buffer_start_index;
        task.buffer_end_index   = buffer_start_index + buffers_per_task - 1;
        if it < extra_buffers then task.buffer_end_index += 1;
        task.case_sensitive = request.case_sensitive;
        task.whole_word = request.whole_word;
        task.regex_search = request.regex_search;
        task.max_results = results_per_task + (ifx it < extra_results then 1 else 0);
        task.results.allocator = focus_allocator;
        array_reserve(*task.results, task.max_results);
        task.config_snapshot = acquire_current_config_snapshot();

        begin_buffer_snapshot_use();
        array_add(*outstanding_tasks, task);
        add_work(*thread_group, task, needle);
        request.num_tasks_left += 1;  // only modified in the main thread so no atomics needed

        buffer_start_index = task.buffer_end_index + 1;
    }

    request.in_progress = request.num_tasks_left > 0;
    if !request.in_progress || (regex_search && !same_query) then reset_results();
}

search_threadproc :: (group: *Thread_Group, thread: *Thread, work: *void) -> Thread_Continue_Status {
    using task := cast(*Search_Task) work;
    if search_task_is_stale(task) return .CONTINUE;

    context_set_config_snapshot(task.config_snapshot);
    defer buffer_settings_cache_destroy();

    regex: re.Regexp;
    if regex_search {
        // Compile the regex for each threadproc for thread safety
        re_text := ifx whole_word then tprint("\\w%\\w", needle) else needle;
        flags := BASE_REGEX_FLAGS;
        if !case_sensitive then flags |= .FoldCase;
        regex = re.compile(re_text, flags);  // NOTE: the validity of this regex has been determined by previous code
    }
    defer if regex_search then re.uninit(*regex);

    includes := parse_finder_file_filters(include);
    excludes := parse_finder_file_filters(exclude);

    for buffer : array_view(buffer_ptrs_snapshot, buffer_start_index, buffer_end_index - buffer_start_index + 1) {
        if search_task_is_stale(task) break;

        // Make sure the buffer contents doesn't change while we're scanning it
        lock(*buffer.content_lock);
        defer unlock(*buffer.content_lock);

        // Search in buffer
        if (buffer.deleted && !buffer.modified) || buffer.binary || buffer.internal  continue;  // do not search
        path := ifx buffer.has_file then buffer.file.full_path else "";
        if includes && !finder_path_matches_any(path, includes) continue;
        if excludes &&  finder_path_matches_any(path, excludes) continue;

        // Sort key parts
        member_order := min(buffer.file.workspace_member_index.(int) + 2, 127);
        member_part:    u64 = (cast,trunc(u64) member_order) << 56;
        buffer_id_part: u64 = (cast,trunc(u64) (buffer_start_index + it_index))  << 32;
        if buffer.modified || buffer.modified_on_disk then member_part = 0;  // make sure modified buffers are on top
        buffer_sort_key: u64 = member_part | buffer_id_part;

        if regex_search {
            find_all_using_regex(task, regex, buffer, buffer_sort_key);
        } else {
            find_all(task, buffer, buffer_sort_key);
        }

        if results.count == max_results break;
    }

    return .CONTINUE;  // we want to reuse this thread for future searches
}

parse_finder_file_filters :: (text: string) -> [] Finder_File_Filter {  /* temp */
    filters: [..] Finder_File_Filter;
    filters.allocator = temp;

    for rule : split(text, cast(u8) #char ",",, temp) {
        pattern := trim(rule);
        anchored_start := starts_with(pattern, #char "^");
        anchored_end   := ends_with(pattern, #char "$");
        if anchored_start then advance(*pattern);
        if anchored_end   then pattern.count -= 1;
        if !pattern continue;

        if !anchored_start && !anchored_end && !contains_wildcards(pattern) {
            array_add(*filters, .{ pattern = pattern, kind = .substring });
            continue;
        }

        whole_path := contains(pattern, #char "/");
        padding := ifx whole_path then "**" else "*";
        prefix := ifx anchored_start then "" else padding;
        suffix := ifx anchored_end   then "" else padding;
        if prefix || suffix then pattern = tprint("%%%", prefix, pattern, suffix);

        filter := array_add(*filters);
        filter.pattern = pattern;
        filter.kind = ifx whole_path then .full_path else .component;
    }

    return filters;
}

finder_path_matches_any :: (path: string, filters: [] Finder_File_Filter) -> bool {
    auto_release_temp();
    path_chunks: [] string;

    for filter : filters {
        if #complete filter.kind == {
            case .substring;
                if platform_path_contains(path, filter.pattern) return true;
            case .full_path;
                if path_wildcard_match(path, filter.pattern) return true;
            case .component;
                if !path_chunks then path_chunks = split(path, cast(u8) #char "/",, temp);
                for chunk : path_chunks {
                    if path_wildcard_match(chunk, filter.pattern) return true;
                }
        }
    }

    return false;
}

find_all_using_regex :: (using task: *Search_Task, regex: re.Regexp, buffer: Buffer, buffer_sort_key: u64) {
    buffer_str := to_string(buffer.bytes);

    while true {
        if buffer_str.count <= 0 break;

        auto_release_temp();  // this is very important because the regex library allocates a lot and we need to throw it away immediately

        matched, captures := re.match(buffer_str, regex,, allocator = temp);
        if !matched break;

        c := captures[0];
        offset := c.data - buffer.bytes.data;
        count  := c.count;
        if offset < 0 || offset >= buffer.bytes.count break;

        advance_amount := c.data - buffer_str.data + count;
        if advance_amount > 0 then advance(*buffer_str, advance_amount);

        if count == 0 || starts_with(buffer_str, #char "\n") then advance_to_next_line(*buffer_str);  // some matches could be of 0 length, which is valid, skip to the next line in this case, because otherwise we could have to look at every byte and that takes too long

        // Valid result, add to the list
        result := array_add(*results);
        result.buffer_id    = xx buffer.id;
        result.match_offset = xx offset;
        result.match_count  = xx count;

        offset_part: u64 = (cast,trunc(u64) offset) << 0;
        result.sort_key = buffer_sort_key | offset_part;

        if results.count == max_results break;
    }
}

find_all :: (using task: *Search_Task, buffer: Buffer, buffer_sort_key: u64) {
    buffer_str := to_string(buffer.bytes);
    offset := 0;
    end_of_starts := buffer_str.count - needle.count + 1;

    while offset < end_of_starts {
        if search_task_is_stale(task) return;

        batch_end := min(end_of_starts, offset + 64 * 1024);
        scan_str := buffer_str;
        scan_str.count = batch_end + needle.count - 1;

        while offset < batch_end {
            if case_sensitive {
                offset = inline bmh_find_index_from_left(scan_str, needle, start_index = offset, skip_table, case_sensitive = true);
            } else {
                offset = inline bmh_find_index_from_left(scan_str, needle, start_index = offset, skip_table, case_sensitive = false);
            }
            if offset < 0 {
                offset = batch_end;
                break;
            }
            if whole_word && !is_whole_word(buffer_str, offset, needle.count) { offset += needle.count; continue; }

            result := array_add(*results);
            result.buffer_id    = xx buffer.id;
            result.match_offset = xx offset;
            result.match_count  = xx needle.count;

            offset_part: u64 = (cast,trunc(u64) offset) << 0;
            result.sort_key = buffer_sort_key | offset_part;

            if results.count == max_results return;

            offset += needle.count;
        }
    }
}

reset_search_request :: (using request: *Search_Request, new_needle: string, new_include: string, new_exclude: string) {
    atomic_store(*id, atomic_load(*id) + 1);

    for completed_tasks free_task(it);
    array_reset_keeping_memory(*completed_tasks);

    if needle  then free(needle);
    if include then free(include);
    if exclude then free(exclude);
    needle  = copy_string(new_needle);
    include = copy_string(new_include);
    exclude = copy_string(new_exclude);

    skip_table = bmh_prepare_skip_table(needle, case_sensitive);
    num_tasks_left = 0;
    in_progress = false;
    preserve_result_position = false;
}

reset_results :: () {
    using finder;
    if needle then free(needle);
    needle = "";
    result_limit_reached = false;
    array_reset_keeping_memory(*results);
    scroll_y = 0;
    scroll_anim.target = 0;
    selected = 0;
    selected_by_mouse = -1;
    scroll_to_cursor = .no;
}

search_task_is_stale :: inline (task: *Search_Task) -> bool {
    return task.request_id != atomic_load(*finder.request.id);
}

free_task :: (task: *Search_Task) {
    found, index := array_find(outstanding_tasks, task);
    assert(found);
    array_unordered_remove_by_index(*outstanding_tasks, index);

    free(task.needle);
    free(task.include);
    free(task.exclude);
    array_free(task.skip_table);
    array_free(task.results);
    release_config_snapshot(task.config_snapshot);
    end_buffer_snapshot_use();
    free(task);
}

toggle_expand :: () {
    using finder;

    target_width := ifx width_percentage != WIDTH_EXPANDED then WIDTH_EXPANDED else WIDTH_NORMAL;
    start_animation(*width_anim, width_percentage, target_width);
}

#scope_export

finder: Finder;

Finder :: struct {
    initted := false;  // will be initialized when the initial workspace scan completes

    input: Text_Input;
    include: Text_Input;
    exclude: Text_Input;
    active_input: Active_Input = .input;
    Active_Input :: enum { input; include; exclude; }

    request: Search_Request;
    needle: string;  // to remember what search string the results below correspond to
    results: [..] Search_Result;
    result_limit_reached: bool;

    case_sensitive: bool;
    case_sensitive_toggled_manually: bool;
    whole_word: bool;
    regex_search: bool;
    regex_is_valid: bool;

    selected: s64;
    selected_by_mouse: s64 = -1;  // to remember which entry the left mouse button went down on. Do we need it?
    per_page := 10;
    row_height: float;
    viewport_height: float;

    scroll_y: s32;
    scroll_anim := #run Tween_Animation(s32).{ duration = 0.1, func = .lerp };
    scroll_to_cursor: Scroll_Mode = .no;

    width_percentage := WIDTH_NORMAL;  // how much of the screen the popup occupies
    width_anim := #run Tween_Animation(float).{ start = WIDTH_NORMAL, target = WIDTH_NORMAL };
    WIDTH_NORMAL   :: 0.7;
    WIDTH_EXPANDED :: 0.95;

    search_input_width  := 0.7;  // how much of the total width is allocated for the search input
    include_input_width := 0.5;  // splitter position between the filter inputs

    need_to_refresh_results: bool;  // when a buffer is modified and we have some search results, we have to search again,
                                    // otherwise the search results may point to an offset which no longer exists or is invalid
}

#scope_file

Finder_File_Filter :: struct {
    pattern: string;
    kind: enum { substring; full_path; component; }
}

Search_Result :: struct {
    // Line numbers and boundaries will be calculated at draw time only for the visible entries
    // as they require doing an additional search in buffer.
    buffer_id:    Buffer_Id;
    match_offset: s32;
    match_count:  s32;
    sort_key:     u64;
}

// When we start a new search, a new request it created, and all the results from
// any unfinished tasks from a previous search will be discarded when they arrive
Search_Request :: struct {
    id: s64 = -1;
    num_tasks_left: s32;
    completed_tasks: [..] *Search_Task;
    needle: string;
    include: string;
    exclude: string;
    skip_table: [256] s32;
    in_progress: bool;
    preserve_result_position: bool;
    case_sensitive: bool;
    whole_word: bool;
    regex_search: bool;
}

// A task received by a worker thread
Search_Task :: struct {
    request_id:  s64;
    needle: string;
    include: string;
    exclude: string;
    skip_table: [] s32;
    case_sensitive: bool;
    whole_word: bool;
    regex_search: bool;

    // Will search in these buffers
    buffer_ptrs_snapshot: [] *Buffer;
    buffer_start_index: s64;
    buffer_end_index:   s64;

    max_results: s64;
    results: [..] Search_Result;  // filled by the worker thread

    config_snapshot: *Config_Snapshot;
}

outstanding_tasks: [..] *Search_Task;

thread_group: Thread_Group;

