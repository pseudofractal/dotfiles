local M = {}

local markers = { ".git", "Makefile", "package.json", "Cargo.toml", "uv.lock", "lakefile.lean", "lakefile.toml" }

--- Return the nearest project root for the active file, or its directory.
--- Unnamed and special buffers use the current window's working directory.
function M.root()
  local filename = vim.api.nvim_buf_get_name(0)
  if filename == "" or vim.bo.buftype ~= "" then
    return vim.fn.getcwd()
  end

  local directory = vim.fn.isdirectory(filename) == 1 and filename or vim.fs.dirname(filename)
  return vim.fs.root(directory, { markers }) or directory
end

return M
