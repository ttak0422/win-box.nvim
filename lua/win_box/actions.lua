local layout = require("win_box.layout")
local picker = require("win_box.picker")
local exchange = require("win_box.exchange")
local keys = require("win_box.keys")
local M = {}
local aliases = { left = "h", down = "j", up = "k", right = "l" }
local opposite = { h = "l", j = "k", k = "j", l = "h" }

local function direction_key(direction)
  return aliases[direction] or direction
end

local function neighbor(win, key)
  if not opposite[key] or not vim.tbl_contains(layout.windows(), win) then
    return nil
  end
  return vim.api.nvim_win_call(win, function()
    local next_win = vim.fn.win_getid(vim.fn.winnr(key))
    return next_win ~= win and next_win or nil
  end)
end

function M.focus(direction)
  local target = neighbor(vim.api.nvim_get_current_win(), direction_key(direction))
  if target then
    vim.api.nvim_set_current_win(target)
    return true
  end
  return false
end

local function shrink_room(win, horizontal, leading)
  local split_axis = horizontal and "row" or "col"
  local floor = horizontal and vim.o.winminwidth or vim.o.winminheight
  local function capacity(node)
    if node[1] == "leaf" then
      local id = node[2]
      local info = vim.fn.getwininfo(id)[1]
      -- Height here is the text area, excluding the winbar.
      local size = horizontal and info.width or info.height
      return math.max(0, size - math.max(floor, id == win and 1 or 0))
    end
    local parallel = node[1] == split_axis
    local room = parallel and 0 or math.huge
    for _, child in ipairs(node[2]) do
      local available = capacity(child)
      room = parallel and (room + available) or math.min(room, available)
    end
    return room
  end

  local function find(node)
    if node[1] == "leaf" then
      if node[2] == win then return capacity(node), false end
      return
    end
    for i, child in ipairs(node[2]) do
      local room, found_edge = find(child)
      if room ~= nil then
        if found_edge then return room, true end
        if node[1] == split_axis and ((leading and i > 1) or (not leading and i < #node[2])) then
          return room, true
        end
        return math.min(room, capacity(node)), false
      end
    end
  end
  local room, found_edge = find(vim.fn.winlayout())
  return found_edge and room or 0
end

function M.resize(direction, amount)
  local key = direction_key(direction)
  if not opposite[key] then return false end
  local win = vim.api.nvim_get_current_win()
  local other = neighbor(win, key)
  if not other then return false end

  local horizontal = key == "h" or key == "l"
  local axis = horizontal and "width" or "height"
  if vim.wo[win]["winfix" .. axis] then return false end

  -- Vim drags the right or bottom edge of the owner. For the left/top
  -- edge, that owner is the neighbor; don't resize the opposite edge.
  local leading = key == "h" or key == "k"
  local owner = leading and other or win
  local drag = horizontal and vim.fn.win_move_separator or vim.fn.win_move_statusline
  local get = vim.api["nvim_win_get_" .. axis]
  local size = get(win)
  amount = amount or 1
  if amount < 0 then
    -- A native inward drag can take space from siblings on the far side
    -- once this split group reaches its minimum. Stop before that happens.
    amount = -math.min(-amount, shrink_room(win, horizontal, leading))
  end
  local offset = amount * (leading and -1 or 1)
  if offset == 0 then return false end
  local ok = pcall(drag, owner, offset)
  return ok and get(win) ~= size
end

local function swap_target(win, other)
  if type(other) == "string" then
    return neighbor(win, direction_key(other))
  end
  return other or picker.pick(false, win)
end

function M.swap_buffers(other)
  local win = vim.api.nvim_get_current_win()
  other = swap_target(win, other)
  local wins = layout.windows()
  if other == win or not vim.tbl_contains(wins, win) or not vim.tbl_contains(wins, other) then
    return false
  end
  local a, b = vim.api.nvim_win_get_buf(win), vim.api.nvim_win_get_buf(other)
  if vim.wo[win].winfixbuf or vim.wo[other].winfixbuf
      or a == b or vim.bo[a].bufhidden == "wipe" or vim.bo[b].bufhidden == "wipe"
      or vim.bo[a].bufhidden == "delete" or vim.bo[b].bufhidden == "delete"
      or vim.bo[a].bufhidden == "unload" or vim.bo[b].bufhidden == "unload" then
    return false
  end
  local av = vim.api.nvim_win_call(win, vim.fn.winsaveview)
  local bv = vim.api.nvim_win_call(other, vim.fn.winsaveview)
  local ok = pcall(function()
    vim.api.nvim_win_set_buf(win, b)
    vim.api.nvim_win_set_buf(other, a)
    assert(vim.api.nvim_win_get_buf(win) == b and vim.api.nvim_win_get_buf(other) == a)
    vim.api.nvim_win_call(win, function() vim.fn.winrestview(bv) end)
    vim.api.nvim_win_call(other, function() vim.fn.winrestview(av) end)
  end)
  if not ok then
    pcall(vim.api.nvim_win_set_buf, win, a)
    pcall(vim.api.nvim_win_set_buf, other, b)
  end
  return ok
end

function M.swap_windows(other)
  local win = vim.api.nvim_get_current_win()
  other = swap_target(win, other)
  return other ~= nil and exchange.swap(win, other)
end

function M.move(direction)
  local win = vim.api.nvim_get_current_win()
  local key = direction_key(direction)
  if not opposite[key] or not vim.tbl_contains(layout.windows(), win) then return false end
  return require("win_box.shift").move(win, key, layout.windows())
end

function M.adjust(redraw)
  local origin = vim.api.nvim_get_current_win()
  if not vim.tbl_contains(layout.windows(), origin) or #layout.windows() < 2 then
    return false
  end
  local dimensions = layout.snapshot()
  local restore = vim.fn.winrestcmd()
  local bindings = keys.current.adjust
  local ok, accepted = pcall(function()
    while true do
      -- Use only the non-focusable separator accent for feedback. UI2 can
      -- turn a command-line echo into a window that consumes Enter.
      redraw()
      local action = bindings[vim.fn.keytrans(vim.fn.getcharstr())]
      if action == "confirm" then
        return true
      elseif action == "cancel" then
        return false
      elseif action then
        local shrink = action:match("^shrink_(.+)$")
        M.resize(shrink or action, shrink and -1 or 1)
      end
    end
  end)
  if not (ok and accepted) then
    if vim.api.nvim_win_is_valid(origin) then
      vim.api.nvim_set_current_win(origin)
    end
    if #vim.tbl_keys(dimensions) == #layout.windows()
      and vim.iter(layout.windows()):all(function(win) return dimensions[win] ~= nil end) then
      if not pcall(vim.cmd, restore) then
        layout.restore_dimensions(dimensions)
      end
    end
  end
  return ok and accepted == true
end

return M
