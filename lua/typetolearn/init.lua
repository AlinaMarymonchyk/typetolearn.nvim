-- typetolearn.nvim
-- Force yourself to type AI-suggested code changes instead of just accepting them.
-- Hooks into claudecode.nvim's diff acceptance to intercept changes.

local M = require("typetolearn.state")

-- Attach the submodules to the shared table M. They only define methods, so
-- load order does not matter; all must be loaded before setup() runs.
require("typetolearn.session")
require("typetolearn.intercept")
require("typetolearn.claudecode")
require("typetolearn.watch")

local api = vim.api

local defaults = {
  ghost_hl = "Comment",
  error_hl = "DiagnosticError",
  -- How long a file must be quiet (ms) before a burst of Claude edits is
  -- coalesced into one net change to type. Lower = react sooner but risk
  -- splitting a burst; higher = wait longer before typing.
  burst_debounce_ms = 1500,
  -- Write a debug log to stdpath("log")/typetolearn.log.
  debug = false,
}

-- ============================================================================
-- Commands
-- ============================================================================

function M._register_commands()
  api.nvim_create_user_command(
    "TypeToLearnSkip",
    function() M.skip_session() end,
    { desc = "Skip current typing session" }
  )

  api.nvim_create_user_command(
    "TypeToLearnCancel",
    function() M.cancel_session() end,
    { desc = "Cancel current typing session" }
  )

  api.nvim_create_user_command("TypeToLearnDemo", function()
    local bufnr = api.nvim_get_current_buf()
    local cursor = api.nvim_win_get_cursor(0)
    M.start_session(bufnr, cursor[1] - 1, {
      "def hello(name: str) -> None:",
      '    print(f"Hello, {name}")',
      "",
      "hello('world')",
    })
  end, { desc = "Run a typing demo" })
end

-- ============================================================================
-- Setup
-- ============================================================================

function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", defaults, opts or {})
  M._register_commands()
  M._start_file_watching()
  M._hook_claudecode()

  if not M._hooked then
    for _, delay in ipairs({ 500, 1000, 2000, 5000 }) do
      vim.defer_fn(function()
        if not M._hooked then M._hook_claudecode() end
      end, delay)
    end

    local retry_group = api.nvim_create_augroup("TypeToLearnRetry", { clear = true })
    api.nvim_create_autocmd("User", {
      group = retry_group,
      pattern = "LazyLoad",
      callback = function()
        if not M._hooked then vim.defer_fn(function() M._hook_claudecode() end, 200) end
        if M._hooked then
          pcall(api.nvim_del_augroup_by_name, "TypeToLearnRetry")
          return true
        end
      end,
    })
    api.nvim_create_autocmd({ "VimEnter", "BufEnter" }, {
      group = retry_group,
      callback = function()
        if not M._hooked then M._hook_claudecode() end
        if M._hooked then
          pcall(api.nvim_del_augroup_by_name, "TypeToLearnRetry")
          return true
        end
      end,
    })
  end
end

return M
