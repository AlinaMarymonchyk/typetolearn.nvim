local api = vim.api
local h = require("helpers")

describe("typetolearn setup", function()
  local tt
  local bufs

  before_each(function()
    tt, bufs = h.reset()
  end)

  after_each(h.cleanup)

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

  it("writes the debug log only when the debug option is set", function()
    tt._log_file = vim.fn.tempname()

    tt._dbg("quiet")
    assert.is_nil(io.open(tt._log_file, "r"))

    tt.config.debug = true
    tt._dbg("loud")
    local f = io.open(tt._log_file, "r")
    assert.is_not_nil(f)
    assert.matches("loud", f:read("*a"))
    f:close()
    os.remove(tt._log_file)
  end)
end)
