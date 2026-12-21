local assert = require("tests.helpers.assert")
local BufHelpers = require("agentic.utils.buf_helpers")
local spy = require("tests.helpers.spy")

describe("agentic.ui.StatusAnimation", function()
    --- @type agentic.ui.StatusAnimation
    local StatusAnimation
    --- @type integer
    local bufnr
    --- @type integer
    local winid
    --- @type agentic.ui.StatusAnimation
    local animation

    before_each(function()
        StatusAnimation = require("agentic.ui.status_animation")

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

        animation = StatusAnimation:new(bufnr)
    end)

    after_each(function()
        animation:stop()

        if winid and vim.api.nvim_win_is_valid(winid) then
            vim.api.nvim_win_close(winid, true)
        end
        if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
            vim.api.nvim_buf_delete(bufnr, { force = true })
        end
    end)

    it(
        "keeps the spinner visible when the first render pushes the tail off-screen",
        function()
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

            animation:start("thinking")

            local after = vim.api.nvim_win_call(winid, function()
                return vim.fn.winsaveview()
            end)

            assert.is_true(BufHelpers.is_window_bottom_visible(winid))
            assert.is_true(
                after.topline > before.topline or after.skipcol > before.skipcol
            )
        end
    )

    it(
        "does not auto-scroll when the user is already away from the bottom",
        function()
            vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
                "line 1",
                "line 2",
                "line 3",
                "line 4",
                "line 5",
                "line 6",
                "line 7",
                "line 8",
            })
            vim.api.nvim_win_set_cursor(winid, { 1, 0 })

            local before = vim.api.nvim_win_call(winid, function()
                return vim.fn.winsaveview()
            end)

            animation:start("thinking")

            local after = vim.api.nvim_win_call(winid, function()
                return vim.fn.winsaveview()
            end)

            assert.are.same(before, after)
        end
    )

    it("re-pins the bottom when stopping removes the spinner rows", function()
        local lines = {}
        for i = 1, 20 do
            lines[i] = "line " .. i
        end
        vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
        animation:start("thinking")
        BufHelpers.scroll_window_to_bottom(winid)

        animation:stop()

        local view = vim.api.nvim_win_call(winid, vim.fn.winsaveview)
        local rows = vim.api.nvim_win_text_height(winid, {
            start_row = view.topline - 1,
            start_vcol = view.skipcol,
        }).all
        assert.same({ rows = 5, topline = 16 }, {
            rows = rows,
            topline = view.topline,
        })
    end)

    describe("in a fast event", function()
        local Child = require("tests.helpers.child")
        local child = Child:new()

        before_each(function()
            child.setup()
        end)

        after_each(function()
            child.stop()
        end)

        it("stops without erroring and re-pins the bottom", function()
            child.lua([[
                local BufHelpers = require("agentic.utils.buf_helpers")
                local StatusAnimation = require("agentic.ui.status_animation")
                _G.test_bufnr = vim.api.nvim_create_buf(false, true)
                _G.test_winid = vim.api.nvim_open_win(_G.test_bufnr, true, {
                    relative = "editor",
                    width = 20,
                    height = 5,
                    row = 0,
                    col = 0,
                })
                local lines = {}
                for i = 1, 20 do
                    lines[i] = "line " .. i
                end
                vim.api.nvim_buf_set_lines(_G.test_bufnr, 0, -1, false, lines)
                local animation = StatusAnimation:new(_G.test_bufnr)
                animation:start("thinking")
                BufHelpers.scroll_window_to_bottom(_G.test_winid)

                -- ACP responses arrive in libuv callbacks, where most API
                -- functions are not allowed.
                _G.test_result = nil
                local timer = assert(vim.uv.new_timer())
                timer:start(0, 0, function()
                    timer:close()
                    local ok, err = pcall(function()
                        animation:stop()
                    end)
                    _G.test_result = ok and "ok" or tostring(err)
                end)
            ]])

            --- @type table|nil
            local state = nil
            for _ = 1, 100 do
                state = child.lua_get([[{
                    result = _G.test_result,
                    marks = #vim.api.nvim_buf_get_extmarks(
                        _G.test_bufnr,
                        vim.api.nvim_get_namespaces().agentic_animation,
                        0,
                        -1,
                        {}
                    ),
                    topline = vim.api.nvim_win_call(
                        _G.test_winid,
                        vim.fn.winsaveview
                    ).topline,
                }]])
                if state.result and state.marks == 0 then
                    break
                end
                vim.uv.sleep(10)
            end

            assert.same({ result = "ok", marks = 0, topline = 16 }, state)
        end)
    end)

    it("keeps a scrolled-up view when stopping", function()
        local lines = {}
        for i = 1, 20 do
            lines[i] = "line " .. i
        end
        vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
        animation:start("thinking")
        vim.api.nvim_win_call(winid, function()
            vim.fn.winrestview({ lnum = 3, topline = 1 })
        end)

        animation:stop()

        local view = vim.api.nvim_win_call(winid, vim.fn.winsaveview)
        assert.same({ lnum = 3, topline = 1 }, {
            lnum = view.lnum,
            topline = view.topline,
        })
    end)

    it("reanchors the spinner when the state is unchanged", function()
        local stop_spy = spy.on(StatusAnimation, "stop")
        local ns = vim.api.nvim_get_namespaces().agentic_animation

        vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "agent output" })

        animation:start("thinking")
        vim.api.nvim_buf_set_lines(
            bufnr,
            -1,
            -1,
            false,
            { "new streamed line" }
        )
        animation:start("thinking")

        assert.spy(stop_spy).was.called(1)
        local marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, {})
        local extmark = assert.not_nil(marks[1])
        assert.equal(vim.api.nvim_buf_line_count(bufnr) - 1, extmark[2])

        stop_spy:revert()
    end)
end)
