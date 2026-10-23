local ACPClient = require("agentic.acp.acp_client")

--- Pi-specific ACP adapter.
--- @class agentic.acp.PiACPAdapter : agentic.acp.ACPClient
local PiACPAdapter = setmetatable({}, { __index = ACPClient })
PiACPAdapter.__index = PiACPAdapter

--- @param config agentic.acp.ACPProviderConfig
--- @param on_ready fun(client: agentic.acp.ACPClient)
--- @return agentic.acp.PiACPAdapter
function PiACPAdapter.new(config, on_ready)
    local client = ACPClient.new(ACPClient, config, on_ready)
    return setmetatable(client, PiACPAdapter)
end

--- Convert Pi's wire metadata into the provider-neutral activity event.
--- @protected
--- @param params table
function PiACPAdapter:__handle_session_update(params)
    local session_id = params.sessionId
    local update = params.update
    if type(session_id) ~= "string" then
        ACPClient.__handle_session_update(self, params)
        return
    end

    local metadata = type(update) == "table" and update._meta
    if type(metadata) ~= "table" then
        ACPClient.__handle_session_update(self, params)
        return
    end

    local pi_acp = metadata.piAcp
    if type(pi_acp) ~= "table" then
        ACPClient.__handle_session_update(self, params)
        return
    end

    local running = pi_acp.running
    if
        type(update) == "table"
        and update.sessionUpdate == "session_info_update"
        and type(running) == "boolean"
    then
        self:__with_subscriber(session_id, function(subscriber)
            subscriber.on_session_update({
                sessionUpdate = "activity_update",
                activity = running and "running" or "settled",
            })
        end)
        return
    end
    ACPClient.__handle_session_update(self, params)
end

return PiACPAdapter
