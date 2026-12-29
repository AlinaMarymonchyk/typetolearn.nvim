local api = vim.api
local h = require("helpers")

describe("typetolearn file watch fallback", function()
  local tt
  local bufs
  local path
  local wait_for, spy_intercepts = h.wait_for, h.spy_intercepts

  before_each(function()
    tt, bufs = h.reset()
    path = vim.fn.tempname()
    vim.fn.writefile({ "old" }, path)
    tt._start_file_watching()
  end)

  after_each(function()
    pcall(api.nvim_del_augroup_by_name, "TypeToLearnWatch")
    h.cleanup()
    os.remove(path)
  end)

  local function open_file()
    vim.cmd("edit " .. vim.fn.fnameescape(path))
    local buf = api.nvim_get_current_buf()
    table.insert(bufs, buf)
    return buf
  end

  it("snapshots a file when it is opened", function()
    local buf = open_file()
    assert.are.same({ "old" }, tt._file_snapshots[api.nvim_buf_get_name(buf)])
  end)

  it("intercepts a change that reached the file from outside", function()
    local calls = spy_intercepts()
    local buf = open_file()
    local name = api.nvim_buf_get_name(buf)

    -- Neovim has reloaded the buffer from disk when FileChangedShellPost fires.
    api.nvim_buf_set_lines(buf, 0, -1, false, { "new" })
    api.nvim_exec_autocmds("FileChangedShellPost", { buffer = buf })

    assert.is_true(wait_for(function() return #calls > 0 end, 1000), "an outside change should be intercepted")
    assert.equals(1, #calls)
    assert.equals(name, calls[1].path)
    assert.are.same({ "old" }, calls[1].old)
    assert.are.same({ "new" }, calls[1].new)
  end)

  it("ignores an outside change during an active session", function()
    local calls = spy_intercepts()
    local buf = open_file()

    tt.active_session = { bufnr = buf }
    api.nvim_exec_autocmds("FileChangedShellPost", { buffer = buf })
    vim.wait(300)
    tt.active_session = nil

    assert.equals(0, #calls)
  end)
end)
