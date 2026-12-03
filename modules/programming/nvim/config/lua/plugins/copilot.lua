return {
  {
    "zbirenbaum/copilot.lua",
    dependencies = { "copilotlsp-nvim/copilot-lsp" },
    cmd = "Copilot",
    event = "InsertEnter",
    keys = {
      {
        "<leader>ai",
        function()
          require("copilot.suggestion").toggle_auto_trigger()
          local state = vim.b.copilot_suggestion_auto_trigger and "on" or "off"
          vim.notify("Automatic Copilot completions " .. state .. " for this buffer")
        end,
        desc = "Toggle automatic Copilot completions for this buffer",
      },
    },
    config = function()
      require("copilot").setup({
        suggestion = {
          enabled = true,
          auto_trigger = true,
          keymap = {
            accept = false,
          },
        },
        nes = {
          enabled = false,
        },
      })
    end,
  },
  {
    "folke/sidekick.nvim",
    opts = {
      nes = {
        enabled = true,
        clear = { esc = false },
      },
      cli = { mux = { enabled = false } },
    },
    keys = {
      {
        "<M-l>",
        function()
          if vim.startswith(vim.api.nvim_get_mode().mode, "i") then
            local ok, suggestion = pcall(require, "copilot.suggestion")
            if ok and suggestion.is_visible() then
              suggestion.accept()
              return
            end
          end

          local nes = require("sidekick.nes")
          if nes.have() then
            nes.apply()
          end
        end,
        mode = { "n", "i", "x" },
        desc = "Accept Copilot suggestion",
      },
      {
        "<leader>aa",
        function()
          require("config.sidekick-project").run("toggle")
        end,
        desc = "Sidekick: Toggle AI CLI",
      },
      {
        "<leader>ac",
        function()
          require("config.sidekick-project").run("toggle", { name = "copilot", focus = true })
        end,
        desc = "Sidekick: Toggle Copilot CLI",
      },
      {
        "<leader>as",
        function()
          require("config.sidekick-project").run("select")
        end,
        desc = "Sidekick: Select AI CLI",
      },
      {
        "<leader>at",
        function()
          require("config.sidekick-project").run("send", { msg = "{this}" })
        end,
        mode = { "n", "x" },
        desc = "Sidekick: Send This",
      },
      {
        "<leader>af",
        function()
          require("config.sidekick-project").run("send", { msg = "{file}" })
        end,
        desc = "Sidekick: Send File",
      },
      {
        "<leader>av",
        function()
          require("config.sidekick-project").run("send", { msg = "{selection}" })
        end,
        mode = { "x" },
        desc = "Sidekick: Send Selection",
      },
      {
        "<leader>ap",
        function()
          require("config.sidekick-project").run("prompt")
        end,
        mode = { "n", "x" },
        desc = "Sidekick: Select Prompt",
      },
    },
  },
}
