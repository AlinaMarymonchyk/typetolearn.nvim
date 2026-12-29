local api = vim.api
local h = require("helpers")

describe("typetolearn change interception", function()
  local tt
  local bufs
  local path
  local type_keys, wait_for = h.type_keys, h.wait_for

  local function write_file(lines) vim.fn.writefile(lines, path) end

  -- Play a change the way it arrives in real use: the new content is already on
  -- disk when the plugin is told about it.
  local function intercept(old_lines, new_lines)
    write_file(old_lines)
    vim.cmd("edit " .. vim.fn.fnameescape(path))
    local buf = api.nvim_get_current_buf()
    table.insert(bufs, buf)
    write_file(new_lines)
    tt._intercept_change(path, old_lines, new_lines)
    return buf
  end

  before_each(function()
    tt, bufs = h.reset()
    path = vim.fn.tempname()
  end)

  after_each(function()
    h.cleanup()
    os.remove(path)
  end)

  it("computes one hunk for a changed line", function()
    local hunks = tt._compute_hunks({ "a", "b", "c" }, { "a", "x", "c" })
    assert.equals(1, #hunks)
    assert.equals(1, hunks[1].old_start)
    assert.equals(1, hunks[1].old_count)
    assert.equals(1, hunks[1].new_start)
    assert.are.same({ "x" }, hunks[1].new_lines)
  end)

  it("treats a new file as one hunk with all its lines", function()
    local hunks = tt._compute_hunks({}, { "a", "b" })
    assert.equals(1, #hunks)
    assert.are.same({ "a", "b" }, hunks[1].new_lines)
  end)

  it("blanks only the changed line and starts a session for it", function()
    local buf = intercept({ "keep", "old" }, { "keep", "new" })

    assert.is_not_nil(tt.active_session)
    assert.are.same({ "new" }, tt.active_session.lines)
    assert.equals(1, tt.active_session.start_line)
    assert.are.same({ "keep", "" }, api.nvim_buf_get_lines(buf, 0, -1, false))
  end)

  it("writes the change to disk once it is typed", function()
    local buf = intercept({ "keep", "old" }, { "keep", "new" })

    type_keys("new")
    assert.is_true(
      wait_for(function() return tt.active_session == nil and tt._intercept_state == nil end, 2000),
      "the change should be finished after the last character"
    )
    assert.are.same({ "keep", "new" }, api.nvim_buf_get_lines(buf, 0, -1, false))
    assert.are.same({ "keep", "new" }, vim.fn.readfile(path))
  end)

  it("reverts the buffer and the file when the session is cancelled", function()
    local buf = intercept({ "keep", "old" }, { "keep", "new" })

    tt.cancel_session()

    assert.is_nil(tt.active_session)
    assert.are.same({ "keep", "old" }, api.nvim_buf_get_lines(buf, 0, -1, false))
    assert.are.same({ "keep", "old" }, vim.fn.readfile(path))
  end)

  it("does not ask to type empty lines", function()
    local buf = intercept({ "keep" }, { "keep", "one", "", "two" })

    assert.are.same({ "one" }, tt.active_session.lines)
    assert.are.same({ "keep", "", "", "" }, api.nvim_buf_get_lines(buf, 0, -1, false))
  end)

  it("starts no session for a change that only deletes lines", function()
    intercept({ "a", "b" }, { "a" })
    assert.is_nil(tt.active_session)
    assert.is_nil(tt._intercept_state)
  end)

  it("queues a change that arrives during an active session", function()
    intercept({ "keep", "old" }, { "keep", "new" })
    local first = tt.active_session

    tt._intercept_change("/tmp/ttl_other", { "x" }, { "y" })

    assert.equals(first, tt.active_session)
    assert.equals(1, #tt._intercept_queue)
    assert.equals("/tmp/ttl_other", tt._intercept_queue[1].file_path)
  end)
end)
