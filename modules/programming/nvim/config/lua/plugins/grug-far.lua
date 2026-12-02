return {
  "MagicDuck/grug-far.nvim",
  cmd = { "GrugFar", "GrugFarWithin" },
  keys = {
    {
      "<leader>fr",
      function()
        local root = require("config.project").root()
        require("grug-far").open({ windowCreationCommand = "vsplit | lcd " .. vim.fn.fnameescape(root) })
      end,
      desc = "Find and replace",
    },
  },
  opts = {},
}
