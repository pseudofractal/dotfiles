return {
  "MagicDuck/grug-far.nvim",
  cmd = { "GrugFar", "GrugFarWithin" },
  keys = {
    {
      "<leader>fr",
      function()
        local root = require("config.project").root()
        require("config.grug-project").open(root)
      end,
      desc = "Find and replace",
    },
  },
  opts = {},
}
