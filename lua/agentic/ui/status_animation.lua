--- StatusAnimation module for displaying animated spinners in windows
---
--- This module provides utilities to render animated state indicators (spinners)
--- in buffers using extmarks and timers.
---
--- ## Usage
--- ```lua
--- local StatusAnimation = require("agentic.ui.status_animation")
--- local animator = StatusAnimation:new(bufnr)
--- animator:start("generating")
--- -- later...
--- animator:stop()
--- ```
---

local Config = require("agentic.config")
local BufHelpers = require("agentic.utils.buf_helpers")
local Theme = require("agentic.theme")

local NS_ANIMATION = vim.api.nvim_create_namespace("agentic_animation")

--- Whether auto-scroll left the window at the end: the cursor sits on the
--- last line and every row below it is visible.
--- @param winid integer
--- @return boolean
local function is_pinned_to_bottom(winid)
    if not vim.api.nvim_win_is_valid(winid) then
        return false
    end

    local bufnr = vim.api.nvim_win_get_buf(winid)
    return vim.api.nvim_win_get_cursor(winid)[1]
            == vim.api.nvim_buf_line_count(bufnr)
        and BufHelpers.is_window_bottom_visible(winid)
end

--- @param bufnr integer
--- @param extmark_id integer
local function remove_spinner(bufnr, extmark_id)
    if not vim.api.nvim_buf_is_valid(bufnr) then
        return
    end

    local winid = math.floor(vim.fn.bufwinid(bufnr))
    local was_pinned = winid ~= -1 and is_pinned_to_bottom(winid)

    vim.api.nvim_buf_del_extmark(bufnr, NS_ANIMATION, extmark_id)

    -- Removing the spinner rows would leave them blank below the end.
    if was_pinned then
        BufHelpers.scroll_window_to_bottom(winid)
    end
end

--- @type table<agentic.Theme.SpinnerState, number>
local TIMING = {
    generating = 200,
    thinking = 600,
    searching = 600,
    busy = 100,
}

--- @class agentic.ui.StatusAnimation
--- @field _bufnr integer Buffer number where animation is rendered
--- @field _state? agentic.Theme.SpinnerState Current animation state
--- @field _next_frame_handle? uv.uv_timer_t One-shot deferred function handle from vim.defer_fn
--- @field _spinner_idx number Current spinner frame index
--- @field _extmark_id? integer Current extmark ID
local StatusAnimation = {}
StatusAnimation.__index = StatusAnimation

--- @param bufnr number
--- @return agentic.ui.StatusAnimation
function StatusAnimation:new(bufnr)
    local _ = self
    local instance = setmetatable({
        _bufnr = bufnr,
        _state = nil,
        _next_frame_handle = nil,
        _spinner_idx = 1,
        _extmark_id = nil,
    }, StatusAnimation)

    return instance
end

--- Start the animation with the given state
--- Always stops and restarts to avoid overlapping with new content
--- @param state agentic.Theme.SpinnerState
function StatusAnimation:start(state)
    if self._state == state and self._next_frame_handle ~= nil then
        self:_reanchor_current_frame()
        return
    end

    self:stop()

    self._state = state
    self._spinner_idx = 1
    self:_render_frame()
end

function StatusAnimation:stop()
    self._state = nil

    if self._next_frame_handle then
        pcall(function()
            self._next_frame_handle:stop()
        end)
        pcall(function()
            self._next_frame_handle:close()
        end)
        self._next_frame_handle = nil
    end

    local extmark_id = self._extmark_id
    if extmark_id then
        -- ACP responses can stop the animation from a libuv callback, where
        -- these API calls are not allowed.
        if vim.in_fast_event() then
            vim.schedule(function()
                remove_spinner(self._bufnr, extmark_id)
            end)
        else
            remove_spinner(self._bufnr, extmark_id)
        end
    end

    self._extmark_id = nil
end

--- @return string[]
function StatusAnimation:_get_spinner_chars()
    return Config.spinner_chars[self._state] or Config.spinner_chars.generating
end

--- @param spinner_chars string[]
--- @return string
function StatusAnimation:_get_current_spinner_char(spinner_chars)
    local current_idx = self._spinner_idx - 1
    if current_idx < 1 then
        current_idx = #spinner_chars
    end

    local char = spinner_chars[current_idx] or spinner_chars[1] or ""
    return char
end

--- @param display_text string
function StatusAnimation:_update_extmark(display_text)
    if not self._state or not vim.api.nvim_buf_is_valid(self._bufnr) then
        return
    end

    local hl_group = Theme.get_spinner_hl_group(self._state)
    local lines = vim.api.nvim_buf_get_lines(self._bufnr, 0, -1, false)
    local line_num = math.max(0, #lines - 1)

    local virt_text = { { display_text, hl_group } }

    local winid = math.floor(vim.fn.bufwinid(self._bufnr))
    local was_bottom_visible = false
    if winid ~= -1 and vim.api.nvim_win_is_valid(winid) then
        was_bottom_visible = BufHelpers.is_window_bottom_visible(winid)
        local win_width = vim.api.nvim_win_get_width(winid)
        local text_width = vim.fn.strdisplaywidth(display_text)
        if win_width > text_width then
            local padding = math.floor((win_width - text_width) / 2)
            table.insert(virt_text, 1, { string.rep(" ", padding), "Normal" })
        end
    end

    local virt_lines = {
        { { "" } }, -- Empty line above
        virt_text, -- Animation in middle
        { { "" } }, -- Empty line below
    }

    self._extmark_id =
        vim.api.nvim_buf_set_extmark(self._bufnr, NS_ANIMATION, line_num, 0, {
            id = self._extmark_id, -- Reuse existing extmark ID to update in-place
            virt_lines = virt_lines,
            virt_lines_above = false,
        })

    if
        winid ~= -1
        and vim.api.nvim_win_is_valid(winid)
        and was_bottom_visible
        and not BufHelpers.is_window_bottom_visible(winid)
    then
        BufHelpers.scroll_window_to_bottom(winid)
    end
end

function StatusAnimation:_reanchor_current_frame()
    if not self._state then
        return
    end

    local spinner_chars = self:_get_spinner_chars()
    local char = self:_get_current_spinner_char(spinner_chars)
    self:_update_extmark(string.format(" %s %s ", char, self._state))
end

function StatusAnimation:_render_frame()
    if not self._state or not vim.api.nvim_buf_is_valid(self._bufnr) then
        -- return early to stop the animation in case state was cleared, or buffer is invalid
        -- this avoids an infinite loop of deferred calls without a state and it actually renders nil in the UI
        return
    end

    local spinner_chars = self:_get_spinner_chars()

    local char = spinner_chars[self._spinner_idx] or spinner_chars[1]

    self._spinner_idx = (self._spinner_idx % #spinner_chars) + 1

    local delay = TIMING[self._state] or TIMING.generating
    self:_update_extmark(string.format(" %s %s ", char, self._state))

    self._next_frame_handle = vim.defer_fn(function()
        self:_render_frame()
    end, delay)
end

return StatusAnimation
