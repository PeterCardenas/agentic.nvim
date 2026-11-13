--- @diagnostic disable: redundant-parameter, unnecessary-if, unresolved-require
local assert = require("tests.helpers.assert")
local Child = require("tests.helpers.child")

--- Agentic widget filetypes that should NEVER appear as editor windows
local AGENTIC_FILETYPES = {
    AgenticChat = true,
    AgenticInput = true,
    AgenticTodos = true,
    AgenticCode = true,
    AgenticFiles = true,
    AgenticDiagnostics = true,
}

describe("Maximize toggle with multiple tabpages", function()
    local child = Child:new()

    --- @param tabpage number
    --- @return string[]
    local function get_tabpage_filetypes(tabpage)
        local winids = child.api.nvim_tabpage_list_wins(tabpage)
        local filetypes = {}
        for _, winid in ipairs(winids) do
            local bufnr = child.api.nvim_win_get_buf(winid)
            local ft =
                child.lua_get(string.format([[vim.bo[%d].filetype]], bufnr))
            table.insert(filetypes, ft)
        end
        table.sort(filetypes)
        return filetypes
    end

    --- @param tabpage number
    --- @return table|nil
    local function snapshot_editor_layout(tabpage)
        return child.lua(string.format(
            [[
            local tab_id = %d
            local session = require("agentic.session_registry").sessions[tab_id]
            local widget_bufs = {}
            if session and session.widget then
                for _, bufnr in pairs(session.widget.buf_nrs) do
                    widget_bufs[bufnr] = true
                end
            end

            local agentic_fts = {
                AgenticChat = true,
                AgenticInput = true,
                AgenticTodos = true,
                AgenticCode = true,
                AgenticFiles = true,
                AgenticDiagnostics = true,
            }

            local function convert(node)
                local kind = node[1]
                if kind == "leaf" then
                    local winid = node[2]
                    local bufnr = vim.api.nvim_win_get_buf(winid)
                    local filetype = vim.bo[bufnr].filetype
                    if widget_bufs[bufnr] or agentic_fts[filetype] then
                        return nil
                    end

                    return {
                        kind = "leaf",
                        bufnr = bufnr,
                        name = vim.api.nvim_buf_get_name(bufnr),
                        filetype = filetype,
                    }
                end

                local children = {}
                for _, child in ipairs(node[2]) do
                    local converted = convert(child)
                    if converted then
                        table.insert(children, converted)
                    end
                end

                if #children == 0 then
                    return nil
                end

                if #children == 1 then
                    return children[1]
                end

                return {
                    kind = kind,
                    children = children,
                }
            end

            local tabnr = vim.api.nvim_tabpage_get_number(tab_id)
            return convert(vim.fn.winlayout(tabnr))
        ]],
            tabpage
        ))
    end

    --- @param tabpage number
    --- @return integer
    local function count_editor_windows(tabpage)
        return child.lua(string.format(
            [[
            local tab_id = %d
            local session = require("agentic.session_registry").sessions[tab_id]
            local widget_bufs = {}
            if session and session.widget then
                for _, bufnr in pairs(session.widget.buf_nrs) do
                    widget_bufs[bufnr] = true
                end
            end

            local count = 0
            for _, winid in ipairs(vim.api.nvim_tabpage_list_wins(tab_id)) do
                local bufnr = vim.api.nvim_win_get_buf(winid)
                local filetype = vim.bo[bufnr].filetype
                if not widget_bufs[bufnr] and not (%s)[filetype] then
                    count = count + 1
                end
            end
            return count
        ]],
            tabpage,
            [[{
                AgenticChat = true,
                AgenticInput = true,
                AgenticTodos = true,
                AgenticCode = true,
                AgenticFiles = true,
                AgenticDiagnostics = true,
            }]]
        ))
    end

    --- @param tabpage number
    --- @param msg string|nil
    local function assert_no_agentic_in_editor_windows(tabpage, msg)
        local winids = child.api.nvim_tabpage_list_wins(tabpage)
        for _, winid in ipairs(winids) do
            local bufnr = child.api.nvim_win_get_buf(winid)
            local ft =
                child.lua_get(string.format([[vim.bo[%d].filetype]], bufnr))
            if AGENTIC_FILETYPES[ft] then
                error(
                    string.format(
                        "%s: found Agentic filetype '%s' in window %d (buf %d) on tabpage %s",
                        msg or "Agentic buffer leaked into editor window",
                        ft,
                        winid,
                        bufnr,
                        tostring(tabpage)
                    )
                )
            end
        end
    end

    --- @param tabpage number
    --- @return table
    local function snapshot_tab_state(tabpage)
        return child.lua(string.format(
            [[
            local tab_id = %d
            local session = require("agentic.session_registry").sessions[tab_id]
            return {
                winlayout = vim.fn.winlayout(vim.api.nvim_tabpage_get_number(tab_id)),
                is_maximized = session ~= nil
                    and session.widget._maximize_state ~= nil
                    or false,
            }
        ]],
            tabpage
        ))
    end

    --- @param tabpage number
    --- @return { columns: integer, lines: integer, leaves: table<integer, { width: integer, height: integer }> }
    local function snapshot_maximize_leaf_sizes(tabpage)
        return child.lua(string.format(
            [[
            local session = require("agentic.session_registry").sessions[%d]
            local maximize_state = session and session.widget._maximize_state or nil
            local leaves = {}
            if maximize_state then
                for _, leaf in pairs(maximize_state.leaves) do
                    leaves[leaf.bufnr] = {
                        width = leaf.width,
                        height = leaf.height,
                    }
                end
            end

            return {
                columns = vim.o.columns,
                lines = vim.o.lines,
                leaves = leaves,
            }
        ]],
            tabpage
        ))
    end

    --- @param tabpage number
    --- @return { columns: integer, lines: integer, windows: table<integer, { width: integer, height: integer, filetype: string }> }
    local function snapshot_editor_window_sizes(tabpage)
        return child.lua(string.format(
            [[
            local session = require("agentic.session_registry").sessions[%d]
            local widget_bufs = {}
            if session and session.widget then
                for _, bufnr in pairs(session.widget.buf_nrs) do
                    widget_bufs[bufnr] = true
                end
            end

            local agentic_fts = {
                AgenticChat = true,
                AgenticInput = true,
                AgenticTodos = true,
                AgenticCode = true,
                AgenticFiles = true,
                AgenticDiagnostics = true,
            }

            local windows = {}
            for _, winid in ipairs(vim.api.nvim_tabpage_list_wins(%d)) do
                local bufnr = vim.api.nvim_win_get_buf(winid)
                local filetype = vim.bo[bufnr].filetype
                if not widget_bufs[bufnr] and not agentic_fts[filetype] then
                    windows[bufnr] = {
                        width = vim.api.nvim_win_get_width(winid),
                        height = vim.api.nvim_win_get_height(winid),
                        filetype = filetype,
                    }
                end
            end

            return {
                columns = vim.o.columns,
                lines = vim.o.lines,
                windows = windows,
            }
        ]],
            tabpage,
            tabpage
        ))
    end

    local function toggle_widget()
        child.lua([[ require("agentic").toggle() ]])
        child.flush()
    end

    --- @param tabpage number
    local function toggle_maximize(tabpage)
        child.lua(string.format(
            [[
            local session = require("agentic.session_registry").sessions[%d]
            session.widget:_toggle_full_width()
        ]],
            tabpage
        ))
        child.flush()
    end

    --- @param tabpage number
    local function switch_to_tab(tabpage)
        child.lua(
            string.format([[ vim.api.nvim_set_current_tabpage(%d) ]], tabpage)
        )
        child.flush()
    end

    --- @return { left: integer, top: integer, bottom: integer }
    local function create_mixed_editor_layout()
        return child.lua([[
            local suffix = tostring(vim.uv.hrtime())
            local function make_buffer(name, lines, bufhidden)
                local bufnr = vim.api.nvim_create_buf(true, false)
                vim.api.nvim_buf_set_name(bufnr, name)
                vim.bo[bufnr].bufhidden = bufhidden or "hide"
                vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
                return bufnr
            end

            local left = make_buffer("/tmp/agentic-max-left-" .. suffix .. ".lua", {
                "left-1",
                "left-2",
            })
            vim.api.nvim_win_set_buf(0, left)
            vim.api.nvim_win_set_cursor(0, { 2, 0 })

            vim.cmd("vsplit")
            local top = make_buffer("/tmp/agentic-max-top-" .. suffix .. ".lua", {
                "top-1",
                "top-2",
                "top-3",
            })
            vim.api.nvim_win_set_buf(0, top)
            vim.api.nvim_win_set_cursor(0, { 3, 0 })

            vim.cmd("split")
            local bottom = make_buffer("/tmp/agentic-max-bottom-" .. suffix .. ".lua", {
                "bottom-1",
                "bottom-2",
                "bottom-3",
                "bottom-4",
            })
            vim.api.nvim_win_set_buf(0, bottom)
            vim.api.nvim_win_set_cursor(0, { 2, 0 })

            return {
                left = left,
                top = top,
                bottom = bottom,
            }
        ]])
    end

    --- @return { wipe: integer, delete: integer }
    local function create_bufhidden_editor_layout()
        return child.lua([[
            local function make_buffer(name, bufhidden)
                local bufnr = vim.api.nvim_create_buf(true, false)
                vim.api.nvim_buf_set_name(bufnr, name)
                vim.bo[bufnr].bufhidden = bufhidden
                vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
                    name,
                    "content",
                })
                return bufnr
            end

            local wipe_buf = make_buffer("/tmp/agentic-wipe.lua", "wipe")
            vim.api.nvim_win_set_buf(0, wipe_buf)

            vim.cmd("vsplit")
            local delete_buf = make_buffer("/tmp/agentic-delete.lua", "delete")
            vim.api.nvim_win_set_buf(0, delete_buf)
            vim.api.nvim_win_set_cursor(0, { 2, 0 })

            return {
                wipe = wipe_buf,
                delete = delete_buf,
            }
        ]])
    end

    before_each(function()
        child.setup()
    end)

    after_each(function()
        child.stop()
    end)

    it("off-tab direct maximize and unmaximize calls are no-ops", function()
        create_mixed_editor_layout()
        toggle_widget()

        local tab1_id = child.api.nvim_get_current_tabpage()
        local before = snapshot_tab_state(tab1_id)

        child.cmd("tabnew")
        local tab2_id = child.api.nvim_get_current_tabpage()

        toggle_maximize(tab1_id)

        local after_off_tab_maximize = snapshot_tab_state(tab1_id)
        assert.same(before, after_off_tab_maximize)
        assert.equal(tab2_id, child.api.nvim_get_current_tabpage())

        switch_to_tab(tab1_id)
        toggle_maximize(tab1_id)
        local maximized = snapshot_tab_state(tab1_id)
        assert.is_true(maximized.is_maximized)

        switch_to_tab(tab2_id)
        toggle_maximize(tab1_id)

        local after_off_tab_restore = snapshot_tab_state(tab1_id)
        assert.same(maximized, after_off_tab_restore)
        assert.equal(tab2_id, child.api.nvim_get_current_tabpage())
    end)

    it(
        "round-trips a mixed split tree with the same buffers and focus",
        function()
            local layout = create_mixed_editor_layout()
            toggle_widget()

            local tab_id = child.api.nvim_get_current_tabpage()
            local before = snapshot_editor_layout(tab_id)

            toggle_maximize(tab_id)
            toggle_maximize(tab_id)

            local after = snapshot_editor_layout(tab_id)
            assert.same(before, after)

            local current = child.lua([[
            return {
                bufnr = vim.api.nvim_get_current_buf(),
                cursor = vim.api.nvim_win_get_cursor(0),
            }
        ]])
            assert.equal(layout.bottom, current.bufnr)
            assert.equal(2, current.cursor[1])
        end
    )

    it(
        "restores editor split widths proportionally after terminal resize",
        function()
            local layout = create_mixed_editor_layout()
            toggle_widget()

            local tab_id = child.api.nvim_get_current_tabpage()
            toggle_maximize(tab_id)

            local captured = snapshot_maximize_leaf_sizes(tab_id)
            local before_left = captured.leaves[layout.left]
            local before_top = captured.leaves[layout.top]
            local before_bottom = captured.leaves[layout.bottom]

            assert.truthy(before_left)
            assert.truthy(before_top)
            assert.truthy(before_bottom)

            child.lua([[
                vim.o.columns = vim.o.columns + 60
                vim.o.lines = vim.o.lines + 20
            ]])
            child.flush()

            toggle_maximize(tab_id)

            local restored = snapshot_editor_window_sizes(tab_id)
            local left = restored.windows[layout.left]
            local top = restored.windows[layout.top]
            local bottom = restored.windows[layout.bottom]

            assert.truthy(left)
            assert.truthy(top)
            assert.truthy(bottom)
            assert.is_true(restored.columns > captured.columns)
            assert.is_true(left.width > before_left.width)
            assert.is_true(top.width > before_top.width)
            assert.is_true(bottom.width > before_bottom.width)
        end
    )

    it(
        "restores the editor layout even with window-local options set",
        function()
            local layout = create_mixed_editor_layout()
            local statuscolumn = "%=%l%s"

            child.lua(string.format(
                [[
            local winid = vim.fn.bufwinid(%d)
            vim.api.nvim_set_option_value("statuscolumn", %q, { win = winid })
            vim.api.nvim_set_option_value("signcolumn", "yes:2", { win = winid })
            vim.api.nvim_set_option_value("number", true, { win = winid })
            vim.api.nvim_set_option_value("relativenumber", true, { win = winid })
            vim.api.nvim_set_option_value("foldcolumn", "2", { win = winid })
        ]],
                layout.bottom,
                statuscolumn
            ))
            child.flush()

            toggle_widget()

            local tab_id = child.api.nvim_get_current_tabpage()
            local before = snapshot_editor_layout(tab_id)
            local before_count = count_editor_windows(tab_id)

            toggle_maximize(tab_id)
            toggle_maximize(tab_id)

            assert.same(before, snapshot_editor_layout(tab_id))
            assert.equal(before_count, count_editor_windows(tab_id))
        end
    )

    it(
        "restores a dashboard leaf as a normal editor window before opening a file",
        function()
            local statuscolumn = "%=%l%s"
            local dashboard_bufnr = child.lua(string.format(
                [[
            vim.o.statuscolumn = %q
            vim.o.number = true
            local dashboard = vim.api.nvim_create_buf(true, false)
            vim.api.nvim_buf_set_name(
                dashboard,
                "/tmp/agentic-dashboard-" .. tostring(vim.uv.hrtime())
            )
            vim.api.nvim_buf_set_lines(dashboard, 0, -1, false, { "dashboard" })
            vim.bo[dashboard].filetype = "dashboard"
            vim.api.nvim_win_set_buf(0, dashboard)
            return dashboard
        ]],
                statuscolumn
            ))
            child.flush()

            toggle_widget()
            child.lua(string.format(
                [[
            local winid = vim.fn.bufwinid(%d)
            vim.api.nvim_set_current_win(winid)
        ]],
                dashboard_bufnr
            ))
            child.flush()

            local tab_id = child.api.nvim_get_current_tabpage()
            toggle_maximize(tab_id)
            toggle_maximize(tab_id)

            local restored = child.lua(string.format(
                [[
            local winid = vim.fn.bufwinid(%d)
            if winid == -1 then
                error("dashboard buffer not visible after restore")
            end

            vim.api.nvim_set_current_win(winid)
            local before = {
                style = vim.api.nvim_win_get_config(0).style,
                statuscolumn = vim.api.nvim_get_option_value(
                    "statuscolumn",
                    { win = 0 }
                ),
            }

            local path = "/tmp/agentic-dashboard-open-" .. tostring(vim.uv.hrtime()) .. ".lua"
            vim.cmd("edit " .. vim.fn.fnameescape(path))

            return {
                before_style = before.style,
                before_statuscolumn = before.statuscolumn,
                after_style = vim.api.nvim_win_get_config(0).style,
                after_statuscolumn = vim.api.nvim_get_option_value(
                    "statuscolumn",
                    { win = 0 }
                ),
            }
        ]],
                dashboard_bufnr
            ))

            assert.equal("", restored.before_style)
            assert.equal(statuscolumn, restored.before_statuscolumn)
            assert.equal("", restored.after_style)
            assert.equal(statuscolumn, restored.after_statuscolumn)
        end
    )

    it(
        "hide while maximized restores the editor layout and repeated cycles do not duplicate windows",
        function()
            create_mixed_editor_layout()
            toggle_widget()

            local tab_id = child.api.nvim_get_current_tabpage()
            local before = snapshot_editor_layout(tab_id)
            local before_count = count_editor_windows(tab_id)

            toggle_maximize(tab_id)
            toggle_widget()

            assert.same(before, snapshot_editor_layout(tab_id))
            assert.equal(before_count, count_editor_windows(tab_id))
            assert_no_agentic_in_editor_windows(tab_id, "After maximize + hide")

            toggle_widget()
            toggle_maximize(tab_id)
            toggle_widget()

            assert.same(before, snapshot_editor_layout(tab_id))
            assert.equal(before_count, count_editor_windows(tab_id))
            assert_no_agentic_in_editor_windows(
                tab_id,
                "After maximize + hide + show + maximize + hide"
            )
        end
    )

    it(
        "round-trips a wipe-on-close terminal window through maximize",
        function()
            child.lua(
                [[vim.cmd("terminal sh -c 'sleep 0.5; printf preserved; sleep 10'")]]
            )
            local terminal_bufnr = child.api.nvim_get_current_buf()
            assert.is_true(
                child:wait_for_buffer_text(terminal_bufnr, "preserved", 5000)
            )
            local result = child.lua(string.format(
                [[
            local terminal_bufnr = %d
            local terminal_job_id = vim.b[terminal_bufnr].terminal_job_id
            vim.bo[terminal_bufnr].filetype = "terminal"
            vim.bo[terminal_bufnr].bufhidden = "wipe"

            require("agentic").toggle({ auto_add_to_context = false, focus_prompt = false })
            local tab_id = vim.api.nvim_get_current_tabpage()
            local session = require("agentic.session_registry").sessions[tab_id]

            session.widget:_toggle_full_width()
            local maximized = session.widget._maximize_state ~= nil
            local valid_while_maximized = vim.api.nvim_buf_is_valid(terminal_bufnr)
            local visible_while_maximized = #vim.fn.win_findbuf(terminal_bufnr)

            session.widget:_toggle_full_width()
            local restored_win_count = #vim.fn.win_findbuf(terminal_bufnr)
            local current_bufnr = vim.api.nvim_get_current_buf()
            local lines = table.concat(vim.api.nvim_buf_get_lines(terminal_bufnr, 0, -1, false), "\n")

            require("agentic").toggle({ auto_add_to_context = false, focus_prompt = false })
            local final_win_count = #vim.fn.win_findbuf(terminal_bufnr)
            local final_bufhidden = vim.bo[terminal_bufnr].bufhidden

            if terminal_job_id then
                vim.fn.jobstop(terminal_job_id)
            end

            return {
                maximized = maximized,
                valid_while_maximized = valid_while_maximized,
                visible_while_maximized = visible_while_maximized,
                restored_win_count = restored_win_count,
                final_win_count = final_win_count,
                final_bufhidden = final_bufhidden,
                terminal_bufnr = terminal_bufnr,
                current_bufnr = current_bufnr,
                lines = lines,
            }
        ]],
                terminal_bufnr
            ))

            assert.is_true(result.maximized)
            assert.is_true(result.valid_while_maximized)
            assert.equal(0, result.visible_while_maximized)
            assert.equal(1, result.restored_win_count)
            assert.equal(1, result.final_win_count)
            assert.equal("wipe", result.final_bufhidden)
            assert.equal(result.terminal_bufnr, result.current_bufnr)
            assert.is_true(result.lines:find("preserved", 1, true) ~= nil)
        end
    )

    it(
        "restores bufhidden=wipe and bufhidden=delete after maximize + hide",
        function()
            local buffers = create_bufhidden_editor_layout()
            toggle_widget()

            local tab_id = child.api.nvim_get_current_tabpage()
            local before = snapshot_editor_layout(tab_id)

            toggle_maximize(tab_id)
            toggle_widget()

            local state = child.lua(
                string.format(
                    [[
            return {
                wipe_valid = vim.api.nvim_buf_is_valid(%d),
                delete_valid = vim.api.nvim_buf_is_valid(%d),
                wipe_bufhidden = vim.bo[%d].bufhidden,
                delete_bufhidden = vim.bo[%d].bufhidden,
            }
        ]],
                    buffers.wipe,
                    buffers.delete,
                    buffers.wipe,
                    buffers.delete
                )
            )

            assert.same(before, snapshot_editor_layout(tab_id))
            assert.is_true(state.wipe_valid)
            assert.is_true(state.delete_valid)
            assert.equal("wipe", state.wipe_bufhidden)
            assert.equal("delete", state.delete_bufhidden)
        end
    )

    it(
        "new_session preserves maximize state and restores bufhidden overrides",
        function()
            local buffers = create_bufhidden_editor_layout()
            toggle_widget()

            local tab_id = child.api.nvim_get_current_tabpage()
            local before = snapshot_editor_layout(tab_id)

            toggle_maximize(tab_id)

            local is_blank_reusable = child.lua(string.format(
                [[
                local registry = require("agentic.session_registry")
                local session = registry.sessions[%d]
                -- Deterministic blank-session fixture; no ACP turn is sent.
                session.session_id = "fixture-blank-session"
                session._is_creating_session = false
                session.chat_history.has_user_message = false
                return session:get_new_session_reuse_reason(
                    registry.get_provider_for_tab_page(%d)
                ) == "blank"
            ]],
                tab_id,
                tab_id
            ))
            assert.is_true(is_blank_reusable)

            local reused_session = child.lua(string.format(
                [[
                local registry = require("agentic.session_registry")
                local original_session = registry.sessions[%d]
                require("agentic").new_session()
                return registry.sessions[%d] == original_session
            ]],
                tab_id,
                tab_id
            ))
            child.flush()

            local state = child.lua(
                string.format(
                    [[
            local session = require("agentic.session_registry").sessions[%d]
            return {
                is_maximized = session.widget._maximize_state ~= nil,
                wipe_valid = vim.api.nvim_buf_is_valid(%d),
                delete_valid = vim.api.nvim_buf_is_valid(%d),
                wipe_bufhidden = vim.bo[%d].bufhidden,
                delete_bufhidden = vim.bo[%d].bufhidden,
            }
        ]],
                    tab_id,
                    buffers.wipe,
                    buffers.delete,
                    buffers.wipe,
                    buffers.delete
                )
            )

            assert.is_true(reused_session)
            assert.is_true(state.is_maximized)
            assert.is_true(state.wipe_valid)
            assert.is_true(state.delete_valid)
            assert.equal("hide", state.wipe_bufhidden)
            assert.equal("hide", state.delete_bufhidden)

            toggle_maximize(tab_id)
            assert.is_false(snapshot_tab_state(tab_id).is_maximized)
            assert.same(before, snapshot_editor_layout(tab_id))
            assert.equal(
                "wipe",
                child.lua_get(
                    string.format("vim.bo[%d].bufhidden", buffers.wipe)
                )
            )
            assert.equal(
                "delete",
                child.lua_get(
                    string.format("vim.bo[%d].bufhidden", buffers.delete)
                )
            )
        end
    )

    it(
        "reuses a maximized creating session across repeated new-session resets",
        function()
            create_mixed_editor_layout()
            toggle_widget()
            local tab_id = child.api.nvim_get_current_tabpage()
            local before = snapshot_editor_layout(tab_id)
            toggle_maximize(tab_id)

            local result = child.lua(string.format(
                [[
                local registry = require("agentic.session_registry")
                local original_session = registry.sessions[%d]
                -- Deterministic pending-session fixture; no ACP turn is sent.
                original_session._is_creating_session = true
                require("agentic").new_session()
                require("agentic").new_session()
                local session = registry.sessions[%d]
                return {
                    same_session = session == original_session,
                    maximized = session.widget._maximize_state ~= nil,
                }
            ]],
                tab_id,
                tab_id
            ))
            child.flush()
            assert.is_true(result.same_session)
            assert.is_true(result.maximized)

            toggle_maximize(tab_id)
            assert.same(before, snapshot_editor_layout(tab_id))
            assert.equal(2, child.lua_get("vim.api.nvim_win_get_cursor(0)[1]"))
        end
    )

    it(
        "replaces a used maximized session and keeps the replacement maximized",
        function()
            create_mixed_editor_layout()
            toggle_widget()
            local tab_id = child.api.nvim_get_current_tabpage()
            local before = snapshot_editor_layout(tab_id)
            toggle_maximize(tab_id)

            local result = child.lua(string.format(
                [[
                local registry = require("agentic.session_registry")
                local original_session = registry.sessions[%d]
                -- Deterministic used-session fixture; no ACP turn is sent.
                original_session.session_id = "fixture-used-session"
                original_session._is_creating_session = false
                original_session.chat_history.has_user_message = true
                require("agentic").new_session()
                local session = registry.sessions[%d]
                return {
                    replaced = session ~= original_session,
                    maximized = session.widget._maximize_state ~= nil,
                }
            ]],
                tab_id,
                tab_id
            ))
            child.flush()
            assert.is_true(result.replaced)
            assert.is_true(result.maximized)

            toggle_maximize(tab_id)
            assert.same(before, snapshot_editor_layout(tab_id))
            assert.equal(2, child.lua_get("vim.api.nvim_win_get_cursor(0)[1]"))
        end
    )

    it("leaves an unmaximized replacement unmaximized", function()
        toggle_widget()
        local tab_id = child.api.nvim_get_current_tabpage()
        child.lua(string.format(
            [[
            local session = require("agentic.session_registry").sessions[%d]
            session.session_id = "fixture-used-session"
            session._is_creating_session = false
            session.chat_history.has_user_message = true
        ]],
            tab_id
        ))

        child.lua([[ require("agentic").new_session() ]])
        child.flush()
        assert.is_false(snapshot_tab_state(tab_id).is_maximized)
    end)

    it(
        "creates a session when new_session is called with no session",
        function()
            local tab_id = child.api.nvim_get_current_tabpage()
            child.lua([[ require("agentic").new_session() ]])
            child.flush()
            assert.is_true(
                child.lua(
                    string.format(
                        "return require('agentic.session_registry').sessions[%d] ~= nil",
                        tab_id
                    )
                )
            )
        end
    )

    it(
        "destroy_session clears maximize state and restores bufhidden overrides",
        function()
            local buffers = create_bufhidden_editor_layout()
            toggle_widget()

            local tab_id = child.api.nvim_get_current_tabpage()
            local before = snapshot_editor_layout(tab_id)

            toggle_maximize(tab_id)

            child.lua(
                string.format(
                    [[ require("agentic.session_registry").destroy_session(%d) ]],
                    tab_id
                )
            )
            child.flush()

            local state = child.lua(
                string.format(
                    [[
            return {
                session_exists = require("agentic.session_registry").sessions[%d] ~= nil,
                wipe_valid = vim.api.nvim_buf_is_valid(%d),
                delete_valid = vim.api.nvim_buf_is_valid(%d),
                wipe_bufhidden = vim.bo[%d].bufhidden,
                delete_bufhidden = vim.bo[%d].bufhidden,
            }
        ]],
                    tab_id,
                    buffers.wipe,
                    buffers.delete,
                    buffers.wipe,
                    buffers.delete
                )
            )

            assert.same(before, snapshot_editor_layout(tab_id))
            assert.is_false(state.session_exists)
            assert.is_true(state.wipe_valid)
            assert.is_true(state.delete_valid)
            assert.equal("wipe", state.wipe_bufhidden)
            assert.equal("delete", state.delete_bufhidden)
            assert_no_agentic_in_editor_windows(
                tab_id,
                "After destroy_session on a maximized widget"
            )
        end
    )

    it(
        "never restores another tab's Agentic buffers into editor windows",
        function()
            create_mixed_editor_layout()
            toggle_widget()

            local tab1_id = child.api.nvim_get_current_tabpage()
            toggle_maximize(tab1_id)

            child.cmd("tabnew")
            create_mixed_editor_layout()
            toggle_widget()
            local tab2_id = child.api.nvim_get_current_tabpage()

            local tab2_filetypes = get_tabpage_filetypes(tab2_id)
            assert.is_true(#tab2_filetypes >= 2)

            switch_to_tab(tab1_id)
            toggle_widget()

            assert_no_agentic_in_editor_windows(
                tab1_id,
                "Tab1 after hiding a maximized widget while Tab2 also has Agentic open"
            )
        end
    )

    it(
        "new_session on a maximized tab leaves the other tab untouched",
        function()
            create_mixed_editor_layout()
            toggle_widget()
            local first_tab = child.api.nvim_get_current_tabpage()
            local first_layout = snapshot_editor_layout(first_tab)
            toggle_maximize(first_tab)

            child.cmd("tabnew")
            create_mixed_editor_layout()
            toggle_widget()
            local second_tab = child.api.nvim_get_current_tabpage()
            local second_layout = snapshot_editor_layout(second_tab)
            local result = child.lua(
                string.format(
                    [[
                local registry = require("agentic.session_registry")
                local second_session = registry.sessions[%d]
                vim.api.nvim_set_current_tabpage(%d)
                require("agentic").new_session()
                vim.api.nvim_set_current_tabpage(%d)
                return {
                    same_second_session = registry.sessions[%d] == second_session,
                    first_maximized = registry.sessions[%d].widget._maximize_state ~= nil,
                    second_maximized = registry.sessions[%d].widget._maximize_state ~= nil,
                }
            ]],
                    second_tab,
                    first_tab,
                    second_tab,
                    second_tab,
                    first_tab,
                    second_tab
                )
            )
            child.flush()

            assert.is_true(result.same_second_session)
            assert.is_true(result.first_maximized)
            assert.is_false(result.second_maximized)
            assert.same(second_layout, snapshot_editor_layout(second_tab))

            switch_to_tab(first_tab)
            toggle_maximize(first_tab)
            assert.same(first_layout, snapshot_editor_layout(first_tab))
        end
    )

    it("aborts maximize cleanly when a quickfix window is open", function()
        create_mixed_editor_layout()
        child.lua([[
            vim.fn.setqflist({
                {
                    bufnr = vim.api.nvim_get_current_buf(),
                    lnum = 1,
                    col = 1,
                    text = "quickfix entry",
                },
            })
            vim.cmd("copen")
        ]])
        child.flush()

        toggle_widget()

        local tab_id = child.api.nvim_get_current_tabpage()
        local before = snapshot_tab_state(tab_id)

        toggle_maximize(tab_id)

        local after = snapshot_tab_state(tab_id)
        assert.same(before, after)
        assert.is_false(after.is_maximized)

        local filetypes = get_tabpage_filetypes(tab_id)
        assert.is_true(vim.tbl_contains(filetypes, "qf"))
        assert.is_true(vim.tbl_contains(filetypes, "AgenticChat"))
    end)
end)
