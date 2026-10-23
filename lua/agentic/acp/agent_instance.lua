-- According to the ACP protocol, a single agent process can handle multiple sessions.
-- A session is an isolated conversation with its own state and and context.
-- This file maintain one Agent process per provider.
-- We should NOT spawn multiple agent processes, but create new sessions instead.
-- Documentation for reference: https://agentclientprotocol.com/protocol/session-setup.md

local Config = require("agentic.config")
local Logger = require("agentic.utils.logger")

--- @class agentic.acp.AgentInstance
local AgentInstance = {}

--- A Keyed list of agent instances by name
--- @private
--- @type table<agentic.UserConfig.ProviderName, agentic.acp.ACPClient|nil>
AgentInstance._instances = {}

--- @param provider_name agentic.UserConfig.ProviderName
--- @param on_ready fun(client: agentic.acp.ACPClient)|nil
--- @return agentic.acp.ACPClient|nil
function AgentInstance.get_instance(provider_name, on_ready)
    local client = AgentInstance._instances[provider_name]
    local ready_callback = on_ready or function() end

    if client then
        ready_callback(client)
        return client
    end

    local config = Config.acp_providers[provider_name]

    if not config then
        error("No ACP provider configuration found for: " .. provider_name)
        return nil
    end

    Logger.debug(
        "Creating new ACP agent instance for provider: " .. provider_name
    )

    if provider_name == "claude-acp" then
        local ClaudeACPAdapter =
            require("agentic.acp.adapters.claude_acp_adapter")
        client = ClaudeACPAdapter:new(config, ready_callback)
    elseif provider_name == "claude-agent-acp" then
        local ClaudeAgentACPAdapter =
            require("agentic.acp.adapters.claude_agent_acp_adapter")
        client = ClaudeAgentACPAdapter:new(config, ready_callback)
    elseif provider_name == "codex-acp" then
        local CodexACPAdapter =
            require("agentic.acp.adapters.codex_acp_adapter")
        client = CodexACPAdapter:new(config, ready_callback)
    elseif provider_name == "gemini-acp" then
        local GeminiACPAdapter =
            require("agentic.acp.adapters.gemini_acp_adapter")
        client = GeminiACPAdapter:new(config, ready_callback)
    elseif provider_name == "opencode-acp" then
        local OpenCodeACPAdapter =
            require("agentic.acp.adapters.opencode_acp_adapter")
        client = OpenCodeACPAdapter:new(config, ready_callback)
    elseif provider_name == "cursor-acp" then
        local CursorACPAdapter =
            require("agentic.acp.adapters.cursor_acp_adapter")
        client = CursorACPAdapter:new(config, ready_callback)
    elseif provider_name == "auggie-acp" then
        local AuggieACPAdapter =
            require("agentic.acp.adapters.auggie_acp_adapter")
        client = AuggieACPAdapter:new(config, ready_callback)
    elseif provider_name == "mistral-vibe-acp" then
        local MistralVibeACPAdapter =
            require("agentic.acp.adapters.mistral_vibe_acp_adapter")
        client = MistralVibeACPAdapter:new(config, ready_callback)
    elseif provider_name == "pi-acp" then
        local PiACPAdapter = require("agentic.acp.adapters.pi_acp_adapter")
        client = PiACPAdapter.new(config, ready_callback)
    else
        error("Unsupported ACP provider: " .. provider_name)
    end

    AgentInstance._instances[provider_name] = client

    return client
end

--- Cleanup all active instances and processes
--- This is called automatically on VimLeavePre and signal handlers
--- Can also be called manually if needed
function AgentInstance:cleanup_all()
    for _name, instance in pairs(self._instances) do
        pcall(function()
            instance:stop()
        end)
    end

    self._instances = {}
end

return AgentInstance
