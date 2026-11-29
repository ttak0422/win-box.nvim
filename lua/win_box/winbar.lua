local M = {}

local format = "%!v:lua.require'win_box.winbar'.render()"
local options

function M.setup(config)
  options = config
  local current = vim.go.winbar
  if config.boundary and config.boundary_mode == "winbar" then
    -- A user or another plugin's winbar takes precedence, including any
    -- window-local override. A global fallback never appears in floating windows.
    if current == "" then vim.go.winbar = format end
  elseif current == format then
    vim.go.winbar = ""
  end
end

function M.manages(win)
  return options and vim.wo[win].winbar == format
    and not vim.tbl_contains(options.ignore_filetypes, vim.bo[vim.api.nvim_win_get_buf(win)].filetype)
end

function M.render()
  local win = tonumber(vim.g.statusline_winid)
  if not win or not vim.api.nvim_win_is_valid(win) then return "" end
  local buf = vim.api.nvim_win_get_buf(win)
  local active = win == vim.api.nvim_get_current_win()
  local label_hl = active and "WinBar" or "WinBarNC"
  if vim.tbl_contains(options.ignore_filetypes, vim.bo[buf].filetype) then return "" end

  local width = vim.api.nvim_win_get_width(win)
  local line = active and "━" or "─"
  if vim.fn.strdisplaywidth(line) ~= 1 then line = "-" end
  local edge_hl = active and require("win_box.boundary").highlight() or label_hl
  local edge = "%#" .. edge_hl .. "#"
  if width < 5 then return edge .. line:rep(width) end

  -- Let Neovim format modified flags and truncate by screen cells rather
  -- than bytes. Escape percent signs in filenames before formatting again.
  local label = vim.api.nvim_eval_statusline("%t%m", {
    winid = win,
    use_winbar = true,
    maxwidth = width - 4,
  }).str
  local tail = width - 3 - vim.fn.strdisplaywidth(label)
  return edge .. line .. "%#" .. label_hl .. "# " .. label:gsub("%%", "%%%%")
    .. " " .. edge .. line:rep(math.max(1, tail))
end

return M
