local assert = require("tests.helpers.assert")

describe("agentic.utils.uv", function()
    local Child = require("tests.helpers.child")
    local child = Child:new()

    before_each(function()
        child.setup()
        child.lua([[
            _G.Uv = require("agentic.utils.uv")
            _G.record = function(...)
                _G.test_result = { fast = vim.in_fast_event(), args = { ... } }
            end
        ]])
    end)

    after_each(function()
        child.stop()
    end)

    --- @return table|nil result
    local function wait_for_result()
        for _ = 1, 200 do
            local result = child.lua_get("_G.test_result or false")
            if result then
                return result
            end
            vim.uv.sleep(10)
        end
        return nil
    end

    it("spawn reports the exit on the main loop", function()
        child.lua([[
            Uv.spawn("sh", { args = { "-c", "exit 3" } }, record)
        ]])

        assert.same({ fast = false, args = { 3, 0 } }, wait_for_result())
    end)

    it("read_start delivers data on the main loop", function()
        child.lua([[
            local stdout = assert(vim.uv.new_pipe(false))
            Uv.spawn("sh", {
                args = { "-c", "printf hello" },
                stdio = { nil, stdout, nil },
            }, function() end)
            Uv.read_start(stdout, function(_, data)
                if data then
                    record(data)
                end
            end)
        ]])

        assert.same({ fast = false, args = { "hello" } }, wait_for_result())
    end)

    it("read_file returns the content on the main loop", function()
        child.lua([[
            local path = vim.fn.tempname()
            vim.fn.writefile({ "one", "two" }, path)
            Uv.read_file(path, record)
        ]])

        assert.same(
            { fast = false, args = { "one\ntwo\n" } },
            wait_for_result()
        )
    end)

    it("read_file returns nil on the main loop for a missing file", function()
        child.lua([[
            Uv.read_file(vim.fn.tempname(), function(content)
                record(content == nil)
            end)
        ]])

        assert.same({ fast = false, args = { true } }, wait_for_result())
    end)

    it("on_signal runs the handler on the main loop", function()
        child.lua([[
            Uv.on_signal("sigusr2", function()
                record("handled")
            end)
            vim.uv.kill(vim.uv.os_getpid(), "sigusr2")
        ]])

        assert.same({ fast = false, args = { "handled" } }, wait_for_result())
    end)
end)
