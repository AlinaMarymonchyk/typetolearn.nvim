local api = vim.api
local h = require("helpers")

describe("typetolearn claudecode hook", function()
  local tt
  local bufs
  local wait_for = h.wait_for
  local install_fake_claudecode, spy_intercepts = h.install_fake_claudecode, h.spy_intercepts

  before_each(function()
    tt, bufs = h.reset()
  end)

  after_each(h.cleanup)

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
      if ok then assert.is_nil(winbar:find("type%-to%-learn diff")) end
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
    local resumed_ok, resume_err = coroutine.resume(
      coroutine.create(function() result = diff.open_diff_blocking("/tmp/ttl_x", "/tmp/ttl_x", "a\nb\n", "tabW") end)
    )
    assert.is_true(resumed_ok, tostring(resume_err))

    assert.is_true(
      wait_for(function() return diff.open_calls > 0 end, 200) == false,
      "the next diff must not open while typetolearn is still active"
    )
    assert.is_nil(result)

    local timer_fired = false
    vim.defer_fn(function() timer_fired = true end, 20)
    assert.is_true(
      wait_for(function() return timer_fired end, 300),
      "the async gate must keep the event loop responsive"
    )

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

  it("open_diff_blocking reports a deferred error if the postponed diff fails", function()
    package.loaded["claudecode.diff"] = {
      open_diff_blocking = function() error("diff setup failed") end,
      close_diff_by_tab_name = function() return true end,
      _resolve_diff_as_saved = function() end,
    }
    tt._hooked = false
    tt._hook_claudecode()
    local diff = package.loaded["claudecode.diff"]

    tt.active_session = { bufnr = api.nvim_get_current_buf() }

    local co = coroutine.create(function() diff.open_diff_blocking("/tmp/ttl_x", "/tmp/ttl_x", "a\n", "tabErr") end)
    local resumed_ok, resume_err = coroutine.resume(co)
    assert.is_true(resumed_ok, tostring(resume_err))
    assert.equals("suspended", coroutine.status(co))

    local response
    _G.claude_deferred_responses = {
      [tostring(co)] = function(result) response = result end,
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
    local f = io.open(path, "w")
    f:write("old\n")
    f:close()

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
    local f = io.open(path, "w")
    f:write("old\n")
    f:close()

    diff.open_diff_blocking(path, path, "new1\nnew2\n", "tabAD")
    local f2 = io.open(path, "w")
    f2:write("new1\nnew2\n")
    f2:close() -- CLI applied the change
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
    local f = io.open(path, "w")
    f:write("a\n")
    f:close()

    -- three rapid edits to the same file before it goes quiet
    diff.open_diff_blocking(path, path, "ab\n", "t1")
    diff.close_diff_by_tab_name("t1")
    diff.open_diff_blocking(path, path, "abc\n", "t2")
    diff.close_diff_by_tab_name("t2")
    diff.open_diff_blocking(path, path, "abcd\n", "t3")
    diff.close_diff_by_tab_name("t3")
    local w = io.open(path, "w")
    w:write("abcd\n")
    w:close() -- CLI's settled content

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
    local f = io.open(path, "w")
    f:write("old\n")
    f:close()

    diff.open_diff_blocking(path, path, "new1\nnew2\n", "tabLate")
    diff.close_diff_by_tab_name("tabLate")
    -- the CLI writes shortly after close, before the debounce fires
    vim.defer_fn(function()
      local x = io.open(path, "w")
      x:write("new1\nnew2\n")
      x:close()
    end, 80)

    assert.is_true(
      wait_for(function() return #calls > 0 end, 1500),
      "a write within the debounce window must be caught"
    )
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
    local f = io.open(path, "w")
    f:write("old\n")
    f:close() -- reject leaves disk unchanged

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
    local f = io.open(path, "w")
    f:write("old\n")
    f:close()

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
