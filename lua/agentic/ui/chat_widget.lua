local Config = require("agentic.config")
local BufHelpers = require("agentic.utils.buf_helpers")
local DiffPreview = require("agentic.ui.diff_preview")
local Logger = require("agentic.utils.logger")
local WindowDecoration = require("agentic.ui.window_decoration")
local WidgetLayout = require("agentic.ui.widget_layout")
local ChatWidgetMaximize = require("agentic.ui.chat_widget_maximize")
local ChatWidgetGf = require("agentic.ui.chat_widget_gf")

--- @alias agentic.ui.ChatWidget.PanelNames "chat"|"todos"|"code"|"files"|"input"|"diagnostics"

--- Filetypes used by widget buffers. Used to detect cross-tabpage widget
--- buffers that don't belong to the current widget instance (since
--- `_is_widget_buffer` only knows about its own `buf_nrs`).
--- @type table<string, boolean|nil>
local AGENTIC_FILETYPES = {
    AgenticChat = true,
    AgenticInput = true,
    AgenticTodos = true,
    AgenticCode = true,
    AgenticFiles = true,
    AgenticDiagnostics = true,
}

--- Panels that are not user-attached content (excluded from "has other content" checks)
--- @type table<agentic.ui.ChatWidget.PanelNames, boolean>
local NON_CONTENT_PANELS = {
    chat = true,
    input = true,
    todos = true,
}

--- Ordered list of panels for window cycling
--- @type agentic.ui.ChatWidget.PanelNames[]
local CYCLE_ORDER = { "chat", "todos", "code", "files", "diagnostics", "input" }

--- Runtime header parts with dynamic context
--- @class agentic.ui.ChatWidget.HeaderParts
--- @field title string Main header text
--- @field context? string Dynamic info (managed internally)
--- @field suffix? string Context help text

--- @alias agentic.ui.ChatWidget.BufNrs table<agentic.ui.ChatWidget.PanelNames, integer>
--- @alias agentic.ui.ChatWidget.WinNrs table<agentic.ui.ChatWidget.PanelNames, integer|nil>

--- @alias agentic.ui.ChatWidget.Headers table<agentic.ui.ChatWidget.PanelNames, agentic.ui.ChatWidget.HeaderParts>

--- Options for controlling widget display behavior
--- @class agentic.ui.ChatWidget.AddToContextOpts
--- @field focus_prompt? boolean

--- Options for showing the widget
--- @class agentic.ui.ChatWidget.ShowOpts : agentic.ui.ChatWidget.AddToContextOpts
--- @field auto_add_to_context? boolean Automatically add current selection or file to context when opening

--- @class agentic.ui.ChatWidget.MaximizeLeafState
--- @field kind "leaf"
--- @field leaf_id integer
--- @field bufnr integer
--- @field width integer
--- @field height integer
--- @field view table<string, integer|nil>

--- @class agentic.ui.ChatWidget.MaximizeWidgetState
--- @field kind "widget"
--- @field width integer
--- @field height integer

--- @class agentic.ui.ChatWidget.MaximizeContainerState
--- @field kind "row"|"col"
--- @field width integer
--- @field height integer
--- @field children agentic.ui.ChatWidget.MaximizeNode[]

--- @alias agentic.ui.ChatWidget.MaximizeNode
--- | agentic.ui.ChatWidget.MaximizeLeafState
--- | agentic.ui.ChatWidget.MaximizeWidgetState
--- | agentic.ui.ChatWidget.MaximizeContainerState

--- @class agentic.ui.ChatWidget.MaximizeState
--- @field layout agentic.ui.ChatWidget.MaximizeNode
--- @field leaves table<integer, agentic.ui.ChatWidget.MaximizeLeafState>
--- @field focused_leaf_id integer|nil
--- @field bufhidden_overrides table<integer, string>

--- A sidebar-style chat widget with multiple windows stacked vertically
--- The main chat window is the first, and contains the width, the below ones adapt to its size
--- @class agentic.ui.ChatWidget
--- @field tab_page_id integer
--- @field buf_nrs agentic.ui.ChatWidget.BufNrs
--- @field win_nrs agentic.ui.ChatWidget.WinNrs
--- @field on_submit_input fun(prompt: string) external callback to be called when user submits the input
--- @field message_writer? agentic.ui.MessageWriter
--- @field _on_before_hide? fun()
--- @field _on_after_show? fun(chat_winid: integer|nil)
--- @field _is_hiding? boolean
--- @field _maximize_state? agentic.ui.ChatWidget.MaximizeState
--- @field _fallback_terminal_bufnr? integer
--- @field _fallback_terminal_bufhidden? string
--- @field _input_resize_augroup integer
--- @field _last_input_resize_key? string
--- @field _hide_if_primary_window_closed fun(self: agentic.ui.ChatWidget)
--- @field _schedule_hide_if_primary_window_closed fun(self: agentic.ui.ChatWidget)
--- @field _is_owner_tab fun(self: agentic.ui.ChatWidget): boolean
--- @field _is_supported_maximize_window fun(self: agentic.ui.ChatWidget, winid: integer|nil): boolean
--- @field _get_preferred_editor_focus_winid fun(self: agentic.ui.ChatWidget): integer|nil
--- @field _capture_maximize_state fun(self: agentic.ui.ChatWidget): agentic.ui.ChatWidget.MaximizeState|nil
--- @field _prepare_maximize_restore_root fun(self: agentic.ui.ChatWidget): integer|nil
--- @field _restore_maximize_state fun(self: agentic.ui.ChatWidget, keep_widget: boolean): boolean
--- @field _clear_maximize_state fun(self: agentic.ui.ChatWidget, reason: string, opts: { restore_layout?: boolean, keep_widget?: boolean }|nil): boolean
--- @field _toggle_full_width fun(self: agentic.ui.ChatWidget)
--- @field _goto_file_under_cursor fun(self: agentic.ui.ChatWidget)
--- @field current_position agentic.UserConfig.Windows.Position
local ChatWidget = {}
ChatWidget.__index = ChatWidget

--- @param tab_page_id integer
--- @param on_submit_input fun(prompt: string)
function ChatWidget:new(tab_page_id, on_submit_input)
    self = setmetatable({}, self)

    self.win_nrs = {}
    self.current_position = Config.windows.position
    self._maximize_state = nil
    self._fallback_terminal_bufnr = nil
    self._fallback_terminal_bufhidden = nil

    self.on_submit_input = on_submit_input
    self.tab_page_id = tab_page_id

    self:_initialize()
    self:_bind_events_to_change_headers()

    return self
end

function ChatWidget:is_open()
    local win_id = self.win_nrs.chat
    return (win_id and vim.api.nvim_win_is_valid(win_id)) or false
end

--- Check if the cursor is currently in one of the widget's buffers
--- @return boolean
function ChatWidget:is_cursor_in_widget()
    if not self:is_open() then
        return false
    end

    return self:_is_widget_buffer(vim.api.nvim_get_current_buf())
end

--- @param callback fun()|nil
function ChatWidget:set_on_before_hide(callback)
    self._on_before_hide = callback
end

--- @param callback fun(chat_winid: integer|nil)|nil
function ChatWidget:set_on_after_show(callback)
    self._on_after_show = callback
end

--- @param opts agentic.ui.ChatWidget.ShowOpts|agentic.ui.ChatWidget.AddToContextOpts|nil
function ChatWidget:show(opts)
    opts = opts or {}

    if not self:is_open() then
        self:_capture_fallback_terminal_buffer()
    end

    WidgetLayout.open({
        tab_page_id = self.tab_page_id,
        buf_nrs = self.buf_nrs,
        win_nrs = self.win_nrs,
        focus_prompt = opts.focus_prompt,
        position = self.current_position,
    })

    if self._on_after_show then
        self._on_after_show(self.win_nrs.chat)
    end

    local chat_winid = self.win_nrs.chat
    if self.message_writer and chat_winid then
        self.message_writer:on_window_shown(chat_winid)
    end
end

--- @param layouts agentic.UserConfig.Windows.Position[]|nil
function ChatWidget:rotate_layout(layouts)
    if not layouts or #layouts == 0 then
        layouts = { "right", "bottom", "left" }
    end

    if #layouts == 1 then
        Logger.notify(
            "Only one layout defined for rotation, it'll always show the same: "
                .. layouts[1],
            vim.log.levels.WARN,
            { title = "Agentic: rotate layout" }
        )
    end

    local current = self.current_position
    local next_layout = layouts[1]

    for i, layout in ipairs(layouts) do
        if layout == current then
            local next_index = i % #layouts + 1
            if layouts[next_index] then
                next_layout = layouts[next_index]
            end
            break
        end
    end

    self.current_position = next_layout

    local previous_mode = vim.fn.mode()
    local previous_buf = vim.api.nvim_get_current_buf()

    self:hide()
    self:show({
        focus_prompt = false,
    })

    vim.schedule(function()
        local win = vim.fn.bufwinid(previous_buf)
        if win ~= -1 then
            vim.api.nvim_set_current_win(win)
        end
        if previous_mode == "i" then
            vim.cmd("startinsert")
        end
    end)
end

--- Closes all windows but keeps buffers in memory
function ChatWidget:hide()
    if self._is_hiding then
        return
    end

    if not self:is_open() then
        self:_clear_maximize_state("hide", {
            restore_layout = false,
            keep_widget = false,
        })
        self:_clear_fallback_terminal_buffer()
        return
    end

    self._is_hiding = true

    local ok, err = xpcall(function()
        vim.cmd("stopinsert")

        if self._on_before_hide then
            self._on_before_hide()
        end

        if self._maximize_state then
            self:_clear_maximize_state("hide", {
                restore_layout = self:_is_owner_tab(),
                keep_widget = false,
            })
            return
        end

        -- Check if we're on the correct tabpage before trying to find/create fallback window
        local current_tabpage = vim.api.nvim_get_current_tabpage()
        local should_create_fallback = current_tabpage == self.tab_page_id

        if should_create_fallback then
            local fallback_winid = self:find_first_non_widget_window()

            if not fallback_winid then
                -- Fallback: create a new left window to avoid closing the last window error
                local created_winid = self:open_left_window()
                if not created_winid then
                    Logger.notify(
                        "Failed to create fallback window; cannot hide widget safely, run `:tabclose` to close the tab instead.",
                        vim.log.levels.ERROR
                    )
                    return
                end
            end
        end

        WidgetLayout.close(self.win_nrs)
    end, debug.traceback)

    self:_clear_fallback_terminal_buffer()
    self._is_hiding = false

    if not ok then
        error(err)
    end
end

--- Cleans up all buffers content without destroying them
function ChatWidget:clear()
    for name, bufnr in pairs(self.buf_nrs) do
        BufHelpers.with_modifiable(bufnr, function()
            local ok =
                pcall(vim.api.nvim_buf_set_lines, bufnr, 0, -1, false, { "" })
            if not ok then
                Logger.debug(
                    string.format(
                        "Failed to clear buffer '%s' with id: %d",
                        name,
                        bufnr
                    )
                )
            end
        end)
    end
end

--- Deletes all buffers and removes them from memory
--- This instance is no longer usable after calling this method
function ChatWidget:destroy()
    if self._maximize_state then
        self:_clear_maximize_state("destroy", {
            restore_layout = self:is_open() and self:_is_owner_tab(),
            keep_widget = false,
        })
    else
        self:hide()
    end

    self:_clear_maximize_state("destroy", {
        restore_layout = false,
        keep_widget = false,
    })

    vim.api.nvim_del_augroup_by_id(self._input_resize_augroup)

    for name, bufnr in pairs(self.buf_nrs) do
        self.buf_nrs[name] = nil
        local ok = pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
        if not ok then
            Logger.debug(
                string.format(
                    "Failed to delete buffer '%s' with id: %d",
                    name,
                    bufnr
                )
            )
        end
    end
end

function ChatWidget:_submit_input()
    vim.cmd("stopinsert")

    local lines = vim.api.nvim_buf_get_lines(self.buf_nrs.input, 0, -1, false)

    local prompt = table.concat(lines, "\n"):match("^%s*(.-)%s*$")

    -- Check if prompt is empty or contains only whitespace
    local has_prompt = prompt and prompt ~= "" and prompt:match("%S")

    if not has_prompt then
        -- Allow submit if other content (files, diagnostics, code) is attached
        local has_other_content = false
        for name, bufnr in pairs(self.buf_nrs) do
            if
                not NON_CONTENT_PANELS[name]
                and vim.api.nvim_buf_is_valid(bufnr)
            then
                local buf_lines =
                    vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
                local content = table.concat(buf_lines, "")
                if content:match("%S") then
                    has_other_content = true
                    break
                end
            end
        end

        if not has_other_content then
            return
        end

        prompt = prompt or ""
    end

    vim.api.nvim_buf_set_lines(self.buf_nrs.input, 0, -1, false, {})
    self:_resize_input_window()

    for name, bufnr in pairs(self.buf_nrs) do
        if not NON_CONTENT_PANELS[name] then
            BufHelpers.with_modifiable(bufnr, function(b)
                vim.api.nvim_buf_set_lines(b, 0, -1, false, {})
            end)
        end
    end

    --- @diagnostic disable-next-line: param-type-mismatch
    self.on_submit_input(prompt)

    for name, _ in pairs(self.buf_nrs) do
        if not NON_CONTENT_PANELS[name] then
            self:close_optional_window(name)
        end
    end
    -- Move cursor to chat buffer after submit for easy access to permission requests
    self:move_cursor_to(self.win_nrs.chat)
end

--- @param winid integer|nil
--- @param callback fun()|nil
function ChatWidget:move_cursor_to(winid, callback)
    local _ = self
    if not winid then
        return
    end

    vim.schedule(function()
        if vim.api.nvim_win_is_valid(winid) then
            local move_cursor = Config.settings.move_cursor_to_chat_on_submit --[[@as boolean]]
            if move_cursor then
                vim.api.nvim_set_current_win(winid)
            end

            -- make sure to scroll to the bottom
            -- 1. user can see the new message
            -- 2. auto-scroll will start again
            BufHelpers.scroll_window_to_bottom(winid)

            if callback then
                callback()
            end
        end
    end)
end

function ChatWidget:_hide_if_primary_window_closed()
    if not vim.api.nvim_tabpage_is_valid(self.tab_page_id) then
        return
    end

    local chat_is_open = self.win_nrs.chat ~= nil
        and vim.api.nvim_win_is_valid(self.win_nrs.chat)
    local input_is_open = self.win_nrs.input ~= nil
        and vim.api.nvim_win_is_valid(self.win_nrs.input)

    if chat_is_open and input_is_open then
        return
    end

    self:hide()
end

function ChatWidget:_schedule_hide_if_primary_window_closed()
    vim.schedule(function()
        self:_hide_if_primary_window_closed()
    end)
end

--- @param winid integer
--- @return string
local function get_input_resize_key(winid)
    local cursor = vim.api.nvim_win_get_cursor(winid)
    return table.concat({
        vim.api.nvim_buf_get_changedtick(vim.api.nvim_win_get_buf(winid)),
        cursor[1],
        cursor[2],
        vim.api.nvim_win_get_width(winid),
        vim.api.nvim_win_get_height(winid),
        vim.o.lines,
    }, ":")
end

function ChatWidget:_resize_input_window()
    local winid = self.win_nrs.input
    if not winid or not vim.api.nvim_win_is_valid(winid) then
        return
    end

    -- TextChangedI and CursorMovedI both fire on every keystroke; skip the
    -- second resize since measuring a long wrapped prompt is not free.
    if get_input_resize_key(winid) == self._last_input_resize_key then
        return
    end

    local max_height = WidgetLayout.calculate_input_max_height(3)
    WidgetLayout.resize_input(self.win_nrs, self.current_position, max_height)
    self._last_input_resize_key = get_input_resize_key(winid)
end

function ChatWidget:_initialize()
    self.buf_nrs = self:_create_buf_nrs()

    self:_bind_keymaps()
    self:_bind_input_resize_events()

    -- I only want to trigger a full close of the chat widget when closing the chat or the input buffers, the others are auxiliary
    for _, bufnr in ipairs({
        self.buf_nrs.chat,
        self.buf_nrs.input,
    }) do
        vim.api.nvim_create_autocmd("BufWinLeave", {
            buffer = bufnr,
            callback = function()
                self:_schedule_hide_if_primary_window_closed()
            end,
        })
    end
end

function ChatWidget:_bind_input_resize_events()
    local input_bufnr = self.buf_nrs.input
    self._input_resize_augroup = vim.api.nvim_create_augroup(
        "AgenticInputResize_" .. input_bufnr,
        { clear = true }
    )

    -- The cursor needs an extra row after an exactly full line in insert mode,
    -- so also resize when it moves there (e.g. <End>) or leaves insert mode.
    vim.api.nvim_create_autocmd(
        { "TextChanged", "TextChangedI", "CursorMovedI", "InsertLeave" },
        {
            group = self._input_resize_augroup,
            buffer = input_bufnr,
            callback = function()
                self:_resize_input_window()
            end,
        }
    )

    -- Width changes rewrap the prompt and Vim height changes move the height
    -- cap; winfixheight stops Neovim from adjusting the prompt on its own.
    vim.api.nvim_create_autocmd({ "WinResized", "VimResized" }, {
        group = self._input_resize_augroup,
        callback = function()
            self:_resize_input_window()
        end,
    })
end

--- Cycle through widget windows using CYCLE_ORDER
--- @param direction integer 1 for forward, -1 for backward
function ChatWidget:_cycle_windows(direction)
    local current_win = vim.api.nvim_get_current_win()
    local in_insert = vim.fn.mode():sub(1, 1) == "i"
    local len = #CYCLE_ORDER

    -- Find current position in cycle
    local current_idx = nil
    for i, panel_name in ipairs(CYCLE_ORDER) do
        local winid = self.win_nrs[panel_name]
        if winid and winid == current_win then
            current_idx = i
            break
        end
    end

    -- If not in any widget window, start from first (forward) or last (backward)
    if not current_idx then
        current_idx = direction == 1 and 0 or (len + 1)
    end

    -- Find next valid window in the given direction
    for offset = 1, len do
        local next_idx = (current_idx + direction * offset - 1) % len + 1
        local next_panel = CYCLE_ORDER[next_idx]
        --- @cast next_panel agentic.ui.ChatWidget.PanelNames
        local next_winid = self.win_nrs[next_panel]

        if next_winid and vim.api.nvim_win_is_valid(next_winid) then
            if in_insert then
                vim.cmd.stopinsert()
                vim.schedule(function()
                    if vim.api.nvim_win_is_valid(next_winid) then
                        vim.api.nvim_set_current_win(next_winid)
                    end
                end)
            else
                vim.api.nvim_set_current_win(next_winid)
            end
            return
        end
    end
end

--- Focus on the prompt (input) window
function ChatWidget:focus_prompt()
    local input_winid = self.win_nrs.input

    if not input_winid or not vim.api.nvim_win_is_valid(input_winid) then
        Logger.notify("Prompt window is not open", vim.log.levels.INFO)
        return
    end

    vim.api.nvim_set_current_win(input_winid)
end

--- Get all line numbers where user prompts start (recorded via extmarks).
--- @return integer[] positions 1-indexed line numbers
function ChatWidget:_get_prompt_positions()
    if not self.message_writer then
        return {}
    end
    return self.message_writer:get_prompt_positions()
end

--- Get all line numbers where agent messages start.
--- @return integer[] positions 1-indexed line numbers
function ChatWidget:_get_agent_message_chunk_positions()
    if not self.message_writer then
        return {}
    end
    return self.message_writer:get_agent_message_chunk_positions()
end

--- @return integer|nil
function ChatWidget:_get_chat_winid()
    local chat_winid = self.win_nrs.chat
    if chat_winid and vim.api.nvim_win_is_valid(chat_winid) then
        return chat_winid
    end

    local bufnr = self.buf_nrs.chat
    chat_winid = bufnr and vim.fn.bufwinid(bufnr) or -1
    if chat_winid == -1 then
        Logger.notify("Chat window is not open", vim.log.levels.INFO)
        return nil
    end

    return chat_winid
end

--- @param chat_winid integer
--- @param target_line integer
local function move_chat_cursor_to_line_start(chat_winid, target_line)
    vim.api.nvim_win_call(chat_winid, function()
        vim.api.nvim_win_set_cursor(chat_winid, { target_line, 0 })
        vim.cmd("normal! zvzz")
    end)
end

--- @param positions integer[]
--- @param current_line integer
--- @param direction "next"|"prev"
--- @return integer target_line
--- @return boolean did_wrap
local function get_adjacent_position(positions, current_line, direction)
    local first = positions[1]
    local last = positions[#positions]
    if not first or not last then
        return current_line, false
    end

    if direction == "next" then
        for i, pos in ipairs(positions) do
            if pos > current_line then
                return pos, false
            end
            if pos == current_line then
                local next_pos = positions[i + 1]
                if next_pos then
                    return next_pos, false
                end

                return first, #positions > 1
            end
        end

        return first, #positions > 1 and current_line > last
    end

    for i = #positions, 1, -1 do
        local pos = positions[i]
        if pos < current_line then
            return pos, false
        end
        if pos == current_line then
            local prev_pos = positions[i - 1]
            if prev_pos then
                return prev_pos, false
            end

            return last, #positions > 1
        end
    end

    return last, #positions > 1 and current_line < first
end

--- Navigate to next or previous user prompt in chat buffer
--- @param direction "next"|"prev"
function ChatWidget:_navigate_prompt(direction)
    local chat_winid = self:_get_chat_winid()
    if not chat_winid then
        return
    end

    local positions = self:_get_prompt_positions()
    if #positions == 0 then
        Logger.notify("No prompts found in chat", vim.log.levels.INFO)
        return
    end

    local cursor = vim.api.nvim_win_get_cursor(chat_winid)
    local current_line = cursor[1]
    local target_line, did_wrap =
        get_adjacent_position(positions, current_line, direction)
    move_chat_cursor_to_line_start(chat_winid, target_line)
    if did_wrap then
        local wrap_message = direction == "next" and "Wrapped to first prompt"
            or "Wrapped to last prompt"
        Logger.notify(wrap_message, vim.log.levels.WARN)
    end
end

--- Navigate to next user prompt
function ChatWidget:navigate_next_prompt()
    self:_navigate_prompt("next")
end

--- Navigate to previous user prompt
function ChatWidget:navigate_prev_prompt()
    self:_navigate_prompt("prev")
end

--- @param count integer|nil
function ChatWidget:go_to_chat_bottom(count)
    local chat_winid = self:_get_chat_winid()
    if not chat_winid then
        return
    end

    if count and count > 0 then
        vim.api.nvim_win_call(chat_winid, function()
            vim.cmd("normal! " .. count .. "G")
        end)
        return
    end

    BufHelpers.scroll_window_to_bottom(chat_winid)
end

--- Navigate to the next agent message start in the chat buffer
function ChatWidget:navigate_last_agent_message_chunk()
    local chat_winid = self:_get_chat_winid()
    if not chat_winid then
        return
    end

    local positions = self:_get_agent_message_chunk_positions()
    if #positions == 0 then
        Logger.notify("No agent messages found in chat", vim.log.levels.INFO)
        return
    end

    local cursor = vim.api.nvim_win_get_cursor(chat_winid)
    local current_line = cursor[1]
    local target_line, did_wrap =
        get_adjacent_position(positions, current_line, "next")
    move_chat_cursor_to_line_start(chat_winid, target_line)
    if did_wrap then
        Logger.notify(
            "Wrapped to first agent message chunk",
            vim.log.levels.WARN
        )
    end
end

--- Navigate to the previous agent message start in the chat buffer
function ChatWidget:navigate_prev_agent_message_chunk()
    local chat_winid = self:_get_chat_winid()
    if not chat_winid then
        return
    end

    local positions = self:_get_agent_message_chunk_positions()
    if #positions == 0 then
        Logger.notify("No agent messages found in chat", vim.log.levels.INFO)
        return
    end

    local cursor = vim.api.nvim_win_get_cursor(chat_winid)
    local current_line = cursor[1]
    local target_line, did_wrap =
        get_adjacent_position(positions, current_line, "prev")
    move_chat_cursor_to_line_start(chat_winid, target_line)
    if did_wrap then
        Logger.notify(
            "Wrapped to last agent message chunk",
            vim.log.levels.WARN
        )
    end
end

function ChatWidget:_bind_keymaps()
    BufHelpers.multi_keymap_set(
        Config.keymaps.prompt.submit,
        self.buf_nrs.input,
        function()
            self:_submit_input()
        end,
        { desc = "Agentic: Submit prompt" }
    )

    BufHelpers.multi_keymap_set(
        Config.keymaps.prompt.paste_image,
        self.buf_nrs.input,
        function()
            vim.schedule(function()
                local Clipboard = require("agentic.ui.clipboard")
                local input_bufnr = self.buf_nrs.input
                Clipboard.paste_image_async(function(path)
                    if
                        not path
                        or self.buf_nrs.input ~= input_bufnr
                        or not vim.api.nvim_buf_is_valid(input_bufnr)
                    then
                        return
                    end
                    -- The user may have switched tabs while the clipboard command runs.
                    vim.api.nvim_buf_call(input_bufnr, function()
                        vim.paste({ path }, -1)
                    end)
                end)
            end)
        end,
        { desc = "Agentic: Paste image from clipboard" }
    )

    for _, bufnr in pairs(self.buf_nrs) do
        BufHelpers.multi_keymap_set(
            Config.keymaps.widget.close,
            bufnr,
            function()
                self:hide()
            end,
            { desc = "Agentic: Close Chat widget" }
        )

        -- Tab to cycle through windows
        BufHelpers.multi_keymap_set(
            Config.keymaps.widget.cycle_windows,
            bufnr,
            function()
                self:_cycle_windows(1)
            end,
            { desc = "Agentic: Cycle through windows" }
        )

        -- Shift-Tab to cycle backwards through windows
        BufHelpers.multi_keymap_set(
            Config.keymaps.widget.cycle_windows_reverse,
            bufnr,
            function()
                self:_cycle_windows(-1)
            end,
            { desc = "Agentic: Cycle through windows (reverse)" }
        )
    end

    -- Add keybindings to chat, todos, code, and files buffers to jump back to input and start insert mode
    for panel_name, bufnr in pairs(self.buf_nrs) do
        if panel_name ~= "input" then
            for _, key in ipairs({
                "a",
                "A",
                "o",
                "O",
                "i",
                "I",
                "c",
                "C",
            }) do
                BufHelpers.keymap_set(bufnr, "n", key, function()
                    self:move_cursor_to(
                        self.win_nrs.input,
                        BufHelpers.start_insert_on_last_char
                    )
                end)
            end
        end
    end

    -- Add 'gf' keymap to every widget buffer (including input) to open the
    -- file under the cursor in the user's main editor window. Builtin `gf`
    -- fails here with E1513 since ALL widget windows have `winfixbuf` set
    -- (see widget_layout.lua) and their buffers have no real directory
    -- context.
    for _, bufnr in pairs(self.buf_nrs) do
        BufHelpers.keymap_set(bufnr, "n", "gf", function()
            self:_goto_file_under_cursor()
        end, { desc = "Agentic: Go to file under cursor" })
    end

    -- Add 'x' keymap only to chat buffer to toggle maximize
    BufHelpers.keymap_set(self.buf_nrs.chat, "n", "x", function()
        self:_toggle_full_width()
    end, { desc = "Agentic: Toggle maximize" })

    BufHelpers.keymap_set(self.buf_nrs.chat, "n", "G", function()
        self:go_to_chat_bottom(vim.v.count)
    end, { desc = "Agentic: Go to chat bottom" })

    -- Add prompt navigation keymaps to chat buffer
    BufHelpers.keymap_set(
        self.buf_nrs.chat,
        "n",
        Config.keymaps.chat_navigation.next_prompt,
        function()
            self:navigate_next_prompt()
        end,
        { desc = "Agentic: Navigate to next prompt" }
    )

    BufHelpers.keymap_set(
        self.buf_nrs.chat,
        "n",
        Config.keymaps.chat_navigation.prev_prompt,
        function()
            self:navigate_prev_prompt()
        end,
        { desc = "Agentic: Navigate to previous prompt" }
    )

    BufHelpers.keymap_set(
        self.buf_nrs.chat,
        "n",
        Config.keymaps.chat_navigation.next_agent_chunk,
        function()
            self:navigate_last_agent_message_chunk()
        end,
        { desc = "Agentic: Navigate to next agent message start" }
    )

    BufHelpers.keymap_set(
        self.buf_nrs.chat,
        "n",
        Config.keymaps.chat_navigation.prev_agent_chunk,
        function()
            self:navigate_prev_agent_message_chunk()
        end,
        { desc = "Agentic: Navigate to previous agent message start" }
    )

    DiffPreview.setup_diff_navigation_keymaps(self.buf_nrs)
end

--- @return agentic.ui.ChatWidget.BufNrs
function ChatWidget:_create_buf_nrs()
    local chat = self:_create_new_buf({
        filetype = "AgenticChat",
    })

    local todos = self:_create_new_buf({
        filetype = "AgenticTodos",
    })

    local code = self:_create_new_buf({
        filetype = "AgenticCode",
    })

    local files = self:_create_new_buf({
        filetype = "AgenticFiles",
    })

    local diagnostics = self:_create_new_buf({
        filetype = "AgenticDiagnostics",
    })

    local input = self:_create_new_buf({
        filetype = "AgenticInput",
        modifiable = true,
    })

    -- Don't call it for the chat buffer as its managed somewhere else
    pcall(vim.treesitter.start, todos, "markdown")
    pcall(vim.treesitter.start, code, "markdown")
    pcall(vim.treesitter.start, files, "markdown")
    pcall(vim.treesitter.start, diagnostics, "markdown")
    pcall(vim.treesitter.start, input, "markdown")

    --- @type agentic.ui.ChatWidget.BufNrs
    local buf_nrs = {
        chat = chat,
        todos = todos,
        code = code,
        files = files,
        diagnostics = diagnostics,
        input = input,
    }

    return buf_nrs
end

--- @param opts table<string, any>
--- @return integer bufnr
function ChatWidget:_create_new_buf(opts)
    local _ = self
    local bufnr = vim.api.nvim_create_buf(false, true)

    local config = vim.tbl_deep_extend("force", {
        swapfile = false,
        buftype = "nofile",
        bufhidden = "hide",
        buflisted = false,
        modifiable = false,
    }, opts)

    for key, value in pairs(config) do
        vim.api.nvim_set_option_value(key, value, { buf = bufnr })
    end

    -- Guard against external plugins/autocommands re-listing agentic buffers
    vim.api.nvim_create_autocmd("BufWinEnter", {
        buffer = bufnr,
        callback = function()
            vim.bo[bufnr].buflisted = false
        end,
    })

    if opts.filetype then
        local filetype = opts.filetype
        vim.api.nvim_buf_call(bufnr, function()
            vim.cmd("set filetype=" .. filetype)
        end)
    end

    return bufnr
end

--- @param keymaps  agentic.UserConfig.KeymapValue
--- @param mode string
local function find_keymap(keymaps, mode)
    if type(keymaps) == "string" then
        return keymaps
    end

    for _, keymap in ipairs(keymaps) do
        if type(keymap) == "string" and mode == "n" then
            return keymap
        elseif type(keymap) == "table" then
            if keymap.mode == mode then
                return keymap[1]
            end

            if type(keymap.mode) == "table" then
                ---@diagnostic disable-next-line: param-type-mismatch
                for _, m in ipairs(keymap.mode) do
                    if m == mode then
                        return keymap[1]
                    end
                end
            end
        end
    end
end

--- Binds events to update header hints based on the current editor mode
--- For the Chat and Input buffers only
function ChatWidget:_bind_events_to_change_headers()
    local tab_page_id = self.tab_page_id

    for _, bufnr in ipairs({ self.buf_nrs.chat, self.buf_nrs.input }) do
        vim.api.nvim_create_autocmd("ModeChanged", {
            buffer = bufnr,
            callback = function()
                vim.schedule(function()
                    -- Check if tabpage is still valid before accessing vim.t
                    -- I couldn't test it, it seems to only happen from command -> normal, not from insert -> normal
                    if not vim.api.nvim_tabpage_is_valid(tab_page_id) then
                        return
                    end

                    -- Get headers from tabpage-local storage (must reassign after modification)
                    local headers =
                        WindowDecoration.get_headers_state(tab_page_id)

                    local mode = vim.fn.mode()
                    local submit_key =
                        find_keymap(Config.keymaps.prompt.submit, mode)

                    if submit_key ~= nil then
                        headers.input.suffix =
                            string.format("%s: submit", submit_key)
                    else
                        headers.input.suffix = nil
                    end

                    -- Reassign to persist changes
                    WindowDecoration.set_headers_state(tab_page_id, headers)

                    self:render_header("input")
                end)
            end,
        })
    end
end

--- @param window_name agentic.ui.ChatWidget.PanelNames
--- @param context string|nil
function ChatWidget:render_header(window_name, context)
    local bufnr = self.buf_nrs[window_name]
    if not bufnr then
        return
    end

    WindowDecoration.render_header(bufnr, window_name, context)
end

--- @param panel_name agentic.ui.ChatWidget.PanelNames
function ChatWidget:close_optional_window(panel_name)
    WidgetLayout.close_optional_window(
        self.win_nrs,
        panel_name,
        self.current_position
    )
end

--- Filetypes that should be excluded when finding fallback windows
--- @type table<string, boolean|nil>
local EXCLUDED_FILETYPES = {
    -- File explorers
    ["neo-tree"] = true,
    ["NvimTree"] = true,
    ["oil"] = true,
    -- Neovim special buffers
    ["qf"] = true, -- Quickfix
    ["help"] = true, -- Help buffers
    ["man"] = true, -- Man pages
    ["terminal"] = true, -- Terminal buffers
    -- Plugin special windows
    ["TelescopePrompt"] = true,
    ["DiffviewFiles"] = true,
    ["DiffviewFileHistory"] = true,
    ["fugitive"] = true,
    ["gitcommit"] = true,
    ["dashboard"] = true,
    ["alpha"] = true, -- Alpha dashboard
    ["starter"] = true, -- Mini.starter
    ["notify"] = true, -- nvim-notify
    ["noice"] = true, -- Noice popup
    ["aerial"] = true, -- Aerial outline
    ["Outline"] = true, -- symbols-outline
    ["trouble"] = true, -- Trouble diagnostics
    ["spectre_panel"] = true, -- nvim-spectre
    ["lazy"] = true, -- Lazy plugin manager
    ["mason"] = true, -- Mason installer
}

--- Classifies whether `winid` is usable for displaying editor content (diff
--- previews, `gf` targets), and how desirable it is. Shared by
--- `find_first_non_widget_window` (which prefers `"preferred"` windows but
--- falls back to `"excluded"` ones) and `open_buf_in_editor_window` (which
--- validates a caller-supplied `preferred_winid` against the same rules
--- before ever calling `nvim_win_set_buf` on it, so e.g. a file-explorer or
--- terminal window that merely happens to be `winnr('#')` is never silently
--- clobbered).
--- @param winid number
--- @return "reject"|"excluded"|"preferred"
function ChatWidget:_classify_editor_window(winid)
    if not vim.api.nvim_win_is_valid(winid) then
        return "reject"
    end

    if vim.api.nvim_win_get_tabpage(winid) ~= self.tab_page_id then
        return "reject"
    end

    -- Skip floating windows (notifications, popups, etc.)
    local win_config = vim.api.nvim_win_get_config(winid)
    if win_config.relative ~= "" then
        return "reject"
    end

    local bufnr = vim.api.nvim_win_get_buf(winid)
    local ft = vim.bo[bufnr].filetype

    -- Always skip windows showing any Agentic buffer (including
    -- cross-tabpage widget buffers not in this instance's buf_nrs)
    if AGENTIC_FILETYPES[ft] == true then
        return "reject"
    end

    -- `EXCLUDED_FILETYPES["terminal"]` keys on `filetype`, but a real
    -- `:terminal` buffer has an EMPTY filetype and only `buftype ==
    -- "terminal"` -- so it never matched there, leaving real terminals
    -- (and other non-editor buftypes) willing to be silently evicted.
    -- Catch those directly by `buftype` here.
    local buftype = vim.bo[bufnr].buftype
    if
        EXCLUDED_FILETYPES[ft] == true
        or buftype == "terminal"
        or buftype == "prompt"
        or buftype == "nofile"
    then
        return "excluded"
    end

    return "preferred"
end

--- Finds the first window on the current tabpage that is NOT part of the chat widget.
--- Prefers windows with non-excluded filetypes (regular editor buffers),
--- but falls back to any non-widget, non-floating window (e.g. dashboard)
--- to avoid creating unnecessary scratch buffers.
--- @return number|nil winid The first non-widget window ID, or nil if none found
function ChatWidget:find_first_non_widget_window()
    local all_windows = vim.api.nvim_tabpage_list_wins(self.tab_page_id)

    -- Build a set of widget window IDs for fast lookup
    local widget_win_ids = {}
    for _, winid in pairs(self.win_nrs) do
        widget_win_ids[winid] = true
    end

    --- @type number|nil
    local fallback_winid = nil

    for _, winid in ipairs(all_windows) do
        if not widget_win_ids[winid] then
            local classification = self:_classify_editor_window(winid)
            if classification == "preferred" then
                return winid
            elseif classification == "excluded" and not fallback_winid then
                -- Remember as fallback (e.g. dashboard window)
                fallback_winid = winid
            end
        end
    end

    return fallback_winid
end

--- Checks if a buffer belongs to this widget
--- @param bufnr number
--- @return boolean
function ChatWidget:_is_widget_buffer(bufnr)
    for _, widget_bufnr in pairs(self.buf_nrs) do
        if widget_bufnr == bufnr then
            return true
        end
    end
    return false
end

function ChatWidget:_clear_fallback_terminal_buffer()
    local terminal_bufnr = self._fallback_terminal_bufnr
    local original_bufhidden = self._fallback_terminal_bufhidden

    self._fallback_terminal_bufnr = nil
    self._fallback_terminal_bufhidden = nil

    if
        terminal_bufnr
        and original_bufhidden
        and vim.api.nvim_buf_is_valid(terminal_bufnr)
    then
        vim.bo[terminal_bufnr].bufhidden = original_bufhidden
    end
end

--- @param bufnr integer
function ChatWidget:_set_fallback_terminal_buffer(bufnr)
    self._fallback_terminal_bufnr = bufnr

    local bufhidden = vim.bo[bufnr].bufhidden
    if bufhidden == "wipe" or bufhidden == "delete" then
        self._fallback_terminal_bufhidden = bufhidden
        vim.bo[bufnr].bufhidden = "hide"
    end
end

function ChatWidget:_capture_fallback_terminal_buffer()
    self:_clear_fallback_terminal_buffer()

    local current_bufnr = vim.api.nvim_get_current_buf()
    if
        not self:_is_widget_buffer(current_bufnr)
        and vim.bo[current_bufnr].buftype == "terminal"
    then
        self:_set_fallback_terminal_buffer(current_bufnr)
        return
    end

    local alt_bufnr = vim.fn.bufnr("#")
    if
        alt_bufnr ~= -1
        and vim.api.nvim_buf_is_valid(alt_bufnr)
        and not self:_is_widget_buffer(alt_bufnr)
        and vim.bo[alt_bufnr].buftype == "terminal"
    then
        self:_set_fallback_terminal_buffer(alt_bufnr)
    end
end

--- Opens a new window on the left side with full height
--- @param bufnr number|nil The buffer to display in the new window
--- @return number|nil winid The newly created window ID or nil on failure
function ChatWidget:open_left_window(bufnr)
    if bufnr == nil then
        local terminal_bufnr = self._fallback_terminal_bufnr
        if
            terminal_bufnr
            and vim.api.nvim_buf_is_valid(terminal_bufnr)
            and vim.api.nvim_buf_is_loaded(terminal_bufnr)
            and #vim.fn.win_findbuf(terminal_bufnr) == 0
        then
            bufnr = terminal_bufnr
        end
    end

    if bufnr == nil then
        -- Try alternate buffer first, but skip if it's a widget buffer or excluded filetype.
        -- Also skip cross-tabpage widget buffers via filetype check (since
        -- _is_widget_buffer only knows about this instance's buf_nrs).
        local alt_bufnr = vim.fn.bufnr("#")
        if
            alt_bufnr ~= -1
            and vim.api.nvim_buf_is_valid(alt_bufnr)
            and not self:_is_widget_buffer(alt_bufnr)
        then
            local ft = vim.bo[alt_bufnr].filetype
            local is_excluded_filetype = EXCLUDED_FILETYPES[ft] == true
            local is_agentic_filetype = AGENTIC_FILETYPES[ft] == true
            if not is_excluded_filetype and not is_agentic_filetype then
                bufnr = alt_bufnr
            end
        end
    end

    -- Last resort: create new scratch buffer
    if bufnr == nil then
        bufnr = vim.api.nvim_create_buf(false, true)
    end

    local ok, winid = pcall(vim.api.nvim_open_win, bufnr, true, {
        split = "left",
        win = -1,
    })

    if not ok then
        Logger.notify(
            "Failed to open window: " .. tostring(winid),
            vim.log.levels.WARN
        )
        return nil
    end

    return winid
end

--- Returns the editor window for navigation from this widget, restoring a
--- maximized layout first. Callers can retain the returned winid across an
--- asynchronous lookup without depending on the then-current window.
--- @return number|nil winid
function ChatWidget:editor_window_for_navigation()
    if self._maximize_state ~= nil then
        self:_clear_maximize_state("navigation", {
            restore_layout = true,
            keep_widget = true,
        })
    end

    --- @type number|nil
    local winid = self:_get_preferred_editor_focus_winid()
    if not winid or self:_classify_editor_window(winid) ~= "preferred" then
        winid = self:find_first_non_widget_window()
    end
    return winid or self:open_left_window()
end

--- Displays a buffer in the user's main editor window. When `preferred_winid`
--- is a still-valid, `"preferred"`-classified window (see
--- `_classify_editor_window`) it is reused first (e.g. `gf` wants the
--- specific split the user came from, not just any editor window) --
--- otherwise it is discarded so a file explorer, terminal, or other
--- special window that merely happens to be `winnr('#')` is never silently
--- clobbered. Falls back to the first non-widget window on this tabpage, or
--- a newly opened left window if none exists. Used to route content (diff
--- previews, `gf` targets) away from widget windows, which have
--- `winfixbuf` set and cannot switch buffers.
--- @param bufnr number
--- @param preferred_winid number|nil
--- @return number|nil winid
function ChatWidget:open_buf_in_editor_window(bufnr, preferred_winid)
    local winid = preferred_winid
    if
        not winid
        or not vim.api.nvim_win_is_valid(winid)
        or self:_classify_editor_window(winid) ~= "preferred"
    then
        winid = self:find_first_non_widget_window()
    end

    if not winid then
        return self:open_left_window(bufnr)
    end

    local ok, err = pcall(vim.api.nvim_win_set_buf, winid, bufnr)
    if not ok then
        Logger.notify(
            "Failed to set buffer in window: " .. tostring(err),
            vim.log.levels.WARN
        )
        return nil
    end

    return winid
end

ChatWidgetMaximize.attach(ChatWidget, {
    AGENTIC_FILETYPES = AGENTIC_FILETYPES,
    CYCLE_ORDER = CYCLE_ORDER,
})

ChatWidgetGf.attach(ChatWidget)

return ChatWidget
