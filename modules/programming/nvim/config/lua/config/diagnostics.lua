--- https://github.com/joe-p/kickstart.nvim/blob/1737779829e7eac109dbb98ce4290210eb9cf973/lua/joe-p/diagnostic.lua

---@param bufnr integer
local function find_window_for_buffer(bufnr)
  local current_win = vim.api.nvim_get_current_win()
  if vim.api.nvim_get_current_buf() == bufnr then
    return current_win
  end

  local buffer_window = vim.fn.bufwinid(bufnr)
  return buffer_window == -1 and current_win or buffer_window
end

---@param message_line string
---@param max_width integer
local function wrap_line_at_width(message_line, max_width)
  if vim.fn.strdisplaywidth(message_line) <= max_width then
    return { message_line }
  end

  local lines = {}
  local current_line = ""

  for word in message_line:gmatch("%S+") do
    local next_line = current_line == "" and word or current_line .. " " .. word
    if current_line ~= "" and vim.fn.strdisplaywidth(next_line) > max_width then
      lines[#lines + 1] = current_line
      current_line = word
    else
      current_line = next_line
    end
  end

  if current_line ~= "" then
    lines[#lines + 1] = current_line
  end

  return lines
end

---@param diagnostic vim.Diagnostic
local function format_virtual_lines(diagnostic)
  local window_id = find_window_for_buffer(diagnostic.bufnr)
  local sign_column_width = vim.fn.getwininfo(window_id)[1].textoff
  local text_area_width = vim.api.nvim_win_get_width(window_id) - sign_column_width
  local virtual_line_prefix_width = 6
  local max_width = text_area_width - diagnostic.col - virtual_line_prefix_width

  ---@type string[]
  local lines = {}
  for msg_line in diagnostic.message:gmatch("([^\n]+)") do
    vim.list_extend(lines, wrap_line_at_width(msg_line, max_width))
  end

  return table.concat(lines, "\n")
end

vim.diagnostic.config({
  severity_sort = true,
  virtual_text = false,
  underline = { severity = vim.diagnostic.severity.ERROR },
  signs = vim.g.have_nerd_font and {
    text = {
      [vim.diagnostic.severity.ERROR] = "󰅚 ",
      [vim.diagnostic.severity.WARN] = "󰀪 ",
      [vim.diagnostic.severity.INFO] = "󰋽 ",
      [vim.diagnostic.severity.HINT] = "󰌶 ",
    },
  } or {},
  virtual_lines = { format = format_virtual_lines, current_line = true },
})
