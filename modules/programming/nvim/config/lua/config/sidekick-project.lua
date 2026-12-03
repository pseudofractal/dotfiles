local M = {}

local current_root

local function in_project(root, action, ...)
  local previous_root = current_root
  current_root = root
  local ok, first, second = pcall(action, ...)
  current_root = previous_root
  if not ok then
    error(first, 0)
  end
  return first, second
end

local function setup()
  local session = require("sidekick.cli.session")
  local state = require("sidekick.cli.state")
  local context = require("sidekick.cli.context")
  local get_cwd, get_states, attach, get_context = session.cwd, state.get, state.attach, context.ctx

  -- Sidekick resolves its cwd in the picker and again when a tool is attached.
  -- Carry the mapping's root through both steps, even if focus has moved.
  session.cwd = function(opts)
    if current_root then
      local cwd = opts and opts.cwd or current_root
      if vim.startswith(cwd, "/") then
        return vim.fs.normalize(cwd, { expand_env = false })
      end
    end
    return get_cwd(opts)
  end

  state.get = function(filter)
    local root = filter and filter.project_root
    if not root then
      return get_states(filter)
    end
    return vim.tbl_filter(function(item)
      if item.session then
        return item.session.cwd == root
      end
      item.project_root = root
      return true
    end, in_project(root, get_states, filter))
  end

  state.attach = function(item, opts)
    if item.project_root and not item.session then
      local sid = session.sid({ tool = item.tool.name, cwd = item.project_root })
      item.session = session.attached()[sid]
      return in_project(item.project_root, attach, item, opts)
    end
    return attach(item, opts)
  end

  context.ctx = function()
    local ctx = get_context()
    ctx.cwd = current_root or ctx.cwd
    return ctx
  end
end

local function project_root()
  if vim.bo.filetype == "sidekick_terminal" then
    local buf = vim.api.nvim_get_current_buf()
    for _, terminal in pairs(require("sidekick.cli.terminal").terminals) do
      if terminal.buf == buf then
        return terminal.cwd
      end
    end
  end
  return require("config.project").root()
end

--- Run a Sidekick CLI mapping in the active project.
function M.run(action, opts)
  local cli = require("sidekick.cli")
  if not M.configured then
    setup()
    M.configured = true
  end

  local root = vim.fs.normalize(project_root(), { expand_env = false })
  local scoped = vim.tbl_extend("force", opts or {}, { filter = { project_root = root } })
  if action == "prompt" then
    scoped.cb = function(_, text)
      if text then
        cli.send({ text = text, filter = scoped.filter })
      end
    end
  end
  return in_project(root, cli[action], scoped)
end

return M
