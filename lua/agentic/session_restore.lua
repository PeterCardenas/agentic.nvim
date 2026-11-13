local ACPPayloads = require("agentic.acp.acp_payloads")
local ChatHistory = require("agentic.ui.chat_history")
local Logger = require("agentic.utils.logger")
local SessionRegistry = require("agentic.session_registry")

--- @class agentic.SessionRestore
local SessionRestore = {}

--- Lazily load fzf-lua module
--- @return table|nil fzf_lua module or nil if not available
local function load_fzf_lua()
    local ok, fzf = pcall(require, "fzf-lua")
    if not ok then
        return nil
    end
    --- @diagnostic disable-next-line: return-type-mismatch
    return fzf
end

--- Load selected session, cancel current, and restore in continue mode
--- @param session_id string
--- @param tab_page_id integer
--- @param sessions_folder string
local function do_restore(session_id, tab_page_id, sessions_folder)
    if not vim.api.nvim_tabpage_is_valid(tab_page_id) then
        return
    end
    local tab_state = vim.t[tab_page_id]
    tab_state.agentic_restore_generation = (
        tab_state.agentic_restore_generation or 0
    ) + 1
    local restore_generation = tab_state.agentic_restore_generation

    ChatHistory.load(session_id, function(history, err)
        if
            not vim.api.nvim_tabpage_is_valid(tab_page_id)
            or vim.t[tab_page_id].agentic_restore_generation
                ~= restore_generation
        then
            return
        end
        if err or not history then
            Logger.notify(
                "Failed to load session: " .. (err or "unknown error"),
                vim.log.levels.WARN
            )
            return
        end

        SessionRegistry.get_session_for_tab_page(tab_page_id, function(session)
            if
                not vim.api.nvim_tabpage_is_valid(tab_page_id)
                or vim.t[tab_page_id].agentic_restore_generation
                    ~= restore_generation
            then
                return
            end
            -- Always cancel current session
            if session.session_id then
                session.agent:cancel_session(session.session_id)
            end
            session.widget:clear()
            --- @diagnostic disable-next-line: unnecessary-if
            if session.message_writer then
                session.message_writer:clear_navigation_positions()
            end

            session:restore_from_history(history, { replace_session = true })

            session.widget:show()
        end)
    end, sessions_folder)
end

--- @param parsed table|nil
--- @param fallback_title string
--- @return string[] lines
--- @return string preview_title
local function build_preview_lines(parsed, fallback_title)
    --- @param output string[]
    --- @param text string|nil
    local function append_text_lines(output, text)
        local chunks = vim.split(text or "", "\n", { plain = true })
        for _, chunk in ipairs(chunks) do
            table.insert(output, chunk)
        end
    end

    local lines = {
        "# Session Preview",
        "",
    }
    if not parsed then
        table.insert(lines, "_Unable to load session preview_")
        return lines, fallback_title
    end

    local title = (parsed.title or ""):gsub("\n", " ")
    if title == "" then
        title = fallback_title
    end
    table.insert(lines, "## " .. title)
    table.insert(lines, "")

    for _, msg in ipairs(parsed.messages or {}) do
        if msg.type == "user" then
            local timestamp_str = msg.timestamp
                    and os.date("%Y-%m-%d %H:%M:%S", msg.timestamp)
                or os.date("%Y-%m-%d %H:%M:%S")
            table.insert(
                lines,
                string.format("##  User - %s", timestamp_str)
            )
            table.insert(lines, "")
            append_text_lines(lines, msg.text)
            table.insert(lines, "")
            table.insert(
                lines,
                "### 󱚠 Agent - " .. (msg.provider_name or "Unknown")
            )
            table.insert(lines, "")
        elseif msg.type == "agent" then
            append_text_lines(lines, msg.text)
            table.insert(lines, "")
        elseif msg.type == "turn_end" then
            append_text_lines(
                lines,
                ChatHistory.format_turn_end(msg.timestamp, msg.duration)
            )
            table.insert(lines, "")
        end
    end

    --- @diagnostic disable-next-line: return-type-mismatch
    return lines, title
end

--- @param fixed_session_id string|nil
--- @param sessions_folder string
--- @return table
local function create_session_previewer(fixed_session_id, sessions_folder)
    --- @diagnostic disable-next-line: unresolved-require
    local builtin = require("fzf-lua.previewer.builtin")
    --- @class agentic.SessionRestorePreviewer: fzf-lua.previewer.Builtin, {}
    --- @field super fzf-lua.previewer.Builtin
    --- @field win? { update_preview_title?: fun(self: fzf-lua.Win, title: string) }
    --- @type agentic.SessionRestorePreviewer
    local previewer = builtin.base:extend()

    --- @param buf integer
    --- @param lines string[]
    local function set_preview_lines(buf, lines)
        vim.bo[buf].modifiable = true
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
        vim.bo[buf].modifiable = false
    end

    local function preview_target_is_valid(instance, buf)
        if not vim.api.nvim_buf_is_valid(buf) then
            return false
        end

        local preview_tabpage = instance._preview_tabpage
        if
            preview_tabpage
            and not vim.api.nvim_tabpage_is_valid(preview_tabpage)
        then
            return false
        end

        local win = instance.win
        local winid = instance._preview_winid or (win and (win.winid or win.id))
        if winid and not vim.api.nvim_win_is_valid(winid) then
            return false
        end

        local tabpage = win and (win.tabpage or win.tab_page_id)
        if tabpage and not vim.api.nvim_tabpage_is_valid(tabpage) then
            return false
        end

        return true
    end

    function previewer:new(o, opts, fzf_win)
        self.super.new(self, o, opts, fzf_win)
        setmetatable(self, previewer)
        return self
    end

    function previewer:populate_preview_buf(entry_str)
        local session_id = fixed_session_id
        if not session_id then
            session_id = entry_str:match("^([^\t]+)")
        end

        local buf = self:get_tmp_buffer()
        vim.bo[buf].filetype = "markdown"
        self._preview_tabpage = vim.api.nvim_get_current_tabpage()
        self._preview_generation = (self._preview_generation or 0) + 1
        local preview_generation = self._preview_generation

        if not session_id or session_id == "" then
            set_preview_lines(buf, {
                "# Session Preview",
                "",
                "_Unable to determine session id_",
            })
            self:set_preview_buf(buf)
            if self.win and self.win.update_preview_title then
                self.win:update_preview_title("Session preview")
            end
            return
        end

        --- @cast session_id string
        set_preview_lines(buf, {
            "# Session Preview",
            "",
            "_Loading session preview..._",
        })
        self:set_preview_buf(buf)
        ChatHistory.load(session_id, function(parsed)
            if
                preview_generation ~= self._preview_generation
                or not preview_target_is_valid(self, buf)
            then
                return
            end
            local lines, title =
                build_preview_lines(parsed, "Session " .. session_id)
            set_preview_lines(buf, lines)
            if self.win and self.win.update_preview_title then
                self.win:update_preview_title(title)
            end
        end, sessions_folder)
    end

    return previewer
end

--- Show session picker using fzf-lua (with fallback to vim.ui.select)
--- @param build_items fun(repository_scope: boolean, callback: fun(items: table[])) Function that builds current session items
--- @param on_choice fun(choice: table|nil) Callback when user selects an item
--- @param on_delete fun(choice: table)|nil Callback when user requests deletion
--- @param initial_items table[]|nil Items already loaded for the first render
--- @param sessions_folder string Folder containing the sessions
local function show_fzf_picker(
    build_items,
    on_choice,
    on_delete,
    initial_items,
    sessions_folder
)
    local fzf = load_fzf_lua()
    local first_items = initial_items
    local has_used_initial_items = false

    if not fzf then
        -- Fallback picker starts with the same repository scope and can switch.
        local function select_scope(repository_scope)
            build_items(repository_scope, function(items)
                vim.ui.select(items, {
                    prompt = repository_scope
                            and "Select session to restore (entire repository):"
                        or "Select session to restore (current directory):",
                    format_item = function(item)
                        return item.display
                    end,
                }, function(choice)
                    if choice then
                        on_choice(choice)
                    elseif repository_scope then
                        vim.ui.select(
                            { "Current directory", "Entire repository" },
                            { prompt = "Select session scope:" },
                            function(scope)
                                if scope then
                                    select_scope(scope == "Entire repository")
                                end
                            end
                        )
                    end
                end)
            end)
        end
        select_scope(true)
        return
    end

    -- Shared state: rebuilt each time the content function runs (initial + reload)
    local current_items_by_session_id = {}
    local contents_generation = 0
    local repository_scope = true

    --- @param fzf_cb fun(entry: string|nil)
    local function contents(fzf_cb)
        if first_items and not has_used_initial_items then
            has_used_initial_items = true
            current_items_by_session_id = {}
            for _, item in ipairs(first_items) do
                current_items_by_session_id[item.session_id] = item
                fzf_cb(string.format("%s\t%s", item.session_id, item.display))
            end
            fzf_cb() -- EOF
            return
        end

        contents_generation = contents_generation + 1
        local generation = contents_generation
        build_items(repository_scope, function(current_items)
            if generation ~= contents_generation then
                return
            end
            current_items_by_session_id = {}
            for _, item in ipairs(current_items) do
                current_items_by_session_id[item.session_id] = item
                fzf_cb(string.format("%s\t%s", item.session_id, item.display))
            end
            fzf_cb() -- EOF
        end)
    end

    --- @param selected string[]|nil
    --- @return table|nil
    local function get_selected(selected)
        if not selected or #selected == 0 then
            return nil
        end

        local first_selected = selected[1]
        if not first_selected then
            return nil
        end

        local session_id = first_selected:match("^([^\t]+)\t")
        if not session_id then
            return nil
        end

        local item = current_items_by_session_id[session_id]
        if not item then
            return nil
        end

        return item
    end

    local actions = {
        ["ctrl-g"] = {
            fn = function()
                repository_scope = not repository_scope
            end,
            reload = true,
        },
        ["default"] = function(selected)
            local item = get_selected(selected)
            if item then
                on_choice(item)
                return
            end
            on_choice(nil)
        end,
    }

    local fzf_opts = {
        ["--delimiter"] = "\t",
        ["--with-nth"] = "2..",
    }

    if on_delete then
        actions["ctrl-x"] = {
            fn = function(selected)
                local item = get_selected(selected)
                if item then
                    on_delete(item)
                end
            end,
            reload = true,
        }
    end

    local header_lines = {
        "Scope: entire repository (Ctrl-G: toggle current directory)",
        "enter: continue selected session",
    }

    if on_delete then
        table.insert(header_lines, "ctrl-x: delete session")
    end

    fzf_opts["--header"] = table.concat(header_lines, "\n")

    fzf.fzf_exec(contents, {
        prompt = "[entire repository] Select session to restore> ",
        winopts = {
            height = 0.85,
            width = 0.9,
            row = 0.5,
            col = 0.5,
        },
        previewer = function()
            return create_session_previewer(nil, sessions_folder)
        end,
        fzf_opts = fzf_opts,
        actions = actions,
    })
end

--- Build session items from disk.
--- @param sessions_folder string
--- @return table[] items
local function build_session_items(
    sessions_folder,
    current_cwd,
    repository_scope
)
    local items = {}
    ChatHistory.list_sessions(function(sessions)
        for _, s in ipairs(sessions) do
            local session_cwd = s.starting_cwd
                    and vim.fn.fnamemodify(s.starting_cwd, ":p")
                or nil
            session_cwd = session_cwd and session_cwd:gsub("/$", "") or nil
            local picker_cwd = current_cwd:gsub("/$", "")
            if repository_scope or session_cwd == picker_cwd then
                local date = os.date("%Y-%m-%d %H:%M", s.updated_at or 0)
                local title = (s.title or "(no title)"):gsub("\n", " ")

                table.insert(items, {
                    display = string.format("%s - %s", date, title),
                    session_id = s.session_id,
                })
            end
        end
    end, sessions_folder)
    return items
end

--- Show session picker and restore selected session
--- @param tab_page_id integer
function SessionRestore.show_picker(tab_page_id)
    if not vim.api.nvim_tabpage_is_valid(tab_page_id) then
        return
    end
    local sessions_folder = ChatHistory.get_sessions_folder(tab_page_id)
    local current_cwd =
        vim.fn.fnamemodify(ChatHistory.get_tab_cwd(tab_page_id), ":p")
    local initial_items =
        build_session_items(sessions_folder, current_cwd, true)

    show_fzf_picker(function(repository_scope, callback)
        callback(
            build_session_items(sessions_folder, current_cwd, repository_scope)
        )
    end, function(choice)
        if not choice then
            return
        end

        do_restore(choice.session_id, tab_page_id, sessions_folder)
    end, function(choice)
        ChatHistory.delete_session(choice.session_id, function(err)
            if err then
                Logger.notify(
                    "Failed to delete session: " .. err,
                    vim.log.levels.WARN
                )
                return
            end
            Logger.notify("Session deleted", vim.log.levels.INFO)
        end, sessions_folder)
    end, initial_items, sessions_folder)
end

--- Replay stored messages to the UI
--- @param writer agentic.ui.MessageWriter
--- @param messages agentic.ui.ChatHistory.Message[]
function SessionRestore.replay_messages(writer, messages)
    local bufnr = writer.bufnr
    local treesitter_was_active = false
    if vim.api.nvim_buf_is_valid(bufnr) then
        local ok, parser = pcall(vim.treesitter.get_parser, bufnr)
        treesitter_was_active = ok and parser ~= nil
    end

    if treesitter_was_active then
        pcall(vim.treesitter.stop, bufnr)
    end

    writer:suspend_fold_sync()

    for _, msg in ipairs(messages) do
        if msg.type == "user" then
            -- Format user message for display with original timestamp
            local timestamp_str = msg.timestamp
                    and os.date("%Y-%m-%d %H:%M:%S", msg.timestamp)
                or os.date("%Y-%m-%d %H:%M:%S")
            local message_lines = {
                string.format("##  User - %s", timestamp_str),
                "",
                msg.text,
                "\n\n### 󱚠 Agent - "
                    .. (msg.provider_name or "Unknown provider"),
            }
            local user_message =
                ACPPayloads.generate_user_message(message_lines)
            writer:record_prompt_position()
            writer:write_message(user_message)
        elseif msg.type == "agent" then
            --- @diagnostic disable-next-line: param-type-mismatch
            local agent_message = ACPPayloads.generate_agent_message(msg.text)
            writer:write_message(agent_message)
        elseif msg.type == "thought" then
            --- @type agentic.acp.AgentThoughtChunk
            local thought_chunk = {
                sessionUpdate = "agent_thought_chunk",
                content = { type = "text", text = msg.text },
            }
            writer:write_message_chunk(thought_chunk)
        elseif msg.type == "tool_call" then
            local tool_call_id = msg.tool_call_id or ""
            local kind = msg.kind or "execute"

            --- @type agentic.ui.MessageWriter.ToolCallBlock
            local tool_block = {
                tool_call_id = tool_call_id,
                kind = kind,
                argument = msg.argument or "",
                status = msg.status,
                body = msg.body,
                diff = msg.diff,
            }
            writer:write_tool_call_block(tool_block)
        elseif msg.type == "turn_end" then
            --- @cast msg agentic.ui.ChatHistory.TurnEndMessage
            writer:write_message(
                ACPPayloads.generate_agent_message(
                    ChatHistory.format_turn_end(msg.timestamp, msg.duration)
                )
            )
        end
    end

    writer:resume_fold_sync()

    if treesitter_was_active and vim.api.nvim_buf_is_valid(bufnr) then
        pcall(vim.treesitter.start, bufnr)
    end
end

--- Replay stored messages to the UI from a JSONL replay source.
--- @param writer agentic.ui.MessageWriter
--- @param source agentic.ui.ChatHistory.ReplaySource|agentic.ui.ChatHistory.Message[]
function SessionRestore.replay_messages_from_source(writer, source)
    local messages, err = ChatHistory.collect_messages(source)
    if not messages then
        Logger.notify(
            "Failed to replay chat history: " .. (err or "unknown error"),
            vim.log.levels.ERROR
        )
        return false, err
    end
    SessionRestore.replay_messages(writer, messages)
    return true, nil
end

return SessionRestore
