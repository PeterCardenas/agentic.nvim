--- @diagnostic disable: invisible
local assert = require("tests.helpers.assert")

local ACPTransport = require("agentic.acp.acp_transport")

describe("agentic.acp.acp_transport", function()
    describe("stderr tail buffering", function()
        it("keeps only the most recent stderr chunks", function()
            assert.is_not_nil(ACPTransport._append_stderr_tail)

            local buffer = {}
            for i = 1, 60 do
                ACPTransport._append_stderr_tail(buffer, "stderr " .. i)
            end

            assert.equal(50, #buffer)
            assert.equal("stderr 11", buffer[1])
            assert.equal("stderr 60", buffer[#buffer])
        end)
    end)

    describe("callback context", function()
        local Child = require("tests.helpers.child")
        local child = Child:new()

        before_each(function()
            child.setup()
        end)

        after_each(function()
            child.stop()
        end)

        it("runs every callback on the main loop, in order", function()
            child.lua([[
                -- child.setup() installs a mock; this needs real pipes.
                package.loaded["agentic.acp.acp_transport"] = nil
                local Transport = require("agentic.acp.acp_transport")

                _G.test_events = {}
                local function record(name)
                    local context = vim.in_fast_event() and "fast" or "main"
                    table.insert(_G.test_events, name .. ":" .. context)
                end

                local script = table.concat({
                    [=[echo '{"id":1,"result":{}}']=],
                    [=[echo '{"id":2,"result":{}}']=],
                    "read -r _",
                }, "; ")
                _G.test_transport = Transport.create_stdio_transport({
                    command = "sh",
                    args = { "-c", script },
                }, {
                    on_state_change = function(state)
                        record(state)
                    end,
                    on_message = function(message)
                        record("message " .. message.id)
                        if message.id == 2 then
                            -- Lets the script finish, so the process exits.
                            _G.test_transport:send("done")
                        end
                    end,
                    on_reconnect = function() end,
                })
                _G.test_transport:start()
            ]])

            --- @type string[]
            local events = {}
            for _ = 1, 200 do
                events = child.lua_get("_G.test_events")
                if vim.startswith(events[#events] or "", "disconnected") then
                    break
                end
                vim.uv.sleep(10)
            end

            assert.same({
                "connecting:main",
                "connected:main",
                "message 1:main",
                "message 2:main",
                "disconnected:main",
            }, events)
        end)
    end)
end)
