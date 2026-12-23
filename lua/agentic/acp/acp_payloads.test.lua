local assert = require("tests.helpers.assert")

describe("agentic.acp.ACPPayloads", function()
    local ACPPayloads = require("agentic.acp.acp_payloads")

    --- @type string
    local audio_path

    before_each(function()
        audio_path = vim.fn.tempname() .. ".mp3"
        vim.fn.writefile({ "fake audio" }, audio_path)
    end)

    after_each(function()
        vim.fn.delete(audio_path)
    end)

    describe("create_file_content", function()
        it("embeds audio when the agent supports audio prompts", function()
            local content = ACPPayloads.create_file_content(audio_path, {
                image = false,
                audio = true,
                embeddedContext = false,
            })

            assert.equal(content.type, "audio")
            assert.equal(content.mimeType, "audio/mpeg")
        end)

        it("links audio when the agent does not support audio", function()
            local content = ACPPayloads.create_file_content(audio_path, {
                image = true,
                audio = false,
                embeddedContext = false,
            })

            assert.equal(content.type, "resource_link")
            assert.equal(content.uri, "file://" .. audio_path)
        end)

        it("links audio when the agent advertised no capabilities", function()
            local content = ACPPayloads.create_file_content(audio_path, nil)

            assert.equal(content.type, "resource_link")
        end)
    end)
end)
