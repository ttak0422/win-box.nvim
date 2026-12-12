-- Run from the repository root: nvim --headless -u NONE -i NONE -l tests/smoke.lua
vim.opt.runtimepath:prepend(vim.fn.getcwd())
local wb = require("win_box")
local layout = require("win_box.layout")
local boundary = require("win_box.boundary")
local api = vim.api
local function win()
  return api.nvim_get_current_win()
end
local function keys(s)
  api.nvim_feedkeys(api.nvim_replace_termcodes(s, true, false, true), "n", false)
end
local old = vim.fn.maparg("<C-w>p", "n")
wb.setup({ highlights = { boundary = { fg = "#abcdef" }, picker = "Visual" } })
assert(vim.fn.maparg("<C-w>p", "n") == old, "setup must not touch maps")
assert(api.nvim_get_hl(0, { name = "WinBoxBoundary" }).fg == 0xabcdef)
assert(api.nvim_get_hl(0, { name = "WinBoxPicker", link = true }).link == "Visual")

vim.o.splitright = true
local left = win()
local left_buf = api.nvim_get_current_buf()
vim.cmd.vnew()
local right = win()
local right_buf = api.nvim_get_current_buf()
assert(wb.focus("left") and win() == left)
local size = api.nvim_win_get_width(left)
assert(wb.resize("right", 4))
assert(api.nvim_win_get_width(left) == size + 4)
local resize_baseline = layout.snapshot()
local resize_tree = vim.fn.winlayout()
keys("llq") -- Cancel restores the original dimensions.
assert(not wb.adjust())
assert(win() == left and vim.deep_equal(layout.snapshot(), resize_baseline))
assert(vim.deep_equal(vim.fn.winlayout(), resize_tree))
keys("el<CR>") -- Former cycle key is ignored; direction still resizes.
assert(wb.adjust() and win() == left)
assert(api.nvim_win_get_width(left) == resize_baseline[left].width + 1)
assert(vim.deep_equal(vim.fn.winlayout(), resize_tree))

assert(wb.swap_windows(right))
assert(layout.rect(left).left > layout.rect(right).left and win() == left)
assert(wb.swap_windows(right))
assert(layout.rect(left).left < layout.rect(right).left and win() == left)
assert(wb.swap_buffers("right"))
assert(api.nvim_win_get_buf(left) == right_buf and api.nvim_win_get_buf(right) == left_buf)
assert(wb.swap_buffers(right))
assert(api.nvim_win_get_buf(left) == left_buf and api.nvim_win_get_buf(right) == right_buf)
keys("s")
assert(wb.pick() == right and win() == right)
keys("<Esc>")
assert(wb.pick() == nil and win() == right)
assert(wb.move("left"))
assert(win() == right and layout.rect(right).left < layout.rect(left).left)
assert(wb.move("right"))
assert(win() == right and layout.rect(right).left > layout.rect(left).left)
api.nvim_set_current_win(left)
local segments = boundary.segments(left, layout.windows(), false)
assert(#segments == 1 and segments[1].axis == "v", vim.inspect(segments))
boundary.draw({ boundary = true, ignore_filetypes = {} })
local overlays = #api.nvim_tabpage_list_wins(0) - #layout.windows()
assert(overlays == 1)
vim.wait(40, function() return false end)
assert(#api.nvim_tabpage_list_wins(0) == #layout.windows() + overlays, "boundary churn")
boundary.clear()

-- Mixed split: focus a short upper pane and ensure no full-height border.
api.nvim_set_current_win(left)
vim.o.splitbelow = true
vim.cmd.new()
local bottom_left = win()
local top_left = left
local mixed = boundary.segments(top_left, layout.windows(), true)
assert(#mixed > 0)
local expected = layout.rect(top_left)
for _, segment in ipairs(mixed) do
  if segment.axis == "v" then
    assert(segment.start >= expected.top and segment.stop <= expected.bottom)
  end
end
assert(vim.tbl_contains(layout.windows(), bottom_left))
-- Cross-group swap moves window IDs and their local options, not just buffers.
api.nvim_set_current_win(top_left)
vim.wo[top_left].winbar = "WINBOX_HUD"
vim.wo[top_left].cursorline = true
vim.wo[right].cursorline = false
local before_swap = { layout.rect(top_left), layout.rect(right) }
local old_ignore = vim.o.eventignore
local before_tree = vim.fn.winlayout()
local first_buffer, second_buffer = api.nvim_win_get_buf(top_left), api.nvim_win_get_buf(right)
assert(wb.swap(right))
assert(win() == top_left)
assert(api.nvim_win_get_buf(top_left) == first_buffer and api.nvim_win_get_buf(right) == second_buffer)
assert(vim.wo[top_left].winbar == "WINBOX_HUD" and vim.wo[top_left].cursorline and not vim.wo[right].cursorline)
assert(vim.deep_equal(layout.rect(top_left), before_swap[2]))
assert(vim.deep_equal(layout.rect(right), before_swap[1]))
assert(vim.o.eventignore == old_ignore)
assert(wb.swap(right) and vim.deep_equal(vim.fn.winlayout(), before_tree))

-- A rejected creation or move does not degrade into a buffer-only swap or
-- leave temporary windows/options behind.
local function reject_second(method)
  local original, attempts = api[method], 0
  api[method] = function(...)
    attempts = attempts + 1
    if attempts == 2 then error("fixture: reject the second " .. method) end
    return original(...)
  end
  local swapped = wb.swap(right)
  api[method] = original
  assert(attempts >= 2 and not swapped)
  assert(vim.deep_equal(vim.fn.winlayout(), before_tree) and win() == top_left)
  assert(vim.o.eventignore == old_ignore)
  assert(api.nvim_win_get_buf(top_left) == first_buffer and api.nvim_win_get_buf(right) == second_buffer)
end
reject_second("nvim_open_win")
reject_second("nvim_win_set_config")

vim.o.laststatus = 0
vim.wo[top_left].statusline = "%="
local blank = boundary.segments(top_left, layout.windows(), "blank")
assert(vim.iter(blank):any(function(edge) return edge.axis == "h" end))
vim.wo[top_left].statusline = "STATUSLINE_HAS_CONTENT"
local content = boundary.segments(top_left, layout.windows(), "blank")
assert(vim.iter(content):all(function(edge) return edge.axis ~= "h" end))
-- Modal overrides do not affect global or buffer-local mappings.
vim.keymap.set("n", "x", function() error("external map was run") end)
vim.keymap.set("n", "a", "b", { buffer = api.nvim_get_current_buf() })
local global_maps = api.nvim_get_keymap("n")
local current_buf = api.nvim_get_current_buf()
local local_maps = api.nvim_buf_get_keymap(current_buf, "n")
wb.setup({ keys = {
  adjust = { left = false, right = "a", confirm = "!", cancel = "x" },
  picker = { labels = { "u", "v", "w" }, cancel = "p" },
} })
assert(vim.deep_equal(api.nvim_get_keymap("n"), global_maps))
assert(vim.deep_equal(api.nvim_buf_get_keymap(current_buf, "n"), local_maps))
local custom_base = layout.snapshot()
keys("aax")
assert(not wb.adjust() and vim.deep_equal(layout.snapshot(), custom_base))
keys("h<Left>l<Right>!") -- disabled left, replaced right, and removed fallback aliases
assert(wb.adjust() and vim.deep_equal(layout.snapshot(), custom_base))
keys("a!")
assert(wb.adjust() and win() == top_left)
assert(api.nvim_win_get_width(top_left) == custom_base[top_left].width + 1)
assert(wb.focus("right") and win() == right)
keys("p")
assert(not wb.pick() and win() == right)
keys("u")
assert(wb.pick() == layout.windows()[1])
assert(vim.deep_equal(api.nvim_get_keymap("n"), global_maps))
assert(vim.deep_equal(api.nvim_buf_get_keymap(current_buf, "n"), local_maps))

wb.setup({ keys = { adjust = { confirm = false }, picker = { labels = false } } })
assert(not wb.pick() and not wb.swap())
local disabled = layout.snapshot()
keys("q")
assert(not wb.adjust() and vim.deep_equal(layout.snapshot(), disabled))
assert(not pcall(wb.setup, { keys = { adjust = { confirm = false, cancel = false } } }))
assert(not pcall(wb.setup, { keys = { adjust = { left = "jj" } } }))
assert(not pcall(wb.setup, { keys = { adjust = { left = "j" } } }))
-- The original four-way split breaks out beside its enclosing group.
vim.cmd.tabnew()
wb.setup({ boundary = false })
vim.o.equalalways = false
local license = win()
vim.cmd("rightbelow vnew")
local lower = win()
vim.cmd("leftabove new")
local readme = win()
vim.cmd("rightbelow vnew")
local upper_right = win()
api.nvim_set_current_win(readme)
local readme_buf = api.nvim_win_get_buf(readme)
assert(wb.move("left") and win() == readme)
local expected_move = { "row", {
  { "leaf", license },
  { "leaf", readme },
  { "col", { { "leaf", upper_right }, { "leaf", lower } } },
} }
assert(vim.deep_equal(vim.fn.winlayout(), expected_move), vim.inspect(vim.fn.winlayout()))
assert(api.nvim_win_get_buf(readme) == readme_buf)

-- Edge moves reorient either axis. With a neighbor, the earlier
-- four-pane test still exercises exchange, not reorientation.
local function check_edge_move(direction, axis, make_splits, first)
  vim.cmd.tabnew()
  local moving, others = make_splits()
  api.nvim_set_current_win(moving)
  local buf = api.nvim_win_get_buf(moving)
  vim.wo[moving].cursorline = true
  local expected_leaves = vim.tbl_map(function(id) return { "leaf", id } end, others)
  table.insert(expected_leaves, first and 1 or #expected_leaves + 1, { "leaf", moving })
  local expected_layout = { axis, expected_leaves }
  assert(wb.move(direction) and win() == moving, direction)
  assert(vim.deep_equal(vim.fn.winlayout(), expected_layout), vim.inspect(vim.fn.winlayout()))
  assert(api.nvim_win_get_buf(moving) == buf and vim.wo[moving].cursorline)
  assert(not wb.move(direction) and win() == moving, direction)
end

for _, dir in ipairs({ "left", "right" }) do
  check_edge_move(dir, "row", function()
    local upper = win()
    vim.cmd("rightbelow new")
    return upper, { win() }
  end, dir == "left")
end
for _, dir in ipairs({ "up", "down" }) do
  check_edge_move(dir, "col", function()
    local l = win()
    vim.cmd("rightbelow vnew")
    return l, { win() }
  end, dir == "up")
end

-- Screenshot geometry: [README | LICENSE] above another LICENSE.
-- The old one-step move keeps the other two panes stacked.
vim.cmd.tabnew()
local moving = win()
vim.cmd("rightbelow new")
local lower_pane = win()
api.nvim_set_current_win(moving)
vim.cmd("rightbelow vnew")
local other = win()
api.nvim_set_current_win(moving)
assert(wb.move("left") and win() == moving)
assert(vim.deep_equal(vim.fn.winlayout(), { "row", {
  { "leaf", moving }, { "col", { { "leaf", other }, { "leaf", lower_pane } } },
} }))

-- Moving along a three-pane group inserts into the neighbor's column.
vim.cmd.tabnew()
local a = win()
vim.cmd("rightbelow vnew")
local b = win()
vim.cmd("rightbelow vnew")
local c = win()
api.nvim_set_current_win(b)
assert(wb.move("left") and win() == b)
assert(vim.deep_equal(vim.fn.winlayout(), { "row", {
  { "col", { { "leaf", b }, { "leaf", a } } }, { "leaf", c },
} }))

-- A center split has distinct boundaries on all four sides. Moving one
-- boundary must leave the opposite boundary and focus alone.
vim.cmd.tabnew()
wb.setup({ boundary = false, keep_ratio = false })
vim.o.equalalways = false
vim.o.laststatus = 3
local side_left = win()
vim.cmd("rightbelow vnew")
local center = win()
vim.cmd("rightbelow vnew")
local side_right = win()
api.nvim_set_current_win(center)
vim.cmd("aboveleft new")
local side_top = win()
api.nvim_set_current_win(center)
vim.cmd("belowright new")
local side_bottom = win()
api.nvim_set_current_win(center)
vim.cmd("wincmd =")
local middle = layout.rect(center)
for _, edge in ipairs({
  { "h", "left", -1 },
  { "j", "bottom", 1 },
  { "k", "top", -1 },
  { "l", "right", 1 },
}) do
  local key, field, delta = unpack(edge)
  local grown = vim.deepcopy(middle)
  grown[field] = grown[field] + delta
  keys(key .. "<CR>")
  assert(wb.adjust() and win() == center)
  assert(vim.deep_equal(layout.rect(center), grown), key .. " must grow its own edge")
  keys(key:upper() .. "<CR>")
  assert(wb.adjust() and win() == center)
  assert(vim.deep_equal(layout.rect(center), middle), key:upper() .. " must shrink the same edge")
end
keys("hJKlq")
local original = layout.snapshot()
assert(not wb.adjust() and win() == center)
assert(vim.deep_equal(layout.snapshot(), original), "cancel must restore every resized edge")

for _, item in ipairs({
  { side_left, "left", "h" }, { side_right, "right", "l" },
  { side_top, "up", "k" }, { side_bottom, "down", "j" },
}) do
  api.nvim_set_current_win(item[1])
  local before = layout.snapshot()
  local cmdheight = vim.o.cmdheight
  assert(not wb.resize(item[2], 3) and not wb.resize(item[2], -3))
  keys(item[3] .. item[3]:upper() .. "<CR>")
  assert(wb.adjust() and vim.deep_equal(layout.snapshot(), before))
  assert(vim.o.cmdheight == cmdheight, "outer edge must not move the command area")
end
api.nvim_set_current_win(center)
vim.wo[center].winfixwidth = true
assert(not wb.resize("left") and not wb.resize("right", -1))
assert(vim.deep_equal(layout.rect(center), middle))
vim.wo[center].winfixwidth = false
wb.setup({ boundary = false, keys = { adjust = { shrink_left = "A", shrink_right = false } } })
keys("HL<CR>")
assert(wb.adjust() and vim.deep_equal(layout.rect(center), middle))
keys("A<CR>")
assert(wb.adjust() and layout.rect(center).left == middle.left + 1)

-- Native separator drags can consume room from uninvolved siblings if the
-- active split (or its enclosing split group) cannot give up any more room.
wb.setup({ boundary = false, keep_ratio = false })
vim.o.winminwidth, vim.o.winwidth = 5, 5
vim.o.winminheight, vim.o.winheight = 2, 2
local function geometry()
  local result = {}
  for _, id in ipairs(layout.windows()) do result[id] = layout.rect(id) end
  return result
end
for _, axis in ipairs({
  { "width", "rightbelow vnew", "right", "L", 5 },
  { "height", "rightbelow new", "down", "J", 2 },
}) do
  local dimension, split, edge, key, minimum = unpack(axis)
  vim.cmd.tabnew()
  local before_win = win()
  vim.cmd(split)
  local constrained = win()
  vim.cmd(split)
  api.nvim_set_current_win(constrained)
  if dimension == "height" then vim.wo[constrained].winbar = "Title" end
  local min_total = minimum + (dimension == "height" and 1 or 0)
  api["nvim_win_set_" .. dimension](constrained, min_total + 2)
  local before_far = layout.rect(before_win)
  assert(wb.resize(edge, -15))
  assert(api["nvim_win_get_" .. dimension](constrained) == min_total)
  assert(vim.deep_equal(layout.rect(before_win), before_far))
  local before = geometry()
  keys(key .. "<CR>")
  assert(wb.adjust() and win() == constrained and vim.deep_equal(geometry(), before))
end

-- A wider active leaf can still be constrained by the adjacent row
-- within its own column. Leave the far sibling unchanged in this case.
vim.cmd.tabnew()
vim.cmd("rightbelow vnew")
local stacked = win()
vim.cmd("rightbelow vnew")
api.nvim_set_current_win(stacked)
vim.cmd("rightbelow new")
local low = win()
vim.cmd("rightbelow vnew")
local low_right = win()
api.nvim_win_set_width(low, 5)
api.nvim_win_set_width(low_right, 5)
api.nvim_set_current_win(stacked)
api.nvim_win_set_width(stacked, 11)
local nested_before = geometry()
assert(not wb.resize("right", -1))
assert(vim.deep_equal(geometry(), nested_before))

print("win-box smoke: maps, colors, pick, adjust, edges, directional moves, swaps and modal key configuration")
