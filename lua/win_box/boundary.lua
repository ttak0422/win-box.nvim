local layout = require("win_box.layout")
local junctions = require("win_box.junctions")
local M = {}
local overlays = {}
local pending_options
local drawing = false
local adjusting = false

function M.set_adjusting(value)
  if adjusting == value then return false end
  adjusting = value
  return true
end

local function add(ranges, axis, start, stop, cell)
  if start < stop then
    ranges[#ranges + 1] = { axis = axis, start = start, stop = stop, cell = cell }
  end
end

local function blank_separator(win)
  return vim.wo[win].statusline:match("^%s*%%=%s*$") ~= nil
end

local function boxes(windows, horizontal)
  local result = {}
  for _, win in ipairs(windows) do
    local box = layout.rect(win)
    box.horizontal = horizontal == true or (horizontal == "blank" and blank_separator(win))
    box.status = vim.fn.getwininfo(win)[1].status_height
    result[win] = box
  end
  return result
end

local function pair(ranges, a, b)
  local top, bottom = math.max(a.top, b.top), math.min(a.bottom, b.bottom)
  if a.right + 1 == b.left then
    add(ranges, "v", top, bottom, a.right)
  elseif b.right + 1 == a.left then
    add(ranges, "v", top, bottom, b.right)
  end
  local left, right = math.max(a.left, b.left), math.min(a.right, b.right)
  if a.bottom + 1 == b.top and a.horizontal then
    add(ranges, "h", left, right, a.bottom)
  elseif b.bottom + 1 == a.top and b.horizontal then
    add(ranges, "h", left, right, b.bottom)
  end
end

local function focused_segments(focused, windows, rects)
  local ranges = {}
  for _, win in ipairs(windows) do
    if win ~= focused then
      pair(ranges, rects[focused], rects[win])
    end
  end
  return ranges
end

function M.segments(focused, windows, horizontal)
  return focused_segments(focused, windows, boxes(windows, horizontal))
end

local function junction_cells(active, windows, rects)
  local all = {}
  for i = 1, #windows do
    for j = i + 1, #windows do
      pair(all, rects[windows[i]], rects[windows[j]])
    end
  end
  return junctions.cells(active, all, function(row, col)
    -- Never paint a buffer, winbar, or text-bearing statusline cell.
    for _, rect in pairs(rects) do
      if col >= rect.left and col < rect.right then
        if row >= rect.top and row < rect.bottom then return false end
        if row == rect.bottom and rect.status > 0 and not rect.horizontal then return false end
      end
    end
    return row >= 0 and col >= 0
  end)
end

local function close_overlays(items)
  for _, win in pairs(items) do
    if vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_close, win, true)
    end
  end
end

function M.clear()
  close_overlays(overlays)
  overlays = {}
end

local function paint(previous, row, col, width, height, char)
  local hl = adjusting and "WinBoxAdjustBoundary" or "WinBoxBoundary"
  local winhighlight = "Normal:" .. hl .. ",NormalNC:" .. hl
  local key = table.concat({ vim.api.nvim_get_current_tabpage(), row, col, width, height, char }, ":")
  local win = previous[key]
  if win and vim.api.nvim_win_is_valid(win) then
    -- Switching adjust mode only changes the highlight, not the visible grid.
    previous[key], overlays[key] = nil, win
    if vim.wo[win].winhighlight ~= winhighlight then
      vim.wo[win].winhighlight = winhighlight
    end
    return
  end
  if overlays[key] then return end

  local lines = {}
  local line = char:rep(width)
  for i = 1, height do lines[i] = line end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local ok, new_win = pcall(vim.api.nvim_open_win, buf, false, {
    relative = "editor",
    row = row,
    col = col,
    width = width,
    height = #lines,
    border = "none", -- Separator cells must not inherit the global float frame.
    style = "minimal",
    focusable = false,
    mouse = false,
    zindex = 1,
    noautocmd = true,
  })
  if ok then
    overlays[key] = new_win
    vim.wo[new_win].winhighlight = winhighlight
  else
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end
end

local function draw(options, previous)
  local wins = layout.windows()
  local active = vim.api.nvim_get_current_win()
  if not options.boundary or not vim.tbl_contains(wins, active) or #wins < 2
    or vim.tbl_contains(options.ignore_filetypes, vim.bo.filetype) then
    return
  end
  local fill = vim.opt.fillchars:get()
  -- Paint native horizontal separators, or an explicitly empty statusline
  -- in the no-final-statusline layout. Leave content-bearing lines untouched.
  local horizontal = vim.o.laststatus == 3 or (vim.o.laststatus == 0 and "blank")
  local rects = boxes(wins, horizontal)
  local ranges = focused_segments(active, wins, rects)
  for _, range in ipairs(ranges) do
    local vertical = range.axis == "v"
    local length = range.stop - range.start
    local char = vertical and "┃" or "━"
    if vim.fn.strdisplaywidth(char) ~= 1 then
      local fallback = fill[vertical and "vert" or "horiz"]
      char = fallback and vim.fn.strdisplaywidth(fallback) == 1 and fallback or (vertical and "|" or "-")
    end
    paint(previous, vertical and range.start or range.cell, vertical and range.cell or range.start,
      vertical and 1 or length, vertical and length or 1, char)
  end
  if horizontal then
    for _, cell in ipairs(junction_cells(ranges, wins, rects)) do
      paint(previous, cell.row, cell.col, 1, 1, cell.char)
    end
  end
end

function M.draw(options)
  drawing = true
  local previous = overlays
  overlays = {}
  local ok, err = pcall(draw, options, previous)
  close_overlays(previous)
  drawing = false
  if not ok then
    vim.notify("win-box boundary: " .. tostring(err), vim.log.levels.WARN)
  end
end

function M.schedule(options)
  if drawing then return end
  local pending = pending_options ~= nil
  pending_options = options
  if not pending then
    vim.schedule(function()
      local latest = pending_options
      pending_options = nil
      M.draw(latest)
      -- getcharstr() can process scheduled updates without painting the new
      -- grids until the next key. Flush them while resize mode is waiting.
      if adjusting then vim.cmd.redraw() end
    end)
  end
end

return M
