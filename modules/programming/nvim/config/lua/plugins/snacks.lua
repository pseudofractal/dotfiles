local project = require("config.project")

local function project_picker(source)
  return function()
    Snacks.picker.pick(source, { cwd = project.root() })
  end
end

return {
  "folke/snacks.nvim",
  priority = 1000,
  lazy = false,
  opts = {
    dashboard = {
      enabled = true,
      preset = {
        -- Julia set at c = -0.8 + 0.156i. Braille blanks keep the rows aligned.
        header = [[
⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⢀⢄⢀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⢀⢩⢽⢝⢅⢁⣤⢄⢴⢀⠀⠀⠀⠀⢠⢤⢤⢕⣄⠀⠀⠀⠀⠀⠀
⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠐⢵⢽⢿⢵⢕⢽⢿⢽⢟⣽⢟⢽⢷⣄⠁⢽⢿⣽⢟⢽⢟⢵⢕⣽⠷⠴
⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⢔⢽⣽⢿⣽⢿⣽⢝⣽⢝⢝⢝⣽⢽⢽⢕⢕⢝⣽⢿⣵⢝⠝⠻⠙⠁⠀
⠀⠀⠀⠀⠀⠠⢤⠄⣤⢔⣤⢥⣄⠁⠄⠝⢽⢿⣽⢿⣽⢝⢵⢕⢕⠝⢽⢝⢽⢝⢵⢽⣽⢿⢽⠽⠀⠀⠀⠀⠀
⠀⠀⠀⠀⠀⢟⣽⢿⢽⢟⢽⢝⢽⢝⢵⢕⢕⢝⢽⢝⢽⢿⣽⢿⣵⢅⠅⠁⠉⠛⠽⠝⠉⠙⠵⠃⠀⠀⠀⠀⠀
⠀⢀⢤⢦⢤⠝⢽⢿⣽⢝⢕⠝⢽⢟⢽⢕⢵⢝⣽⢝⣽⢿⣽⢿⣽⢟⠅⠁⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
⠔⢿⢽⠝⢽⢵⣵⢽⢽⢿⢵⠁⠍⠿⣽⢽⣽⢽⣽⢿⣽⢝⢽⢿⡝⠟⠄⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
⠀⠀⠀⠀⠀⠉⠉⢝⠝⠛⠁⠁⠀⠁⠁⠁⠵⠙⠝⠉⢵⢝⣝⠋⠁⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠉⠝⠉⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀]],
        keys = {
          { icon = " ", key = "f", desc = "Find File", action = ":lua Snacks.dashboard.pick('files')" },
          { icon = " ", key = "n", desc = "New File", action = ":enew" },
          { icon = " ", key = "g", desc = "Find Text", action = ":lua Snacks.dashboard.pick('live_grep')" },
          { icon = " ", key = "r", desc = "Recent Files", action = ":lua Snacks.dashboard.pick('oldfiles')" },
          {
            icon = " ",
            key = "c",
            desc = "Config",
            action = ":lua Snacks.dashboard.pick('files', {cwd = vim.fn.stdpath('config')})",
          },
          { icon = " ", key = "q", desc = "Quit", action = ":qa" },
        },
      },
      sections = {
        -- Center the dots over the visible labels and shortcuts.
        { section = "header", indent = 4 },
        { section = "keys", gap = 1, padding = 1 },
        { section = "startup" },
      },
    },
    input = {
      enabled = true,
      win = {
        style = "input",
        b = { completion = true },
      },
    },
    picker = {
      enabled = true,
      ui_select = true,
    },
    scroll = {
      enabled = true,
      animate = {
        duration = { step = 10, total = 100 },
      },
      animate_repeat = {
        duration = { step = 5, total = 50 },
      },
    },
    statuscolumn = {
      enabled = true,
      left = { "sign" },
      right = {},
    },
    indent = {
      enabled = true,
      scope = { enabled = false },
      hl = {
        "SnacksIndent1",
        "SnacksIndent2",
        "SnacksIndent3",
        "SnacksIndent4",
        "SnacksIndent5",
        "SnacksIndent6",
        "SnacksIndent7",
        "SnacksIndent8",
        "SnacksIndent9",
        "SnacksIndent10",
      },
    },
    words = { enabled = true },
  },
  keys = {
    {
      "<leader>fa",
      project_picker("smart"),
      desc = "Find files, buffers, and recent files",
    },
    {
      "<leader>fl",
      function()
        Snacks.picker.resume()
      end,
      desc = "Resume old search",
    },
    {
      "<leader>ff",
      project_picker("files"),
      desc = "Find files in project",
    },
    {
      "<leader>fo",
      function()
        Snacks.picker.recent()
      end,
      desc = "Find recently opened files",
    },
    {
      "<leader>fF",
      function()
        Snacks.picker.files({ cwd = "~/" })
      end,
      desc = "Find files in home",
    },
    {
      "<leader>fG",
      function()
        Snacks.picker.files({ cwd = "~/GitHub/" })
      end,
      desc = "Find file in GitHub projects",
    },
    {
      "<leader>fh",
      function()
        Snacks.picker.help()
      end,
      desc = "Find help",
    },
    {
      "<leader>fk",
      function()
        Snacks.picker.keymaps()
      end,
      desc = "Find keymaps",
    },
    {
      "<leader>fb",
      function()
        Snacks.picker.grep_buffers()
      end,
      desc = "Search open buffers",
    },
    {
      "<leader>fg",
      project_picker("grep"),
      desc = "Search project with grep",
    },
    {
      "<leader>Gb",
      project_picker("git_branches"),
      desc = "Git branches",
    },
    {
      "<leader>Gg",
      function()
        local root = vim.fn.system({ "git", "-C", project.root(), "rev-parse", "--show-toplevel" })
        if vim.v.shell_error ~= 0 then
          vim.notify("No Git repository found", vim.log.levels.WARN)
          return
        end
        Snacks.lazygit({ cwd = root:gsub("\n$", "") })
      end,
      desc = "Open Lazygit",
    },
    {
      "<leader>Gl",
      project_picker("git_log"),
      desc = "Git log",
    },
    {
      "<leader>GS",
      project_picker("git_status"),
      desc = "Git status",
    },
    { "<leader>un", "<cmd>Noice<cr>", desc = "Notification history" },
    {
      "<leader>wt",
      function()
        local terminal = vim.b.snacks_terminal
        Snacks.terminal(nil, { cwd = terminal and terminal.cwd or project.root() })
      end,
      desc = "Toggle terminal",
    },
  },
}
