local M = {}
local project_path = "<project>"

local function absolute_path(path, root)
  local normalized = vim.fs.normalize(path, { expand_env = not vim.startswith(path, "/") })
  if vim.startswith(normalized, "/") then
    return normalized
  end
  return vim.fs.normalize(vim.fs.joinpath(root, normalized), { expand_env = false })
end

function M.open(root)
  local utils = require("grug-far.utils")
  local inputs = require("grug-far.inputs")
  if not M.configured then
    M.configured = true
    local get_values = inputs.getValues
    local normalize_paths = utils.normalizePaths

    inputs.getValues = function(context, buf)
      local values = get_values(context, buf)
      if context.options.project_root then
        local paths = vim.trim(values.paths or "")
        if paths == "" then
          values.paths = project_path
        elseif paths == "/" then
          values.paths = "/."
        elseif #paths == 1 then
          values.paths = "./" .. paths
        end
      end
      return values
    end

    -- Ripgrep returns the paths it receives. Absolute paths let async Replace
    -- All write to the same files after the user switches windows.
    utils.normalizePaths = function(paths, context)
      local project_root = context.options.project_root
      if not project_root then
        return normalize_paths(paths, context)
      end

      local absolute = {}
      for _, path in ipairs(paths) do
        local providers = context.options.pathProviders
        local provider = providers and providers[path:match("^<(.+)>$")]
        local supplied = provider and provider({ prevWin = context.prevWin }) or { path }
        for _, name in ipairs(supplied) do
          absolute[#absolute + 1] = absolute_path(name, project_root)
        end
      end
      -- An empty path list makes ripgrep search its working directory.
      if #absolute == 0 then
        return { "/dev/null" }
      end
      return vim.fn.uniq(vim.fn.sort(absolute))
    end
  end

  require("grug-far").open({
    project_root = root,
    pathProviders = {
      project = function()
        return { root }
      end,
    },
    prefills = { paths = project_path },
    hooks = {
      on_before_edit_file = function(finish, file)
        local stat = vim.startswith(file.path, "/") and vim.uv.fs_stat(file.path)
        if not stat or stat.type ~= "file" then
          return finish("error", "Expected an absolute path to a file: " .. file.path)
        end
        finish("success")
      end,
    },
  })
end

return M
