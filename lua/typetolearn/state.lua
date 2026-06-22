-- typetolearn: shared module table. Every submodule does
--   local M = require("typetolearn.state")
-- and attaches its functions to this same table, so state (active_session,
-- intercept queue, config) is shared without passing it around.
local M = {}
local api = vim.api
M.active_session = nil
M._intercept_state = nil -- { bufnr, old_lines, new_lines } for full-buffer restore on cancel/skip
M._intercept_queue = {}  -- pending intercept_change calls when a session is active
M.config = {}
M._hooked = false

-- Debug log to file (temporary — remove after debugging)
local _log_file = "/tmp/typetolearn_debug.log"
local function _dbg(msg)
  local f = io.open(_log_file, "a")
  if f then
    f:write(os.date("%H:%M:%S") .. " " .. msg .. "\n")
    f:close()
  end
end
M._dbg = _dbg

function M._echo(msg, hl)
  api.nvim_echo({ { "[type-to-learn] " .. msg, hl or "Normal" } }, true, {})
end

return M
