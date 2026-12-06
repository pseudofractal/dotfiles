local function can_format(bufnr)
  return vim.fs.basename(vim.api.nvim_buf_get_name(bufnr)) ~= "secrets.yaml"
end

return {
  "stevearc/conform.nvim",
  event = { "BufWritePre" },
  keys = {
    {
      "<leader>cf",
      function()
        local bufnr = vim.api.nvim_get_current_buf()
        if can_format(bufnr) then
          require("conform").format({ bufnr = bufnr, async = true })
        end
      end,
      desc = "Format the current buffer",
    },
  },
  config = function()
    local conform = require("conform")

    conform.setup({
      formatters_by_ft = {
        ["*"] = { "treefmt" },
        lean = {
          "treefmt",
          lsp_format = "first",
          filter = function(client)
            return client.name == "lean-fmt"
          end,
        },
      },
      default_format_opts = { lsp_format = "fallback" },
      formatters = {
        treefmt = {
          args = { "--no-cache", "$FILENAME" },
          cwd = function(_, ctx)
            return vim.fs.root(ctx.filename, { ".git", "treefmt.toml", ".treefmt.toml" })
              or vim.fs.dirname(ctx.filename)
          end,
          require_cwd = false,
          stdin = false,
        },
      },
      notify_on_error = true,
      format_after_save = function(bufnr)
        if not can_format(bufnr) or vim.g.disable_autoformat or vim.b[bufnr].disable_autoformat then
          return
        end
        return { timeout_ms = 60000 }
      end,
    })

    vim.api.nvim_create_user_command("FormatDisable", function(args)
      if args.bang then
        vim.g.disable_autoformat = true
      else
        vim.b.disable_autoformat = true
      end
    end, {
      desc = "Disable autoformat-on-save",
      bang = true,
    })

    vim.api.nvim_create_user_command("FormatEnable", function()
      vim.b.disable_autoformat = false
      vim.g.disable_autoformat = false
    end, {
      desc = "Re-enable autoformat-on-save",
    })
  end,
}
