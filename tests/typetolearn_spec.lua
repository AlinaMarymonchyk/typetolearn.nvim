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

  -- Faithful fake of claudecode.diff, modelling the real status flow verified
  -- against lua/claudecode/diff.lua: accept => _resolve_diff_as_saved,
  -- reject => _resolve_diff_as_rejected, and closing a still-pending diff is
  -- treated as a reject (diff.lua:1421-1423). The hook patches these in place.
  local function install_fake_claudecode()
    local active = {}
    local fake = { open_calls = 0 }
    fake.open_diff_blocking = function(_old, _new, _contents, tab)
      fake.open_calls = fake.open_calls + 1
      active[tab] = { status = "pending" }
      return "OPENED"
    end
    fake._resolve_diff_as_saved = function(tab, _buf)
      if active[tab] then active[tab].status = "saved" end
    end
    fake._resolve_diff_as_rejected = function(tab)
      if active[tab] then active[tab].status = "rejected" end
    end
    fake.close_diff_by_tab_name = function(tab)
      local d = active[tab]
      if not d then return false end
      if d.status == "pending" then fake._resolve_diff_as_rejected(tab) end
      active[tab] = nil
      return true
    end
    package.loaded["claudecode.diff"] = fake
    return fake
  end

  -- Replace the downstream action with a spy so these tests observe the hook's
  -- accept/reject *decision* without running a full typing session.
  local function spy_intercepts()
    local calls = {}
    tt._intercept_change = function(path, old, new)
      table.insert(calls, { path = path, old = old, new = new })
    end
    return calls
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
    -- Short burst debounce so the hook tests run fast.
    tt.config = { ghost_hl = "Comment", error_hl = "DiagnosticError", burst_debounce_ms = 200 }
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
    _G.claude_deferred_responses = nil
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

  it("labels Claude diff windows with the target file path and restores winbars on close", function()
    local path = vim.fn.tempname()
    local old_buf
    local f = io.open(path, "w")
    f:write("old\n")
    f:close()

    package.loaded["claudecode.diff"] = {
      open_diff_blocking = function(old_file_path, _new_file_path, _contents, tab)
        vim.cmd("edit " .. vim.fn.fnameescape(old_file_path))
        old_buf = api.nvim_get_current_buf()
        table.insert(bufs, old_buf)
        vim.cmd("vsplit")
        local proposed = api.nvim_create_buf(false, true)
        api.nvim_win_set_buf(api.nvim_get_current_win(), proposed)
        vim.b[proposed].claudecode_diff_tab_name = tab
        table.insert(bufs, proposed)
        return "OPENED"
      end,
      close_diff_by_tab_name = function() return true end,
      _resolve_diff_as_saved = function() end,
    }
    tt._hooked = false
    tt._hook_claudecode()
    local diff = package.loaded["claudecode.diff"]

    assert.equals("OPENED", diff.open_diff_blocking(path, path, "new\n", "tabLabel"))

    local basename = vim.fn.fnamemodify(path, ":t")
    assert.is_true(
      wait_for(function()
        local labeled = 0
        for _, win in ipairs(api.nvim_list_wins()) do
          local ok, winbar = pcall(api.nvim_get_option_value, "winbar", { win = win })
          if ok and winbar:find("type%-to%-learn diff") and winbar:find(basename, 1, true) then
            labeled = labeled + 1
          end
        end
        return labeled >= 2
      end, 1000),
      "both sides of the Claude diff should show the target file"
    )

    diff.close_diff_by_tab_name("tabLabel")
    for _, win in ipairs(api.nvim_list_wins()) do
      local ok, winbar = pcall(api.nvim_get_option_value, "winbar", { win = win })
      if ok then
        assert.is_nil(winbar:find("type%-to%-learn diff"))
      end
    end

    if old_buf then pcall(api.nvim_buf_delete, old_buf, { force = true }) end
    os.remove(path)
    package.loaded["claudecode.diff"] = nil
  end)

  it("open_diff_blocking does not open the next diff until the active typing session drains", function()
    local diff = install_fake_claudecode()
    tt._hooked = false
    tt._hook_claudecode()

    local buf = api.nvim_get_current_buf()
    tt.active_session = { bufnr = buf }
    tt._intercept_state = { bufnr = buf, old_lines = { "old" }, new_lines = { "typed" } }
    tt._intercept_queue = {
      { file_path = "/tmp/ttl_queued", old_lines = { "q1" }, new_lines = { "q2" } },
    }

    local result
    local resumed_ok, resume_err = coroutine.resume(coroutine.create(function()
      result = diff.open_diff_blocking("/tmp/ttl_x", "/tmp/ttl_x", "a\nb\n", "tabW")
    end))
    assert.is_true(resumed_ok, tostring(resume_err))

    assert.is_true(
      wait_for(function() return diff.open_calls > 0 end, 200) == false,
      "the next diff must not open while typetolearn is still active"
    )
    assert.is_nil(result)

    local timer_fired = false
    vim.defer_fn(function()
      timer_fired = true
    end, 20)
    assert.is_true(wait_for(function() return timer_fired end, 300), "the async gate must keep the event loop responsive")

    tt.active_session = nil
    tt._intercept_state = nil
    assert.is_true(
      wait_for(function() return diff.open_calls > 0 end, 200) == false,
      "the next diff must also wait for queued intercepts to drain"
    )

    tt._intercept_queue = {}
    assert.is_true(
      wait_for(function() return diff.open_calls == 1 and result == "OPENED" end, 1000),
      "the diff should open once the active session drains"
    )

    package.loaded["claudecode.diff"] = nil
  end)

  it("can keep insert mode when completing an internal typing segment", function()
    local original_cmd = vim.cmd
    local commands = {}
    vim.cmd = function(cmd)
      table.insert(commands, cmd)
      if cmd ~= "startinsert" and cmd ~= "stopinsert" then
        return original_cmd(cmd)
      end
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

  it("open_diff_blocking reports a deferred error if the postponed diff fails", function()
    package.loaded["claudecode.diff"] = {
      open_diff_blocking = function()
        error("diff setup failed")
      end,
      close_diff_by_tab_name = function() return true end,
      _resolve_diff_as_saved = function() end,
    }
    tt._hooked = false
    tt._hook_claudecode()
    local diff = package.loaded["claudecode.diff"]

    tt.active_session = { bufnr = api.nvim_get_current_buf() }

    local co = coroutine.create(function()
      diff.open_diff_blocking("/tmp/ttl_x", "/tmp/ttl_x", "a\n", "tabErr")
    end)
    local resumed_ok, resume_err = coroutine.resume(co)
    assert.is_true(resumed_ok, tostring(resume_err))
    assert.equals("suspended", coroutine.status(co))

    local response
    _G.claude_deferred_responses = {
      [tostring(co)] = function(result)
        response = result
      end,
    }

    tt.active_session = nil
    assert.is_true(
      wait_for(function() return response ~= nil end, 1000),
      "a postponed diff setup failure should complete the deferred response"
    )
    assert.is_not_nil(response.error)
    assert.matches("diff setup failed", response.error.data)

    _G.claude_deferred_responses = nil
    package.loaded["claudecode.diff"] = nil
  end)

  it("starts a typing session when a diff is accepted", function()
    local diff = install_fake_claudecode()
    tt._hooked = false
    tt._hook_claudecode()
    local calls = spy_intercepts()

    local path = vim.fn.tempname()
    local f = io.open(path, "w"); f:write("old\n"); f:close()

    diff.open_diff_blocking(path, path, "new1\nnew2\n", "tabA")
    diff._resolve_diff_as_saved("tabA", 0)
    diff.close_diff_by_tab_name("tabA")

    assert.is_true(
      wait_for(function() return #calls > 0 end, 1500),
      "accepting a diff should trigger an intercept (typing session)"
    )
    assert.equals(1, #calls)

    os.remove(path)
    package.loaded["claudecode.diff"] = nil
  end)

  it("starts a typing session when an accepted change reaches disk (no _resolve_diff_as_saved)", function()
    -- Mirrors the real flow seen in the debug log: claudecode resolves via close
    -- (status stays "pending" in nvim, no _resolve_diff_as_saved) and the CLI has
    -- written the accepted change to disk. The change must still be typed.
    local diff = install_fake_claudecode()
    tt._hooked = false
    tt._hook_claudecode()
    local calls = spy_intercepts()

    local path = vim.fn.tempname()
    local f = io.open(path, "w"); f:write("old\n"); f:close()

    diff.open_diff_blocking(path, path, "new1\nnew2\n", "tabAD")
    local f2 = io.open(path, "w"); f2:write("new1\nnew2\n"); f2:close() -- CLI applied the change
    diff.close_diff_by_tab_name("tabAD")

    assert.is_true(
      wait_for(function() return #calls > 0 end, 800),
      "an accepted change present on disk should start a typing session, not auto-apply"
    )
    assert.equals(1, #calls)

    os.remove(path)
    package.loaded["claudecode.diff"] = nil
  end)

  it("coalesces a burst of same-file edits into one net change", function()
    local diff = install_fake_claudecode()
    tt._hooked = false
    tt._hook_claudecode()
    local calls = spy_intercepts()

    local path = vim.fn.tempname()
    local f = io.open(path, "w"); f:write("a\n"); f:close()

    -- three rapid edits to the same file before it goes quiet
    diff.open_diff_blocking(path, path, "ab\n", "t1"); diff.close_diff_by_tab_name("t1")
    diff.open_diff_blocking(path, path, "abc\n", "t2"); diff.close_diff_by_tab_name("t2")
    diff.open_diff_blocking(path, path, "abcd\n", "t3"); diff.close_diff_by_tab_name("t3")
    local w = io.open(path, "w"); w:write("abcd\n"); w:close() -- CLI's settled content

    assert.is_true(wait_for(function() return #calls > 0 end, 1500), "the burst should produce an intercept")
    vim.wait(300) -- let any extra (incorrect) intercepts surface
    assert.equals(1, #calls)
    assert.are.same({ "a" }, calls[1].old) -- pre-burst content
    assert.are.same({ "abcd" }, calls[1].new) -- settled content

    os.remove(path)
    package.loaded["claudecode.diff"] = nil
  end)

  it("catches a change whose disk write lands after close (within the debounce window)", function()
    local diff = install_fake_claudecode()
    tt._hooked = false
    tt._hook_claudecode()
    local calls = spy_intercepts()

    local path = vim.fn.tempname()
    local f = io.open(path, "w"); f:write("old\n"); f:close()

    diff.open_diff_blocking(path, path, "new1\nnew2\n", "tabLate")
    diff.close_diff_by_tab_name("tabLate")
    -- the CLI writes shortly after close, before the debounce fires
    vim.defer_fn(function()
      local x = io.open(path, "w"); x:write("new1\nnew2\n"); x:close()
    end, 80)

    assert.is_true(wait_for(function() return #calls > 0 end, 1500), "a write within the debounce window must be caught")
    assert.equals(1, #calls)

    os.remove(path)
    package.loaded["claudecode.diff"] = nil
  end)

  it("does NOT start a typing session when a diff is rejected", function()
    local diff = install_fake_claudecode()
    tt._hooked = false
    tt._hook_claudecode()
    local calls = spy_intercepts()

    local path = vim.fn.tempname()
    local f = io.open(path, "w"); f:write("old\n"); f:close() -- reject leaves disk unchanged

    diff.open_diff_blocking(path, path, "new1\nnew2\n", "tabR")
    diff._resolve_diff_as_rejected("tabR")
    diff.close_diff_by_tab_name("tabR")

    wait_for(function() return #calls > 0 end, 700) -- close defers ~300ms before deciding
    assert.equals(0, #calls, "rejecting a diff must not force the user to type it")

    os.remove(path)
    package.loaded["claudecode.diff"] = nil
  end)

  it("does NOT start a typing session when a pending diff is closed (implicit reject)", function()
    local diff = install_fake_claudecode()
    tt._hooked = false
    tt._hook_claudecode()
    local calls = spy_intercepts()

    local path = vim.fn.tempname()
    local f = io.open(path, "w"); f:write("old\n"); f:close()

    diff.open_diff_blocking(path, path, "new1\nnew2\n", "tabP")
    diff.close_diff_by_tab_name("tabP") -- no accept/reject: claudecode treats as reject

    wait_for(function() return #calls > 0 end, 700)
    assert.equals(0, #calls, "closing a pending diff must not force typing")

    os.remove(path)
    package.loaded["claudecode.diff"] = nil
  end)

  it("real claudecode.diff still exposes the functions the hook patches", function()
    local ok, diff = pcall(require, "claudecode.diff")
    if not ok then return end -- claudecode not on runtimepath (e.g. CI): skip
    assert.equals("function", type(diff.open_diff_blocking))
    assert.equals("function", type(diff.close_diff_by_tab_name))
    assert.equals("function", type(diff._resolve_diff_as_saved))
    assert.equals("function", type(diff._resolve_diff_as_rejected))
  end)
end)
