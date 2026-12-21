local assert = require("tests.helpers.assert")
local spy = require("tests.helpers.spy")

describe("BufHelpers", function()
    --- @type agentic.utils.BufHelpers
    local BufHelpers

    before_each(function()
        BufHelpers = require("agentic.utils.buf_helpers")
    end)

    describe("with_modifiable", function()
        it("should allow writing to non-modifiable buffer", function()
            local bufnr = vim.api.nvim_create_buf(false, true)

            vim.bo[bufnr].modifiable = false

            local ok, err = pcall(function()
                vim.api.nvim_buf_set_lines(
                    bufnr,
                    0,
                    -1,
                    false,
                    { "should fail" }
                )
            end)
            assert.is_false(ok)
            assert.is_not_nil(err)

            BufHelpers.with_modifiable(bufnr, function(buf)
                vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "hello world" })
            end)

            local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
            assert.are.equal(1, #lines)
            assert.are.equal("hello world", lines[1])

            vim.api.nvim_buf_delete(bufnr, { force = true })
        end)

        it("should handle nested with_modifiable calls", function()
            local bufnr = vim.api.nvim_create_buf(false, true)

            vim.bo[bufnr].modifiable = false

            BufHelpers.with_modifiable(bufnr, function(buf)
                vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "first line" })

                BufHelpers.with_modifiable(buf, function(inner_buf)
                    vim.api.nvim_buf_set_lines(
                        inner_buf,
                        -1,
                        -1,
                        false,
                        { "second line" }
                    )
                end)

                vim.api.nvim_buf_set_lines(buf, -1, -1, false, { "third line" })
            end)

            local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
            assert.are.equal(3, #lines)
            assert.are.equal("first line", lines[1])
            assert.are.equal("second line", lines[2])
            assert.are.equal("third line", lines[3])

            vim.api.nvim_buf_delete(bufnr, { force = true })
        end)
    end)

    describe("execute_on_buffer", function()
        it("should return nil for invalid buffer number", function()
            local result = BufHelpers.execute_on_buffer(9999, function(_buf)
                return "should not execute"
            end)

            assert.is_nil(result)
        end)

        it(
            "should execute callback with buffer number and return value",
            function()
                local bufnr = vim.api.nvim_create_buf(false, true)
                local expected_return = { value = 42, text = "test" }
                local callback_spy = spy.new(function(_buf)
                    return expected_return
                end)

                ---@diagnostic disable-next-line: param-type-mismatch spy won't match the expected type
                local result = BufHelpers.execute_on_buffer(bufnr, callback_spy)

                assert.spy(callback_spy).was.called(1)
                assert.spy(callback_spy).was.called_with(bufnr)
                assert.are.same(expected_return, result)

                vim.api.nvim_buf_delete(bufnr, { force = true })
            end
        )
    end)

    describe("is_buffer_empty", function()
        it("should return true for buffer with single empty line", function()
            local bufnr = vim.api.nvim_create_buf(false, true)
            vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {})

            assert.is_true(BufHelpers.is_buffer_empty(bufnr))
            vim.api.nvim_buf_delete(bufnr, { force = true })
        end)

        it("should return true for single line with only whitespace", function()
            local bufnr = vim.api.nvim_create_buf(false, true)
            vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "  \t  " })

            assert.is_true(BufHelpers.is_buffer_empty(bufnr))
            vim.api.nvim_buf_delete(bufnr, { force = true })
        end)

        it("should return true for multiple lines all whitespace", function()
            local bufnr = vim.api.nvim_create_buf(false, true)
            vim.api.nvim_buf_set_lines(
                bufnr,
                0,
                -1,
                false,
                { "   ", "\t", "", "  \t  " }
            )

            assert.is_true(BufHelpers.is_buffer_empty(bufnr))
            vim.api.nvim_buf_delete(bufnr, { force = true })
        end)

        it("should return false for buffer with text", function()
            local bufnr = vim.api.nvim_create_buf(false, true)
            vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "hello" })

            assert.is_false(BufHelpers.is_buffer_empty(bufnr))
            vim.api.nvim_buf_delete(bufnr, { force = true })
        end)

        it("should return false for multiple lines with text", function()
            local bufnr = vim.api.nvim_create_buf(false, true)
            vim.api.nvim_buf_set_lines(
                bufnr,
                0,
                -1,
                false,
                { "   ", "", "text", "  " }
            )

            assert.is_false(BufHelpers.is_buffer_empty(bufnr))
            vim.api.nvim_buf_delete(bufnr, { force = true })
        end)
    end)

    describe("window bottom helpers", function()
        --- @type integer
        local bufnr
        --- @type integer
        local winid

        before_each(function()
            bufnr = vim.api.nvim_create_buf(false, true)
            winid = vim.api.nvim_open_win(bufnr, true, {
                relative = "editor",
                width = 20,
                height = 5,
                row = 0,
                col = 0,
            })

            vim.wo[winid].wrap = true
            vim.wo[winid].smoothscroll = true
            vim.wo[winid].linebreak = false
            vim.wo[winid].breakindent = false
        end)

        after_each(function()
            if winid and vim.api.nvim_win_is_valid(winid) then
                vim.api.nvim_win_close(winid, true)
            end
            if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
                vim.api.nvim_buf_delete(bufnr, { force = true })
            end
        end)

        it("detects when the wrapped bottom is off-screen", function()
            vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
                "header 1",
                "header 2",
                "header 3",
                "header 4",
                string.rep("x", 110),
            })

            assert.is_false(BufHelpers.is_window_bottom_visible(winid))
        end)

        it(
            "scroll_window_to_bottom keeps oversized wrapped lines on the bottom row",
            function()
                vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
                    "header 1",
                    "header 2",
                    "header 3",
                    "header 4",
                    string.rep("x", 110),
                })

                BufHelpers.scroll_window_to_bottom(winid)

                local view = vim.api.nvim_win_call(winid, function()
                    return vim.fn.winsaveview()
                end)
                local winline = vim.api.nvim_win_call(winid, function()
                    return vim.fn.winline()
                end)

                assert.is_true(BufHelpers.is_window_bottom_visible(winid))
                assert.equal(vim.api.nvim_win_get_height(winid), winline)
                assert.is_true(view.skipcol > 0)
            end
        )

        it(
            "detects when virtual lines below the bottom are off-screen",
            function()
                local ns =
                    vim.api.nvim_create_namespace("agentic_test_bottom_tail")

                vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
                    "header 1",
                    "header 2",
                    "header 3",
                    "header 4",
                    "agent: " .. string.rep("x", 20),
                })
                BufHelpers.scroll_window_to_bottom(winid)

                vim.api.nvim_buf_set_extmark(bufnr, ns, 4, 0, {
                    virt_lines = {
                        { { "" } },
                        { { " spinner ", "Comment" } },
                        { { "" } },
                    },
                    virt_lines_above = false,
                })

                assert.is_false(BufHelpers.is_window_bottom_visible(winid))
            end
        )

        it(
            "scroll_window_to_bottom keeps virtual footer lines visible",
            function()
                local ns =
                    vim.api.nvim_create_namespace("agentic_test_bottom_tail")

                vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
                    "header 1",
                    "header 2",
                    "header 3",
                    "header 4",
                    "agent: " .. string.rep("x", 20),
                })
                BufHelpers.scroll_window_to_bottom(winid)

                local before = vim.api.nvim_win_call(winid, function()
                    return vim.fn.winsaveview()
                end)

                vim.api.nvim_buf_set_extmark(bufnr, ns, 4, 0, {
                    virt_lines = {
                        { { "" } },
                        { { " spinner ", "Comment" } },
                        { { "" } },
                    },
                    virt_lines_above = false,
                })

                BufHelpers.scroll_window_to_bottom(winid)

                local after = vim.api.nvim_win_call(winid, function()
                    return vim.fn.winsaveview()
                end)

                assert.is_true(BufHelpers.is_window_bottom_visible(winid))
                assert.is_true(
                    after.topline > before.topline
                        or after.skipcol > before.skipcol
                )
            end
        )

        it("does not count the winbar row as visible text", function()
            vim.api.nvim_win_set_config(winid, { height = 6 })
            vim.wo[winid].winbar = "header"
            vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
                "line 1",
                "line 2",
                "line 3",
                "line 4",
                "line 5",
                "line 6",
            })
            vim.api.nvim_win_call(winid, function()
                vim.fn.winrestview({ lnum = 1, topline = 1 })
            end)

            assert.is_false(BufHelpers.is_window_bottom_visible(winid))
        end)

        it(
            "scroll_window_to_bottom keeps virtual footer lines visible under a winbar",
            function()
                local ns =
                    vim.api.nvim_create_namespace("agentic_test_bottom_tail")
                vim.api.nvim_win_set_config(winid, { height = 6 })
                vim.wo[winid].winbar = "header"

                local lines = {}
                for i = 1, 20 do
                    lines[i] = "line " .. i
                end
                vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
                vim.api.nvim_buf_set_extmark(bufnr, ns, 19, 0, {
                    virt_lines = {
                        { { "" } },
                        { { " spinner ", "Comment" } },
                        { { "" } },
                    },
                    virt_lines_above = false,
                })

                BufHelpers.scroll_window_to_bottom(winid)

                local view = vim.api.nvim_win_call(winid, vim.fn.winsaveview)
                local rows = vim.api.nvim_win_text_height(winid, {
                    start_row = view.topline - 1,
                    start_vcol = view.skipcol,
                }).all
                -- 5 text rows below the winbar: line 19, line 20, 3 virt lines
                assert.same({ topline = 19, rows = 5 }, {
                    topline = view.topline,
                    rows = rows,
                })
                assert.is_true(BufHelpers.is_window_bottom_visible(winid))
            end
        )

        it(
            "scroll_window_to_bottom fills the window with a partial line under smoothscroll",
            function()
                local lines = {}
                for i = 1, 10 do
                    -- 3 screen rows each in a 20 column window
                    lines[i] = string.format("%02d%s", i, string.rep("x", 48))
                end
                vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)

                BufHelpers.scroll_window_to_bottom(winid)

                local view = vim.api.nvim_win_call(winid, vim.fn.winsaveview)
                local rows = vim.api.nvim_win_text_height(winid, {
                    start_row = view.topline - 1,
                    start_vcol = view.skipcol,
                }).all
                assert.same({ topline = 9, skipcol = 20, rows = 5 }, {
                    topline = view.topline,
                    skipcol = view.skipcol,
                    rows = rows,
                })
                assert.is_true(BufHelpers.is_window_bottom_visible(winid))
            end
        )

        it(
            "scroll_window_to_bottom keeps whole lines without smoothscroll",
            function()
                vim.wo[winid].smoothscroll = false
                local lines = {}
                for i = 1, 10 do
                    lines[i] = string.format("%02d%s", i, string.rep("x", 48))
                end
                vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)

                BufHelpers.scroll_window_to_bottom(winid)

                local view = vim.api.nvim_win_call(winid, vim.fn.winsaveview)
                assert.same({ topline = 10, skipcol = 0 }, {
                    topline = view.topline,
                    skipcol = view.skipcol,
                })
            end
        )
    end)
end)
