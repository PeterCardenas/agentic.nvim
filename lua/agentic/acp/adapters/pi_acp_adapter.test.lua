--- @diagnostic disable: access-invisible
local assert = require("tests.helpers.assert")
local PiACPAdapter = require("agentic.acp.adapters.pi_acp_adapter")

describe("agentic.acp.adapters.PiACPAdapter", function()
    --- @type agentic.acp.PiACPAdapter
    local adapter
    --- @type agentic.acp.SessionUpdateMessage[]
    local updates

    before_each(function()
        updates = {}
        adapter = setmetatable({ subscribers = {} }, PiACPAdapter)
        adapter.subscribers.one = {
            on_session_update = function(update)
                table.insert(updates, update)
            end,
            on_error = function() end,
            on_request_permission = function() end,
            on_tool_call = function() end,
            on_tool_call_update = function() end,
        }
    end)

    it(
        "preserves ordinary updates when Pi metadata is absent or malformed",
        function()
            local ordinary = {
                sessionUpdate = "config_option_update",
                configOptions = {},
            }
            local updates_to_send = {
                vim.deepcopy(ordinary),
                vim.tbl_extend("force", vim.deepcopy(ordinary), { _meta = {} }),
                vim.tbl_extend(
                    "force",
                    vim.deepcopy(ordinary),
                    { _meta = { piAcp = {} } }
                ),
                vim.tbl_extend(
                    "force",
                    vim.deepcopy(ordinary),
                    { _meta = { piAcp = { running = "yes" } } }
                ),
            }
            for _, update in ipairs(updates_to_send) do
                adapter:__handle_session_update({
                    sessionId = "one",
                    update = update,
                })
            end
            assert.is_true(vim.wait(1000, function()
                return #updates == 4
            end, 10))
            local first_update = assert.not_nil(updates[1])
            assert.equal("config_option_update", first_update.sessionUpdate)
        end
    )

    it("ignores valid metadata when sessionId is missing", function()
        assert.has_no_errors(function()
            adapter:__handle_session_update({
                update = {
                    sessionUpdate = "session_info_update",
                    _meta = { piAcp = { running = true } },
                },
            })
        end)
        assert.equal(0, #updates)
    end)

    it("normalizes only valid Pi running metadata", function()
        adapter:__handle_session_update({
            sessionId = "one",
            update = {
                sessionUpdate = "session_info_update",
                _meta = { piAcp = { running = true } },
            },
        })
        adapter:__handle_session_update({
            sessionId = "one",
            update = {
                sessionUpdate = "session_info_update",
                _meta = { piAcp = { running = false } },
            },
        })
        assert.is_true(vim.wait(1000, function()
            return #updates == 2
        end, 10))
        local running_update = assert.not_nil(updates[1])
        local settled_update = assert.not_nil(updates[2])
        assert.equal("running", running_update.activity)
        assert.equal("settled", settled_update.activity)
    end)

    it(
        "uses the complete params table for fallback and ignores malformed input",
        function()
            adapter:__handle_session_update({
                sessionId = "one",
                update = {
                    sessionUpdate = "agent_message_chunk",
                    content = { type = "text", text = "x" },
                },
            })
            adapter:__handle_session_update({ sessionId = "one" })
            adapter:__handle_session_update({
                update = { sessionUpdate = "agent_message_chunk" },
            })
            assert.is_true(vim.wait(1000, function()
                return #updates == 1
            end, 10))
            local first_update = assert.not_nil(updates[1])
            assert.equal("agent_message_chunk", first_update.sessionUpdate)
        end
    )
end)
