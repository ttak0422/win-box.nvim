"""Run with Python 3 + msgpack from the repository root."""
import os
import subprocess

import msgpack


p = subprocess.Popen(
    ["nvim", "--headless", "--embed", "-n", "-u", "NONE", "-i", "NONE"],
    stdin=subprocess.PIPE, stdout=subprocess.PIPE,
)
reader = msgpack.Unpacker(raw=False)
sequence = 0
redraws = []


def rpc(method, args):
    global sequence
    sequence += 1
    p.stdin.write(msgpack.packb([0, sequence, method, args], use_bin_type=True))
    p.stdin.flush()
    while True:
        for reply in reader:
            if reply[0] == 2 and reply[1] == "redraw":
                redraws.extend(reply[2])
            if reply[0] == 1 and reply[1] == sequence:
                if reply[2]:
                    raise AssertionError(reply[2])
                return reply[3]
        chunk = os.read(p.stdout.fileno(), 65536)
        if not chunk:
            raise RuntimeError("Neovim exited")
        reader.feed(chunk)


def lua(code, *args):
    return rpc("nvim_exec_lua", [code, list(args)])


def tick():
    lua("vim.wait(40, function() return false end)")


def resize(width, height=32):
    rpc("nvim_ui_try_resize", [width, height])
    tick()


try:
    rpc("nvim_ui_attach", [99, 32, {"rgb": True, "ext_linegrid": True, "ext_multigrid": True}])
    lua("""
      vim.opt.runtimepath:prepend(vim.fn.getcwd())
      require("win_box").setup()
      vim.o.laststatus = 3
      vim.o.splitright = true
      vim.o.splitbelow = true
      _G.left = vim.api.nvim_get_current_win()
      vim.cmd.vnew()
      _G.right = vim.api.nvim_get_current_win()
      vim.api.nvim_win_set_width(left, 30)
      require("win_box.ratio").remember()
    """)
    tick()
    resize(121, 36)
    assert lua("return vim.o.columns") == 121
    assert lua("return vim.api.nvim_win_get_width(left)") == 37
    resize(99)
    assert lua("return vim.api.nvim_win_get_width(left)") == 30
    lua("vim.wo[left].winfixwidth = true; require('win_box.ratio').remember()")
    resize(151)
    assert lua("return vim.api.nvim_win_get_width(left)") == 30
    lua("""
      vim.wo[left].winfixwidth = false
      vim.api.nvim_set_current_win(left)
      vim.cmd.new()
      _G.bottom = vim.api.nvim_get_current_win()
      vim.api.nvim_set_current_win(left)
      require("win_box.ratio").remember()
    """)
    tick()
    # Mixed layouts should color both shared edges of the short active pane;
    # at least one floating grid also proves that multigrid saw the overlay.
    assert lua("""
      local ranges = require('win_box.boundary').segments(
        left, require('win_box.layout').windows(), true
      )
      return vim.iter(ranges):any(function(r) return r.axis == 'h' end)
        and vim.iter(ranges):any(function(r) return r.axis == 'v' end)
    """)
    assert any(event[0] == "win_float_pos" for event in redraws)
    # In a T split, each accent owns only the cells of one shared separator.
    # The global float border must not add any extra cells around accents.
    def check_accents(vert, horiz, ambi, expected_vert, expected_horiz, expected_join):
        redraws.clear()
        accents = lua("""
          vim.o.winborder = "single"
          vim.opt.fillchars:append({ vert = VERT, horiz = HORIZ })
          vim.o.ambiwidth = AMBI
          require("win_box.boundary").draw({ boundary = true, ignore_filetypes = {} })
          vim.cmd.redraw()
          local result = {}
          local box = require("win_box.layout").rect(left)
          for _, id in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            local conf = vim.api.nvim_win_get_config(id)
            if conf.zindex == 1 then
              local at_join = conf.row <= box.bottom and conf.row + conf.height > box.bottom
                and conf.col <= box.right and conf.col + conf.width > box.right
              if at_join then
                assert(conf.width == 1 and conf.height == 1, "oversized T junction")
              end
              result[#result + 1] = { id, conf.width, conf.height, at_join }
            end
          end
          return result
        """.replace("VERT", repr(vert)).replace("HORIZ", repr(horiz)).replace("AMBI", repr(ambi)))
        assert len(accents) == 3 and all(min(w, h) == 1 for _, w, h, _ in accents), accents
        assert sum(at_join for _, _, _, at_join in accents) == 1, accents
        tick()
        grid_by_win, sizes, painted = {}, {}, {}
        for event in redraws:
            if event[0] == "win_float_pos":
                for values in event[1:]:
                    handle = values[1]
                    if isinstance(handle, msgpack.ExtType):
                        handle = msgpack.unpackb(handle.data)
                    grid_by_win[handle] = values[0]
            elif event[0] == "grid_resize":
                for grid, width, height in event[1:]:
                    sizes[grid] = (width, height)
            elif event[0] == "grid_line":
                for row in event[1:]:
                    painted.setdefault(row[0], set()).update(cell[0] for cell in row[3])
        for win, width, height, at_join in accents:
            grid = grid_by_win[win]
            assert sizes[grid] == (width, height), ("accent inherited frame", sizes[grid], width, height)
            glyph = expected_join if at_join else (expected_vert if width == 1 else expected_horiz)
            assert glyph in painted[grid] and painted[grid] <= {glyph, " "}, painted[grid]

    check_accents("\u2502", "\u2500", "single", "\u2503", "\u2501", "\u2529")
    assert lua("return {vim.opt.fillchars:get().vert, vim.opt.fillchars:get().horiz}") == ["\u2502", "\u2500"]
    check_accents("|", "-", "double", "|", "-", "+")
    lua("vim.o.ambiwidth = 'single'")
    resize(101)
    dims = lua("return {vim.api.nvim_win_get_width(left), vim.api.nvim_win_get_width(bottom)}")
    assert dims[0] == dims[1] and abs(dims[0] - 20) <= 1, dims

    lua("""
      _G.first_tab = vim.api.nvim_get_current_tabpage()
      vim.cmd.tabnew()
      _G.tab2_left = vim.api.nvim_get_current_win()
      vim.cmd.vnew()
      vim.api.nvim_win_set_width(tab2_left, 60)
      require("win_box.ratio").remember()
    """)
    tick()
    resize(131)
    assert lua("return vim.api.nvim_win_get_width(tab2_left)") == 78
    lua("vim.api.nvim_set_current_tabpage(first_tab)")
    tick()
    assert abs(lua("return vim.api.nvim_win_get_width(left)") - 26) <= 1
    def horizontal_overlays():
        return lua("""
          local count = 0
          for _, id in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            local config = vim.api.nvim_win_get_config(id)
            if config.relative == "editor" and config.zindex == 1
              and config.height == 1 and config.width > 1 then
              assert(config.row == require('win_box.layout').rect(left).bottom)
              count = count + 1
            end
          end
          return count
        """)

    lua("""
      vim.api.nvim_set_current_win(left)
      vim.o.laststatus = 0
      vim.o.statusline = "%="
      vim.wo[left].winbar = "WINBOX_HUD_GUARD"
      require("win_box").setup()
    """)
    tick()
    assert horizontal_overlays() == 1
    assert lua("return vim.wo[left].winbar") == "WINBOX_HUD_GUARD"
    lua("""
      vim.wo[left].statusline = "WINBOX_STATUS_GUARD"
      require("win_box").setup()
    """)
    tick()
    assert horizontal_overlays() == 0
    # Highlight IDs outlive independent redraw batches.
    fg_by_attr = {}
    # Check the separator cells sent to a UI while adjust is waiting for keys.
    def check_resize_boundary(exit_key, enabled=True, ignored=False):
        redraws.clear()
        result = lua("""
          local wb, api = require("win_box"), vim.api
          local boundary, layout = require("win_box.boundary"), require("win_box.layout")
          local enabled, ignored, exit_key = ...
          vim.wo[left].statusline = "%="
          vim.wo[left].winbar = "WINBOX_RESIZE_HUD"
          vim.bo.filetype = ignored and "TelescopePrompt" or ""
          wb.setup({ boundary = enabled, highlights = {
            boundary = { fg = "#126598" }, adjust_boundary = { fg = "#fa8013", bold = true },
          } })
          local function check(group)
            local col, count = layout.rect(left).right, 0
            for _, id in ipairs(api.nvim_tabpage_list_wins(0)) do
              local conf = api.nvim_win_get_config(id)
              if conf.zindex == 1 then
                count = count + 1
                assert(vim.wo[id].winhighlight == "Normal:" .. group .. ",NormalNC:" .. group)
                assert(math.min(conf.width, conf.height) == 1 and conf.col <= col)
                if conf.height > 1 then assert(conf.col == col) end
              end
            end
            assert((count > 0) == (enabled and not ignored))
          end
          vim.wait(15, function() return false end)
          vim.cmd.redraw()
          check("WinBoxBoundary")
          local orig, calls = vim.fn.getcharstr, 0
          local samples = {}
          vim.fn.getcharstr = function()
            calls = calls + 1
            -- Drain a draw scheduled before this poll. It must not bring the
            -- normal highlight back until we have exited.
            boundary.schedule({ boundary = enabled, ignore_filetypes = { "TelescopePrompt" } })
            vim.wait(15, function() return false end)
            vim.cmd.redraw()
            check("WinBoxAdjustBoundary")
            samples[calls] = layout.rect(left).right
            if calls == 1 then return "l" end
            if exit_key == "error" then error("fixture: input failed") end
            return exit_key
          end
          local accepted = wb.adjust()
          vim.fn.getcharstr = orig
          assert(#samples == 2 and samples[2] == samples[1] + 1, vim.inspect(samples))
          assert(api.nvim_get_current_win() == left)
          assert(accepted == (exit_key == string.char(13)))
          assert(layout.rect(left).right == samples[accepted and 2 or 1])
          check("WinBoxBoundary")
          assert(vim.wo[left].winbar == "WINBOX_RESIZE_HUD")
          return accepted
        """, enabled, ignored, "\r" if exit_key == "<CR>" else exit_key)
        seen = []
        for event in redraws:
            if event[0] == "hl_attr_define":
                for attr, rgb, _, _ in event[1:]:
                    fg_by_attr[attr] = rgb.get("foreground")
            elif event[0] == "grid_line":
                for row in event[1:]:
                    attr = 0
                    for cell in row[3]:
                        if len(cell) > 1:
                            attr = cell[1]
                        if cell[0] in {"┃", "━", "┩"}:
                            seen.append(fg_by_attr.get(attr))
        if enabled and not ignored:
            expect = [color for i, color in enumerate(seen) if i == 0 or color != seen[i - 1]]
            assert 0xFA8013 in expect and expect[-1] == 0x126598, expect
        else:
            assert 0xFA8013 not in seen
        return result

    assert not check_resize_boundary("q")
    assert check_resize_boundary("<CR>")
    assert not check_resize_boundary("error")
    assert not check_resize_boundary("q", enabled=False)
    assert not check_resize_boundary("q", ignored=True)
    lua('vim.bo.filetype = ""')

    def pick_style(style, labels, key):
        code = """
          local style, labels, key = STYLE, LABELS, KEY
          local wb = require("win_box")
          local layout = require("win_box.layout")
          local glyphs = require("win_box.glyphs")
          local expected_wins = layout.windows()
          vim.o.winborder = "double" -- must not change plain/large border policy
          wb.setup({ boundary = false, picker = { style = style },
            keys = { picker = { labels = labels } } })
          local getchar, open_win = vim.fn.getcharstr, vim.api.nvim_open_win
          local measured, hints, check_error = {}, {}
          vim.api.nvim_open_win = function(buf, enter, conf)
            local id = open_win(buf, enter, conf)
            if conf.zindex == 55 then hints[#hints + 1] = { id, conf.border } end
            return id
          end
          vim.fn.getcharstr = function()
            local ok, err = pcall(function()
              for index, hint in ipairs(hints) do
                local id, border = unpack(hint)
                local conf = vim.api.nvim_win_get_config(id)
                local label = labels:sub(index, index)
                local source = expected_wins[index]
                local area = layout.rect(source)
                local bar = style == "large" and vim.fn.getwininfo(source)[1].winbar or 0
                local top = math.min(area.top + bar, area.bottom - 1)
                local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(id), 0, -1, false)
                local expected, width, padding = { label }, 1, 0
                local big, big_width = glyphs.render(label)
                if style == "large" and big and area.right - area.left >= big_width + 2
                    and area.bottom - top >= #big + 2 then
                  expected, width, padding = big, big_width, 2
                end
                assert(vim.deep_equal(lines, expected), vim.inspect(lines))
                assert(conf.width == width and conf.height == #lines)
                assert(border == (padding > 0 and "single" or "none"))
                assert(conf.row == top + math.floor((area.bottom - top - conf.height - padding) / 2))
                assert(conf.col == area.left + math.floor((area.right - area.left - conf.width - padding) / 2))
                assert(conf.row + conf.height + padding <= area.bottom)
                assert(conf.col + conf.width + padding <= area.right)
                measured[index] = conf.height
              end
            end)
            if not ok then check_error = err end
            return key
          end
          local before = vim.api.nvim_get_current_win()
          local selected = wb.pick()
          vim.fn.getcharstr, vim.api.nvim_open_win = getchar, open_win
          assert(not check_error, check_error)
          for _, id in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            assert(vim.api.nvim_win_get_config(id).zindex ~= 55, "picker overlay leaked")
          end
          if key == "a" then
            assert(selected == expected_wins[1])
          else
            assert(not selected and before == vim.api.nvim_get_current_win())
          end
          return measured
        """
        return lua(code.replace("STYLE", repr(style)).replace("LABELS", repr(labels)).replace("KEY", repr(key)))

    assert pick_style("plain", "as", "a") == [1, 1]
    assert pick_style("large", "a@", "a")[0] > 1
    assert pick_style("large", "a@", "a")[1] == 1
    assert any(event[0] == "grid_line" and any(
        any("▄" in cell[0] or "▀" in cell[0] for cell in row[3]) for row in event[1:]
    ) for event in redraws), "ANSI Compact cells did not reach the UI"
    assert any(event[0] == "grid_line" and any(
        any(cell[0] == "\u250c" for cell in row[3]) for row in event[1:]
    ) for event in redraws), "large hint frame did not reach the UI"
    # Leave enough space for the glyph alone, but not its complete frame.
    lua("""
      local glyph = require("win_box.glyphs").render("a")
      local bar = vim.fn.getwininfo(left)[1].winbar or 0
      vim.api.nvim_win_set_height(left, #glyph + bar + 1)
    """)
    assert pick_style("large", "as", "q")[0] == 1
    lua("""
      vim.cmd.tabnew()
      vim.o.laststatus = 0
      vim.o.statusline = "%="
      vim.o.splitright = true
      vim.o.splitbelow = true
      local top = vim.api.nvim_get_current_win()
      vim.cmd.vnew()
      _G.full_right = vim.api.nvim_get_current_win()
      vim.api.nvim_set_current_win(top)
      vim.cmd.new()
      _G.middle_left = vim.api.nvim_get_current_win()
      vim.cmd.new()
      vim.api.nvim_set_current_win(middle_left)
      for _, win in ipairs(require("win_box.layout").windows()) do
        vim.wo[win].statusline = "%="
      end
    """)

    def join_cells():
        return lua("""
          require("win_box.boundary").draw({ boundary = true, ignore_filetypes = {} })
          vim.cmd.redraw()
          local out = {}
          for _, id in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            local conf = vim.api.nvim_win_get_config(id)
            if conf.zindex == 1 and conf.width == 1 and conf.height == 1 then
              local buf = vim.api.nvim_win_get_buf(id)
              local glyph = vim.api.nvim_buf_get_lines(buf, 0, -1, false)[1]
              out[#out + 1] = { row = conf.row, col = conf.col, glyph = glyph }
            end
          end
          table.sort(out, function(a, b) return a.row < b.row end)
          return out
        """)

    rect = lua("return require('win_box.layout').rect(middle_left)")
    assert join_cells() == [
        {"row": rect["top"] - 1, "col": rect["right"], "glyph": "\u252a"},
        {"row": rect["bottom"], "col": rect["right"], "glyph": "\u2529"},
    ]
    lua('vim.wo[middle_left].statusline = "KEEP_CURRENT_STATUS"')
    assert join_cells() == [
        {"row": rect["top"] - 1, "col": rect["right"], "glyph": "\u252a"},
    ]

    lua("""
      vim.cmd.tabnew()
      vim.o.laststatus = 3
      _G.cross_upper_left = vim.api.nvim_get_current_win()
      vim.cmd.vnew()
      vim.cmd.new() -- divide the right column
      vim.api.nvim_set_current_win(cross_upper_left)
      vim.cmd.new() -- divide the left column at the same row
      vim.cmd.wincmd("=")
      vim.api.nvim_set_current_win(cross_upper_left)
    """)
    rect = lua("return require('win_box.layout').rect(cross_upper_left)")
    assert join_cells() == [
        {"row": rect["bottom"], "col": rect["right"], "glyph": "\u2543"},
    ]
    # Dotfiles use native UI2 + cmdheight=0. Exercise the real mapped input:
    # an echo used to redirect Enter to a UI2 message window and reset the size.
    lua("""
      require("vim._core.ui2").enable()
      vim.o.cmdheight = 0
      vim.o.laststatus = 0
      vim.o.statusline = "%="
      vim.cmd.tabnew()
      _G.resize_origin = vim.api.nvim_get_current_win()
      vim.cmd.vnew()
      vim.api.nvim_set_current_win(resize_origin)
      vim.cmd.new()
      _G.resize_bottom = vim.api.nvim_get_current_win()
      vim.api.nvim_set_current_win(resize_origin)
      vim.api.nvim_win_set_width(resize_origin, 35)
      vim.wo[resize_origin].winbar = "UI2_RESIZE_HUD"
      local wb = require("win_box")
      wb.setup()
      assert(vim.api.nvim_get_hl(0, { name = "WinBoxAdjustBoundary", link = true }).link == "DiagnosticWarn")
      vim.keymap.set("n", "<C-w>e", function()
        _G.accepted_resize = wb.adjust()
      end)
    """)
    tick()
    width = lua("return vim.api.nvim_win_get_width(resize_origin)")
    columns = lua("return vim.o.columns")
    rpc("nvim_input", ["<C-w>el"])
    tick()
    assert lua("return vim.api.nvim_win_get_width(resize_origin)") == width + 1
    rpc("nvim_input", ["<CR>"])
    tick()
    assert lua("""
      return accepted_resize == true and vim.api.nvim_get_current_win() == resize_origin
        and vim.wo[resize_origin].winbar == "UI2_RESIZE_HUD"
    """)
    assert lua("return vim.api.nvim_win_get_width(resize_origin)") == width + 1
    assert lua("return vim.api.nvim_win_get_width(resize_bottom)") == width + 1

    # The accepted widths are also the baseline for future editor resizes.
    wider = columns + 54
    expected = ((width + 1) * (wider - 1) * 2 + columns - 1) // (2 * (columns - 1))
    resize(wider)
    assert lua("return vim.api.nvim_win_get_width(resize_origin)") == expected
    assert lua("return vim.api.nvim_win_get_width(resize_bottom)") == expected
    resize(columns)
    assert lua("return vim.api.nvim_win_get_width(resize_origin)") == width + 1

    rpc("nvim_input", ["<C-w>el"])
    tick()
    assert lua("return vim.api.nvim_win_get_width(resize_origin)") == width + 2
    rpc("nvim_input", ["q"])
    tick()
    assert lua("return accepted_resize == false and vim.api.nvim_get_current_win() == resize_origin")
    assert lua("return vim.api.nvim_win_get_width(resize_origin)") == width + 1
    redraws.clear()
    headers = lua("""
      vim.cmd.tabnew()
      local api = vim.api
      local wb = require("win_box")
      local top_left = api.nvim_get_current_win()
      api.nvim_buf_set_name(0, "100%猫.lua")
      vim.bo.modified = true
      vim.cmd.vnew("right.lua")
      local right = api.nvim_get_current_win()
      api.nvim_set_current_win(top_left)
      vim.cmd.new("lower.lua")
      local lower = api.nvim_get_current_win()
      api.nvim_set_current_win(top_left)
      local native_layout = vim.fn.winlayout()
      local original_fillchars = vim.o.fillchars
      local original_statusline = vim.o.statusline
      assert(vim.go.winbar == "")
      wb.setup({ boundary_mode = "winbar" })
      assert(vim.deep_equal(native_layout, vim.fn.winlayout()))
      assert(vim.o.fillchars == original_fillchars and vim.o.statusline == original_statusline)
      local opts = { use_winbar = true, highlights = true }
      for _, win in ipairs({top_left, right, lower}) do
        opts.winid = win
        local line = api.nvim_eval_statusline(vim.go.winbar, opts)
        assert(line.width == api.nvim_win_get_width(win), vim.inspect(line))
        assert(line.highlights[1].group == (win == top_left and "WinBoxBoundary" or "WinBarNC"),
          vim.inspect(line))
        assert(vim.fn.getwininfo(win)[1].winbar == 1)
      end
      vim.cmd.redraw()
      _G.winbar_test = {top_left, right, lower}
      return winbar_test
    """)
    tick()
    grids = {}
    top_rows = {}
    for event in redraws:
        if event[0] == "win_pos":
            for grid, handle, *_rest in event[1:]:
                if isinstance(handle, msgpack.ExtType):
                    handle = msgpack.unpackb(handle.data)
                grids[handle] = grid
        elif event[0] == "grid_line":
            for grid, row, col, cells, *_rest in event[1:]:
                if row == 0 and col == 0:
                    top_rows[grid] = "".join(cell[0] * (cell[2] if len(cell) == 3 else 1) for cell in cells)
    for win, expected in zip(headers, ["━ 100%猫.lua[+]", "─ right.lua", "─ lower.lua"]):
        assert top_rows[grids[win]].startswith(expected), top_rows

    def winbar_seams(laststatus):
        redraws.clear()
        expected = lua("""
          local laststatus = ...
          vim.o.laststatus = laststatus
          vim.o.statusline = "%="
          vim.opt.fillchars:append({stl = "─", stlnc = "─"})
          local top_left, _, lower = unpack(winbar_test)
          local layout = require("win_box.layout")
          local top, bottom = layout.rect(top_left), layout.rect(lower)
          local cells = {}
          require("win_box.boundary").draw({ boundary = true, boundary_mode = "winbar", ignore_filetypes = {} })
          vim.cmd.redraw()
          for _, w in ipairs(vim.api.nvim_list_wins()) do
            local c = vim.api.nvim_win_get_config(w)
            if c.zindex == 1 then
              local text = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, 1, false)[1]
              if c.col == top.right and c.width == 1 and c.height == 1 then
                cells[#cells + 1] = {w, c.row, text}
              elseif c.row == top.bottom and c.col == top.left and c.width == top.right - top.left then
                assert(text:match("^ +$"), "redundant horizontal separator was not erased")
                cells[#cells + 1] = {w, c.row, " "}
              end
            end
          end
          assert(#cells == 4, vim.inspect(cells))
          local function at(row, char)
            return vim.iter(cells):any(function(cell) return cell[2] == row and cell[3] == char end)
          end
          assert(at(top.top, "┱"), "top seam must end at the top winbar")
          assert(at(top.bottom, "┃"), "old separator row must continue the vertical seam")
          assert(at(bottom.top, "┦"), "lower winbar must join the continuing vertical seam")
          return cells
        """, laststatus)
        tick()
        grids, painted = {}, {}
        for event in redraws:
            if event[0] == "win_float_pos":
                for grid, handle, *_ in event[1:]:
                    if isinstance(handle, msgpack.ExtType):
                        handle = msgpack.unpackb(handle.data)
                    grids[handle] = grid
            elif event[0] == "grid_line":
                for grid, _row, _col, cells, *_ in event[1:]:
                    painted.setdefault(grid, set()).update(cell[0] for cell in cells)
        for win, _row, glyph in expected:
            assert glyph in painted[grids[win]], (glyph, painted)

    winbar_seams(0)
    winbar_seams(3)

    lua("""
      local top_left, _, lower = unpack(winbar_test)
      local boundary, layout = require("win_box.boundary"), require("win_box.layout")
      local function separator_text()
        boundary.draw({boundary = true, boundary_mode = "winbar", ignore_filetypes = {}})
        local top = layout.rect(top_left)
        for _, w in ipairs(vim.api.nvim_list_wins()) do
          local c = vim.api.nvim_win_get_config(w)
          if c.zindex == 1 and c.row == top.bottom and c.col == top.left and c.width > 1 then
            return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, 1, false)[1]
          end
        end
      end
      vim.o.laststatus = 0
      vim.wo[lower].winbar = "CUSTOM_BAR"
      assert(separator_text():find("━", 1, true), "custom winbar must retain shared edge")
      vim.wo[lower].winbar = ""
      vim.wo[top_left].statusline = "CUSTOM_STATUS"
      assert(separator_text() == nil, "text-bearing statusline must not be masked")
      vim.wo[top_left].statusline = "%="
    """)
    resize(lua("return vim.o.columns") + 12)
    lua("""
      local api = vim.api
      local wb = require("win_box")
      local top_left, right, lower = unpack(winbar_test)
      local rendered = api.nvim_eval_statusline(vim.go.winbar, {winid = right, use_winbar = true})
      assert(rendered.width == api.nvim_win_get_width(right))
      local float = api.nvim_open_win(api.nvim_create_buf(false, true), false,
        {relative = "editor", width = 15, height = 2, row = 2, col = 2, style = "minimal"})
      assert(vim.fn.getwininfo(float)[1].winbar == 0)
      api.nvim_win_close(float, true)
      vim.cmd.wincmd("l")
      assert(api.nvim_get_current_win() == right, "native wincmd must ignore border overlays")
      local adjust = require("win_box.boundary")
      adjust.set_adjusting(true)
      local line = api.nvim_eval_statusline(vim.go.winbar, {winid = right, use_winbar = true, highlights = true})
      assert(line.highlights[1].group == "WinBoxAdjustBoundary")
      adjust.set_adjusting(false)
      api.nvim_set_current_win(lower)
      vim.wo[lower].winbar = "KEEP_LOCAL_HUD"
      local override = vim.wo[lower].winbar
      wb.setup({ boundary_mode = "winbar", boundary = false })
      assert(vim.go.winbar == "" and vim.wo[lower].winbar == override)
      vim.go.winbar = "KEEP_GLOBAL_HUD"
      wb.setup({ boundary_mode = "winbar" })
      assert(vim.go.winbar == "KEEP_GLOBAL_HUD" and vim.wo[lower].winbar == override)
      wb.setup()
      assert(vim.go.winbar == "KEEP_GLOBAL_HUD", "must not clear another winbar")
      vim.go.winbar = ""
      wb.setup({ boundary_mode = "winbar" })
      assert(vim.go.winbar ~= "")
      wb.setup()
      assert(vim.go.winbar == "" and vim.wo[lower].winbar == override)
    """)
    print("win-box multigrid: native winbar edges, filenames, and override preservation")
    print("win-box multigrid: shared edges/joins, UI2 resize/ratio, HUD/status guard, framed ANSI Compact and fallback")
finally:
    p.terminate()
    p.wait(timeout=5)
