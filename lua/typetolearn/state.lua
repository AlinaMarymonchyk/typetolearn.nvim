-- typetolearn: shared module table. Every submodule does
--   local M = require("typetolearn.state")
-- and attaches its functions to this same table, so state (active_session,
-- intercept queue, config) is shared without passing it around.
local M = {}
local api = vim.api
M.active_session = nil
M._intercept_state = nil -- { bufnr, old_lines, new_lines } for full-buffer restore on cancel/skip
M._intercept_queue = {} -- pending intercept_change calls when a session is active
M.config = {}
M._hooked = false

-- Debug log, written only when the `debug` option is set.
M._log_file = vim.fn.stdpath("log") .. "/typetolearn.log"
local function _dbg(msg)
  if not M.config.debug then return end
  local f = io.open(M._log_file, "a")
  if f then
    f:write(os.date("%H:%M:%S") .. " " .. msg .. "\n")
    f:close()
  end
end
M._dbg = _dbg

function M._echo(msg, hl) api.nvim_echo({ { "[type-to-learn] " .. msg, hl or "Normal" } }, true, {}) end

return M
