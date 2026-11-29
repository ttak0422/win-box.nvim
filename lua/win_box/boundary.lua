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

function M.highlight()
  return adjusting and "WinBoxAdjustBoundary" or "WinBoxBoundary"
end

local function add(ranges, axis, start, stop, cell)
  if start < stop then
    ranges[#ranges + 1] = { axis = axis, start = start, stop = stop, cell = cell }
  end
end

local function blank_separator(win)
  return vim.wo[win].statusline:match("^%s*%%=%s*$") ~= nil
end

local function boxes(windows, horizontal, managed_winbar)
  local result = {}
  for _, win in ipairs(windows) do
    local box = layout.rect(win)
    box.horizontal = horizontal == true or (horizontal == "blank" and blank_separator(win))
    local info = vim.fn.getwininfo(win)[1]
    box.status = info.status_height
    box.winbar = managed_winbar and info.winbar == 1 and managed_winbar(win)
    result[win] = box
  end
  return result
end

local function pair(ranges, a, b, covered)
  local top, bottom = math.max(a.top, b.top), math.min(a.bottom, b.bottom)
  if a.right + 1 == b.left then
    add(ranges, "v", top, bottom, a.right)
  elseif b.right + 1 == a.left then
    add(ranges, "v", top, bottom, b.right)
  end
  local left, right = math.max(a.left, b.left), math.min(a.right, b.right)
  if a.bottom + 1 == b.top and a.horizontal then
    add(b.winbar and covered or ranges, "h", left, right, a.bottom)
  elseif b.bottom + 1 == a.top and b.horizontal then
    add(a.winbar and covered or ranges, "h", left, right, b.bottom)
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

local function separator_cell(rects, row, col)
  -- Never paint a buffer, winbar, or text-bearing statusline cell.
  for _, rect in pairs(rects) do
    if col >= rect.left and col < rect.right then
      if row >= rect.top and row < rect.bottom then return false end
      if row == rect.bottom and rect.status > 0 and not rect.horizontal then return false end
    end
  end
  return row >= 0 and row < vim.o.lines and col >= 0 and col < vim.o.columns
end

local function shared_ranges(wins, rects, focused)
  local all, active, covered = {}, {}, {}
  for i = 1, #wins do
    for j = i + 1, #wins do
      local a, b = wins[i], wins[j]
      pair(all, rects[a], rects[b], covered)
      if a == focused or b == focused then pair(active, rects[a], rects[b], {}) end
    end
  end
  return active, all, covered
end

function M.clear()
  for _, item in ipairs(overlays) do
    if vim.api.nvim_win_is_valid(item.win) then
      pcall(vim.api.nvim_win_close, item.win, true)
    end
  end
  overlays = {}
end

local function paint(row, col, width, lines, highlight)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local ok, win = pcall(vim.api.nvim_open_win, buf, false, {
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
    -- Both immediate and scheduled redraws use the current adjustment state.
    local hl = highlight or M.highlight()
    vim.wo[win].winhighlight = "Normal:" .. hl .. ",NormalNC:" .. hl
    overlays[#overlays + 1] = { win = win }
  else
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end
end

-- A winbar already occupies a native row. Join its ends in the separator
-- column, not on a neighbor's text, and hide only redundant separator cells.
local function paint_winbar_joins(active, all, covered, rects, focused)
  local points = {}
  local function edge_points(row, left, right, straight)
    for _, col in ipairs({ left - 1, right }) do
      local key = row .. ":" .. col
      if separator_cell(rects, row, col) then
        points[key] = { row = row, col = col, straight = straight or (points[key] or {}).straight }
      end
    end
  end
  for _, range in ipairs(covered) do
    local width = range.stop - range.start
    paint(range.cell, range.start, width, { (" "):rep(width) }, "Normal")
    edge_points(range.cell, range.start, range.stop, true)
  end
  for win, rect in pairs(rects) do
    if rect.winbar then
      add(all, "h", rect.left, rect.right, rect.top)
      if win == focused then add(active, "h", rect.left, rect.right, rect.top) end
      edge_points(rect.top, rect.left, rect.right)
    end
  end
  -- Suppressing the old horizontal row can leave a one-cell hole in a
  -- vertical seam. Bridge it before calculating the winbar's adjacent joins.
  for _, point in pairs(points) do
    if point.straight then
      local connects, accent = junctions.vertical_bridge(active, all, point.row, point.col)
      if connects then
        add(all, "v", point.row, point.row + 1, point.col)
        if accent then add(active, "v", point.row, point.row + 1, point.col) end
      end
    end
  end
  for _, point in pairs(points) do
    local char, accent = junctions.glyph(active, all, point.row, point.col, point.straight)
    if char then
      paint(point.row, point.col, 1, { char }, accent and M.highlight() or "WinSeparator")
    end
  end
end

local function draw(options)
  M.clear()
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
  local winbar = options.boundary_mode == "winbar" and require("win_box.winbar")
  local rects = boxes(wins, horizontal, winbar and winbar.manages)
  local ranges, all, covered
  if winbar or horizontal then
    ranges, all, covered = shared_ranges(wins, rects, active)
  else
    ranges = focused_segments(active, wins, rects)
  end
  for _, range in ipairs(ranges) do
    local vertical = range.axis == "v"
    local length = range.stop - range.start
    local char = vertical and "┃" or "━"
    if vim.fn.strdisplaywidth(char) ~= 1 then
      local fallback = fill[vertical and "vert" or "horiz"]
      char = fallback and vim.fn.strdisplaywidth(fallback) == 1 and fallback or (vertical and "|" or "-")
    end
    local lines = {}
    for i = 1, vertical and length or 1 do
      lines[i] = vertical and char or char:rep(length)
    end
    paint(vertical and range.start or range.cell, vertical and range.cell or range.start,
      vertical and 1 or length, lines)
  end
  if horizontal then
    for _, cell in ipairs(junctions.cells(ranges, all, function(row, col)
      return separator_cell(rects, row, col)
    end)) do
      paint(cell.row, cell.col, 1, { cell.char })
    end
  end
  if winbar then
    paint_winbar_joins(ranges, all, covered, rects, active)
  end
end

function M.draw(options)
  drawing = true
  local ok, err = pcall(draw, options)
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
    end)
  end
end

return M
