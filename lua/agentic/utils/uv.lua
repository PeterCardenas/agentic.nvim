--- The only module allowed to pass callbacks to libuv.
---
--- Neovim runs libuv callbacks as "fast events", where most of its API raises
--- E5560 (|lua-loop-callbacks|). These wrappers move each callback to the main
--- loop, so callers never have to. `make astgrep` rejects raw callbacks
--- anywhere else.

local uv = vim.uv or vim.loop

--- @class agentic.utils.Uv
local Uv = {}

--- @param command string
--- @param options table
--- @param on_exit fun(code: integer, signal: integer)
--- @return uv.uv_process_t|nil handle
--- @return integer|string pid Error message when spawning failed
function Uv.spawn(command, options, on_exit)
    local handle, pid = uv.spawn(command, options, vim.schedule_wrap(on_exit))
    return handle, pid
end

--- @param pipe uv.uv_pipe_t
--- @param on_read fun(err: string|nil, data: string|nil)
function Uv.read_start(pipe, on_read)
    pipe:read_start(vim.schedule_wrap(on_read))
end

--- @param path string
--- @param callback fun(content: string|nil)
function Uv.read_file(path, callback)
    local finish = vim.schedule_wrap(callback)

    uv.fs_open(path, "r", 438, function(open_err, fd)
        if open_err or not fd then
            finish(nil)
            return
        end

        uv.fs_fstat(fd, function(stat_err, stat)
            if stat_err or not stat then
                uv.fs_close(fd)
                finish(nil)
                return
            end

            uv.fs_read(fd, stat.size, 0, function(read_err, content)
                uv.fs_close(fd)
                finish(not read_err and content or nil)
            end)
        end)
    end)
end

--- @param signal_name string
--- @param handler fun()
function Uv.on_signal(signal_name, handler)
    local signal = uv.new_signal()
    if signal then
        uv.signal_start(
            signal,
            signal_name,
            vim.schedule_wrap(function()
                handler()
            end)
        )
    end
end

return Uv
