local api = vim.api
local h = require("helpers")

describe("typetolearn typing session", function()
  local tt
  local bufs
  local make_buf, type_keys, wait_for = h.make_buf, h.type_keys, h.wait_for
  local ghost_marks, line = h.ghost_marks, h.line

  before_each(function()
    tt, bufs = h.reset()
  end)

  after_each(h.cleanup)

  it("renders ghost text as overlay virtual text for the change", function()
    local buf = make_buf({ "", "" })
    tt.start_session(buf, 0, { "abc", "de" }, { lines_already_blank = true })

    local marks = ghost_marks(buf)
    assert.equals(2, #marks)

    -- current line: full remaining text at column 0, overlaid, in the ghost highlight
    assert.equals(0, marks[1][2])
    assert.equals("abc", marks[1][4].virt_text[1][1])
    assert.equals("Comment", marks[1][4].virt_text[1][2])
    assert.equals("overlay", marks[1][4].virt_text_pos)

    -- next line: its full text, also ghosted
    assert.equals(1, marks[2][2])
    assert.equals("de", marks[2][4].virt_text[1][1])
  end)

  it("arms the InsertCharPre interception on the buffer when a session starts", function()
    local buf = make_buf({ "" })
    tt.start_session(buf, 0, { "abc" }, { lines_already_blank = true })

    local autocmds = api.nvim_get_autocmds({ event = "InsertCharPre", buffer = buf })
    assert.is_true(#autocmds >= 1, "start_session should intercept typed characters on the buffer")
  end)

  it("fills the buffer as the user types the ghost text (real InsertCharPre path)", function()
    local buf = make_buf({ "", "" })
    tt.start_session(buf, 0, { "abc", "de" }, { lines_already_blank = true })

    type_keys("abc")
    assert.is_true(
      wait_for(function() return tt.active_session and tt.active_session.current_col == 3 end),
      "typing the expected characters should advance through the line"
    )
    assert.equals("abc", line(buf, 0))

    -- ghost for the typed line is consumed; the next line is still ghosted
    local marks = ghost_marks(buf)
    assert.equals(1, #marks)
    assert.equals(1, marks[1][2])
    assert.equals("de", marks[1][4].virt_text[1][1])
    assert.equals(0, tt.active_session.current_line)
  end)

  it("does not fill the buffer when the wrong character is typed", function()
    local buf = make_buf({ "" })
    tt.start_session(buf, 0, { "abc" }, { lines_already_blank = true })

    type_keys("x") -- expected "a"
    wait_for(function() return tt.active_session and tt.active_session.errors >= 1 end)

    assert.equals("", line(buf, 0))
    assert.equals(0, tt.active_session.current_col)
    assert.is_true(tt.active_session.errors >= 1)
  end)

  it("completes the session once the whole change is typed", function()
    local buf = make_buf({ "", "" })
    tt.start_session(buf, 0, { "abc", "de" }, { lines_already_blank = true })

    type_keys("abc")
    wait_for(function() return tt.active_session and tt.active_session.current_col == 3 end)
    type_keys("<CR>")
    wait_for(function() return tt.active_session and tt.active_session.current_line == 1 end)
    type_keys("de")

    assert.is_true(
      wait_for(function() return tt.active_session == nil end),
      "session should complete after the final character is typed"
    )
    assert.are.same({ "abc", "de" }, api.nvim_buf_get_lines(buf, 0, -1, false))
    assert.equals(0, #ghost_marks(buf))
  end)

  it("cancels the session and clears ghost text on <Esc>", function()
    local buf = make_buf({ "" })
    tt.start_session(buf, 0, { "abc" }, { lines_already_blank = true })
    assert.equals(1, #ghost_marks(buf))

    type_keys("<Esc>")
    assert.is_true(wait_for(function() return tt.active_session == nil end), "<Esc> should cancel the active session")
    assert.equals(0, #ghost_marks(buf))
  end)

  it("accepts the rest of the line on <C-l>", function()
    local buf = make_buf({ "", "" })
    tt.start_session(buf, 0, { "abc", "de" }, { lines_already_blank = true })

    type_keys("a")
    wait_for(function() return tt.active_session.current_col == 1 end)
    type_keys("<C-l>")

    assert.is_true(wait_for(function() return tt.active_session.current_line == 1 end))
    assert.equals("abc", line(buf, 0))
    assert.equals(0, tt.active_session.current_col)
  end)

  it("deletes the last typed character on <BS>", function()
    local buf = make_buf({ "" })
    tt.start_session(buf, 0, { "abc" }, { lines_already_blank = true })

    type_keys("ab")
    wait_for(function() return tt.active_session.current_col == 2 end)
    type_keys("<BS>")

    assert.is_true(wait_for(function() return tt.active_session.current_col == 1 end))
    assert.equals("a", line(buf, 0))
    assert.equals("bc", ghost_marks(buf)[1][4].virt_text[1][1])
  end)

  it("types one level of indentation on <Tab>", function()
    local buf = make_buf({ "" })
    vim.bo[buf].expandtab = true
    vim.bo[buf].shiftwidth = 2
    tt.start_session(buf, 0, { "  x" }, { lines_already_blank = true })

    type_keys("<Tab>")

    assert.is_true(wait_for(function() return tt.active_session.current_col == 2 end))
    assert.equals("  ", line(buf, 0))
  end)

  it("skip_session applies the change and writes it to disk (exercises _write_buf)", function()
    local path = vim.fn.tempname()
    local f = io.open(path, "w")
    f:write("old\n")
    f:close()
    vim.cmd("edit " .. vim.fn.fnameescape(path))
    local buf = api.nvim_get_current_buf()
    table.insert(bufs, buf)

    -- simulate an in-flight intercept whose "apply" target is new_lines
    api.nvim_buf_set_lines(buf, 0, -1, false, { "" })
    tt._intercept_state = { bufnr = buf, old_lines = { "old" }, new_lines = { "new line" } }
    tt.start_session(buf, 0, { "new line" }, { lines_already_blank = true })

    tt.skip_session()
    wait_for(function() return tt.active_session == nil end)

    assert.are.same({ "new line" }, api.nvim_buf_get_lines(buf, 0, -1, false))
    local disk = io.open(path, "r")
    local content = disk:read("*a")
    disk:close()
    assert.equals("new line\n", content)
    os.remove(path)
  end)

  it("can keep insert mode when completing an internal typing segment", function()
    local original_cmd = vim.cmd
    local commands = {}
    vim.cmd = function(cmd)
      table.insert(commands, cmd)
      if cmd ~= "startinsert" and cmd ~= "stopinsert" then return original_cmd(cmd) end
    end

    local ok, err = pcall(function()
      local buf = make_buf({ "" })
      tt.start_session(buf, 0, { "a" }, {
        lines_already_blank = true,
        keep_insert_on_complete = true,
      })
      tt._on_char("a")
    end)
    vim.cmd = original_cmd

    assert.is_true(ok, tostring(err))
    for _, cmd in ipairs(commands) do
      assert.not_equals("stopinsert", cmd)
    end
  end)
end)
