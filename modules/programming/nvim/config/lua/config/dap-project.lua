local M = {}

local function expand_paths(value, variables)
  if type(value) == "string" then
    return (value:gsub("%${([^}]+)}", variables))
  end
  if type(value) == "table" then
    local expanded = {}
    for key, item in pairs(value) do
      expanded[expand_paths(key, variables)] = expand_paths(item, variables)
    end
    return expanded
  end
  return value
end

--- Load the active buffer's nearest VS Code debugger configurations.
function M.configurations(bufnr)
  local filename = vim.api.nvim_buf_get_name(bufnr)
  if vim.bo[bufnr].buftype ~= "" then
    filename = ""
  end
  local directory = filename ~= "" and vim.fs.dirname(filename) or vim.fn.getcwd()
  local launch_file = ".vscode/launch.json"
  local workspace = require("config.project").find_ancestor(directory, function(parent)
    return vim.fn.filereadable(vim.fs.joinpath(parent, launch_file)) == 1
  end)
  if not workspace then
    return {}
  end

  local path = vim.fs.joinpath(workspace, launch_file)
  local ok, configs = pcall(require("dap.ext.vscode").getconfigs, path)
  if not ok then
    vim.notify_once(("Cannot load %s\n%s"):format(path, configs), vim.log.levels.WARN, { title = "DAP" })
    return {}
  end

  local prefix = vim.endswith(workspace, "/") and workspace or workspace .. "/"
  local relative_file = vim.startswith(filename, prefix) and filename:sub(#prefix + 1)
  local variables = {
    workspaceFolder = workspace,
    workspaceFolderBasename = vim.fs.basename(workspace),
    relativeFile = relative_file or nil,
    relativeFileDirname = relative_file and vim.fs.dirname(relative_file) or nil,
  }
  for _, config in ipairs(configs) do
    local mt = getmetatable(config)
    local apply_inputs = mt and mt.__call
    -- Resolve workspace variables after launch.json inputs and before DAP's cwd-based expansion.
    setmetatable(config, {
      __call = function(original)
        return expand_paths(apply_inputs and apply_inputs(original) or original, variables)
      end,
    })
  end
  return configs
end

return M
