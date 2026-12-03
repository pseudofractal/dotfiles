return {
  "lewis6991/gitsigns.nvim",
  opts = {
    on_attach = function(bufnr)
      local gs = package.loaded.gitsigns

      local function map(mode, l, r, opts)
        opts = opts or {}
        opts.buffer = bufnr
        vim.keymap.set(mode, l, r, opts)
      end

      map("n", "]h", function()
        gs.nav_hunk("next")
      end, { desc = "Next hunk" })
      map("n", "[h", function()
        gs.nav_hunk("prev")
      end, { desc = "Previous hunk" })
      map("n", "<leader>Ghs", gs.stage_hunk, { desc = "Stage or unstage hunk" })
      map("n", "<leader>Ghr", gs.reset_hunk, { desc = "Reset hunk" })
      map("v", "<leader>Ghs", function()
        gs.stage_hunk({ vim.fn.line("."), vim.fn.line("v") })
      end, { desc = "Stage or unstage hunk" })
      map("v", "<leader>Ghr", function()
        gs.reset_hunk({ vim.fn.line("."), vim.fn.line("v") })
      end, { desc = "Reset hunk" })
      map("n", "<leader>GhS", gs.stage_buffer, { desc = "Stage buffer" })
      map("n", "<leader>GhR", gs.reset_buffer, { desc = "Reset buffer" })
      map("n", "<leader>Ghp", gs.preview_hunk, { desc = "Preview hunk" })
      map("n", "<leader>Ghb", function()
        gs.blame_line({ full = true })
      end, { desc = "Blame line" })
      map("n", "<leader>Ghd", gs.diffthis, { desc = "Diff this" })
    end,
  },
}
