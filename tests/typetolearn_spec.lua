-- Integration tests for typetolearn.nvim.
--
-- These drive a REAL headless Neovim: they enter insert mode and feed genuine
-- keystrokes so the actual InsertCharPre -> _on_char chain runs, and they assert on
-- the actual extmarks the plugin renders. Nothing here calls _on_char or
-- _render_ghost directly, so a regression in the rendering or the key interception
-- shows up as a failing test (no false-greens).
--
-- Headless input notes (verified empirically):
--   * `startinsert` stays pending in headless nvim (mode never flips during a test),
--     so each step explicitly enters insert mode.
--   * `nvim_feedkeys(..., "x")` is the only primitive that processes input
--     synchronously, but it drops back to Normal mode once the typeahead drains.
--     So every step re-enters insert, and <CR>/<Esc> are sent in their own step
--     (after the previous chars' scheduled _on_char has run) so they hit the
--     plugin's insert-mode mappings rather than racing the async character handler.

local api = vim.api

describe("typetolearn", function()
  local tt
  local ns
  local bufs

  -- Open `lines` in a real buffer shown in the current window.
  local function make_buf(lines)
    local buf = api.nvim_create_buf(true, false)
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    api.nvim_set_current_buf(buf)
    table.insert(bufs, buf)
    return buf
  end

  -- Drive the plugin the way a user does: enter insert mode (if not already there)
  -- and send `keys`. Plain characters stream through InsertCharPre; <CR>/<Esc> hit
  -- the plugin's insert-mode mappings.
  local function type_keys(keys)
    local prefix = api.nvim_get_mode().mode == "i" and "" or "i"
    local codes = api.nvim_replace_termcodes(prefix .. keys, true, false, true)
    api.nvim_feedkeys(codes, "tx", false)
  end

  -- Pump the event loop until `predicate` holds (InsertCharPre schedules _on_char,
  -- so buffer changes land on a later loop tick, not synchronously).
  local function wait_for(predicate, timeout)
    return vim.wait(timeout or 1000, predicate, 10)
  end

  local function ghost_marks(buf)
    return api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
  end

  local function line(buf, row)
    return api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
  end

  before_each(function()
    -- Reload the whole plugin (all submodules) so each test gets fresh state.
    for name in pairs(package.loaded) do
      if name == "typetolearn" or name:match("^typetolearn%.") then
        package.loaded[name] = nil
      end
    end
    tt = require("typetolearn")
    -- start_session reads M.config.ghost_hl / error_hl; populate without the rest
    -- of setup()'s global side effects (commands, autocmds, claudecode hooks).
    tt.config = { ghost_hl = "Comment", error_hl = "DiagnosticError" }
    ns = api.nvim_create_namespace("typetolearn")
    bufs = {}
  end)

  after_each(function()
    pcall(function()
      if tt and tt.active_session then tt.cancel_session() end
    end)
    if tt then
      tt.active_session = nil
      tt._intercept_state = nil
      tt._intercept_queue = {}
    end
    if api.nvim_get_mode().mode ~= "n" then
      api.nvim_feedkeys(api.nvim_replace_termcodes("<Esc>", true, false, true), "tx", false)
    end
    for _, b in ipairs(bufs) do
      pcall(api.nvim_buf_delete, b, { force = true })
    end
  end)

  it("exposes its public API", function()
    assert.equals("table", type(tt))
    assert.equals("function", type(tt.setup))
    assert.equals("function", type(tt.start_session))
  end)

  it("setup() applies config and registers the user commands", function()
    tt.setup({ ghost_hl = "Special" })
    assert.equals("Special", tt.config.ghost_hl)

    local cmds = api.nvim_get_commands({})
    assert.is_not_nil(cmds.TypeToLearnDemo)
    assert.is_not_nil(cmds.TypeToLearnSkip)
    assert.is_not_nil(cmds.TypeToLearnCancel)

    -- Stop the background claudecode retry / file-watch autocmds setup() installs
    -- so they don't fire during the other tests.
    pcall(api.nvim_del_augroup_by_name, "TypeToLearnRetry")
    pcall(api.nvim_del_augroup_by_name, "TypeToLearnWatch")
  end)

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
    assert.is_true(
      wait_for(function() return tt.active_session == nil end),
      "<Esc> should cancel the active session"
    )
    assert.equals(0, #ghost_marks(buf))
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

  it("claudecode hook captures file content via the read helpers", function()
    -- stub the external claudecode.diff at its boundary (not installed in tests)
    package.loaded["claudecode.diff"] = {
      open_diff_blocking = function(...) return "orig_open" end,
      close_diff_by_tab_name = function(...) return "orig_close" end,
      _resolve_diff_as_saved = function(...) end,
    }
    tt._hooked = false
    tt._hook_claudecode()
    assert.is_true(tt._hooked)
    local stub = package.loaded["claudecode.diff"]

    -- old file on disk has a trailing newline; new contents string does too
    local old_path = vim.fn.tempname()
    local f = io.open(old_path, "w")
    f:write("line1\nline2\n")
    f:close()

    assert.equals("orig_open", stub.open_diff_blocking(old_path, old_path, "newA\nnewB\n", "tab1"))
    assert.are.same({ "line1", "line2" }, tt._diff_data["tab1"].old_lines)
    assert.are.same({ "newA", "newB" }, tt._diff_data["tab1"].new_lines)

    -- missing file + nil contents must degrade to empty lists
    stub.open_diff_blocking("/no/such/file/here", "x", nil, "tab2")
    assert.are.same({}, tt._diff_data["tab2"].old_lines)
    assert.are.same({}, tt._diff_data["tab2"].new_lines)

    os.remove(old_path)
    package.loaded["claudecode.diff"] = nil
  end)
end)
