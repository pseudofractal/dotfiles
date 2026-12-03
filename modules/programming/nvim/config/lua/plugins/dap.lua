return {
  {
    "rcarriga/nvim-dap-ui",
    dependencies = { "mfussenegger/nvim-dap", "nvim-neotest/nvim-nio" },
    opts = {},
    config = function(_, opts)
      local dapui = require("dapui")
      dapui.setup(opts)
      local dap = require("dap")
      dap.listeners.after.event_initialized["dapui_config"] = function()
        dapui.open()
      end
      dap.listeners.before.event_terminated["dapui_config"] = function()
        dapui.close()
      end
      dap.listeners.before.event_exited["dapui_config"] = function()
        dapui.close()
      end
    end,
  },
  {
    "mfussenegger/nvim-dap",
    dependencies = {
      "rcarriga/nvim-dap-ui",
      "kdheepak/nvim-dap-julia",
    },
    config = function()
      local dap = require("dap")
      local julia_dap = require("nvim-dap-julia")
      local julia_projects = require("config.julia-projects")
      local project = require("config.project")

      dap.providers.configs["dap.launch.json"] = require("config.dap-project").configurations

      dap.adapters.julia = function(callback, config)
        local context = julia_projects.for_buffer(0, config.project)
        local julia = julia_projects.executable()
        if julia == "" then
          error("Julia DAP requires Julia on Neovim's PATH or JETLS_JULIA_CMD/JULIA_APPS_JULIA_CMD")
        end

        local debug_adapter_project = vim.fs.joinpath(vim.env.HOME, ".julia/environments/apps/DebugAdapter")
        local env = vim.fn.exepath("env")
        if env == "" then
          error("Julia DAP requires the env command on Neovim's PATH")
        end

        callback({
          type = "server",
          port = "${port}",
          executable = {
            command = env,
            args = {
              "JULIA_LOAD_PATH=" .. context.env.JULIA_LOAD_PATH,
              "JULIA_DEPOT_PATH=" .. context.env.JULIA_DEPOT_PATH,
              "XDG_CACHE_HOME=" .. context.env.XDG_CACHE_HOME,
              julia,
              "--startup-file=no",
              "--history-file=no",
              "--project=" .. debug_adapter_project,
              julia_dap.get_debugger_script(),
              "${port}",
            },
            cwd = config.cwd or context.workspace,
          },
          options = { max_retries = 100 },
        })
      end

      dap.configurations.julia = {
        {
          type = "julia",
          name = "Debug Julia file",
          request = "launch",
          program = "${file}",
          project = function()
            local context = julia_projects.for_buffer(0)
            return context.active_project and context.workspace or nil
          end,
          cwd = function()
            return julia_projects.for_buffer(0).workspace
          end,
          stopOnEntry = false,
          args = {},
        },
      }

      dap.adapters.codelldb = {
        type = "server",
        port = "${port}",
        executable = {
          command = "codelldb",
          args = { "--port", "${port}" },
        },
      }

      dap.configurations.rust = {
        {
          name = "Launch",
          type = "codelldb",
          request = "launch",
          program = function()
            local debug_directory = vim.fs.joinpath(project.root(), "target", "debug")
            return vim.fn.input("Path to executable: ", debug_directory .. "/", "file")
          end,
          cwd = project.root,
          stopOnEntry = false,
        },
      }

      local js_debug_adapter = "js-debug"

      dap.adapters["pwa-node"] = {
        type = "server",
        host = "localhost",
        port = "${port}",
        executable = { command = js_debug_adapter, args = { "${port}" } },
      }

      dap.adapters["pwa-chrome"] = {
        type = "server",
        host = "localhost",
        port = "${port}",
        executable = { command = js_debug_adapter, args = { "${port}" } },
      }

      for _, filetype in ipairs({ "javascript", "javascriptreact", "typescript", "typescriptreact" }) do
        dap.configurations[filetype] = {
          {
            type = "pwa-node",
            request = "launch",
            name = "Launch file",
            program = "${file}",
            cwd = project.root,
            sourceMaps = true,
            skipFiles = { "<node_internals>/**" },
          },
          {
            type = "pwa-node",
            request = "attach",
            name = "Attach to process",
            processId = require("dap.utils").pick_process,
            cwd = project.root,
            sourceMaps = true,
          },
          {
            type = "pwa-chrome",
            request = "launch",
            name = "Launch Chrome",
            url = function()
              return vim.fn.input("URL: ", "http://localhost:5173/")
            end,
            webRoot = project.root,
          },
        }
      end

      vim.keymap.set("n", "<F5>", dap.continue, { desc = "Debug: Continue" })
      vim.keymap.set("n", "<F10>", dap.step_over, { desc = "Debug: Step Over" })
      vim.keymap.set("n", "<F11>", dap.step_into, { desc = "Debug: Step Into" })
      vim.keymap.set("n", "<F12>", dap.step_out, { desc = "Debug: Step Out" })
      vim.keymap.set("n", "<leader>db", dap.toggle_breakpoint, { desc = "Debug: Toggle Breakpoint" })
      vim.keymap.set("n", "<leader>dB", function()
        dap.set_breakpoint(vim.fn.input("Breakpoint condition: "))
      end, { desc = "Debug: Conditional Breakpoint" })
      vim.keymap.set("n", "<leader>dr", dap.repl.open, { desc = "Debug: Open REPL" })
    end,
  },
}
