local M = {}

local markers = { ".git", "Makefile", "package.json", "Cargo.toml", "uv.lock", "lakefile.lean", "lakefile.toml" }

--- Return the nearest directory satisfying a predicate, including the starting directory.
function M.find_ancestor(directory, matches)
  if matches(directory) then
    return directory
  end
  for parent in vim.fs.parents(directory) do
    if matches(parent) then
      return parent
    end
  end
end

--- Return the nearest project root for the active file, or its directory.
--- Unnamed and special buffers use the current window's working directory.
function M.root()
  local filename = vim.api.nvim_buf_get_name(0)
  if filename == "" or vim.bo.buftype ~= "" then
    return vim.fn.getcwd()
  end

  local directory = vim.fn.isdirectory(filename) == 1 and filename or vim.fs.dirname(filename)
  -- vim.fs.root expands environment variables in the matched filesystem path.
  return M.find_ancestor(directory, function(parent)
    for _, marker in ipairs(markers) do
      if vim.uv.fs_stat(vim.fs.joinpath(parent, marker)) then
        return true
      end
    end
  end) or directory
end

return M
