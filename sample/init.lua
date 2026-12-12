vim.opt.runtimepath:prepend(assert(vim.env.WIN_BOX_DEMO_ROOT))
require("vim._core.ui2").enable()
vim.o.cmdheight = 0
vim.o.laststatus = 0
vim.o.statusline = "%="
vim.o.splitright = true
vim.o.splitbelow = true

vim.api.nvim_set_hl(0, "WinBoxDemoNormal", { fg = "#56b6c2", ctermfg = 6 })
vim.api.nvim_set_hl(0, "WinBoxDemoResize", { fg = "#e5c07b", ctermfg = 3 })
local win_box = require("win_box")
win_box.setup({
  highlights = {
    boundary = "WinBoxDemoNormal",
    adjust_boundary = "WinBoxDemoResize",
  },
})
vim.keymap.set("n", "<C-w>e", win_box.adjust, { desc = "Resize focused split" })

local function pane(title, lines)
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.wo.winbar = " " .. title
end

vim.api.nvim_create_autocmd("VimEnter", {
  once = true,
  callback = function()
    local focus = vim.api.nvim_get_current_win()
    pane("Active split", {
      "win-box.nvim resize demo",
      "",
      "Ctrl-W e: enter resize mode",
      "Wait without pressing a direction.",
      "The active borders should turn amber.",
      "Esc: cancel and return to cyan.",
      "",
      "h/j/k/l: grow, Shift: shrink",
      ":qa: quit",
    })
    vim.cmd.vnew()
    pane("Right split", { "Vertical separator" })
    vim.api.nvim_set_current_win(focus)
    vim.cmd.new()
    pane("Lower split", { "Horizontal separator" })
    vim.api.nvim_set_current_win(focus)
  end,
})
