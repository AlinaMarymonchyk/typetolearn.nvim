-- typetolearn: fallback trigger — watch buffers/files for external changes.
local M = require("typetolearn.state")
local api = vim.api

-- ============================================================================
-- Fallback: file watching
-- ============================================================================

function M._start_file_watching()
  M._file_snapshots = {}

  local group = api.nvim_create_augroup("TypeToLearnWatch", { clear = true })

  -- Snapshot on every event that establishes/refreshes a buffer's "current state":
  --   BufReadPost  — existing file opened from disk
  --   BufNewFile   — brand-new file (no disk content yet); snapshot is [""]
  --   BufWritePost — buffer just written; refresh snapshot to match disk
  --   BufFilePost  — buffer's filename changed (e.g. :saveas); snapshot under new name
  -- Without BufNewFile, files created in this session would never get a snapshot
  -- until first save, and FileChangedShellPost would silently no-op for them.
  api.nvim_create_autocmd({ "BufReadPost", "BufNewFile", "BufWritePost", "BufFilePost" }, {
    group = group,
    callback = function(ev)
      if M.active_session then return end
      if vim.bo[ev.buf].buftype ~= "" then return end -- skip terminal/quickfix/etc.
      local name = api.nvim_buf_get_name(ev.buf)
      if name ~= "" then
        M._file_snapshots[name] = api.nvim_buf_get_lines(ev.buf, 0, -1, false)
      end
    end,
  })

  api.nvim_create_autocmd("FileChangedShellPost", {
    group = group,
    callback = function(ev)
      vim.defer_fn(function()
        if M.active_session then return end
        local filepath = api.nvim_buf_get_name(ev.buf)
        local old_lines = M._file_snapshots[filepath]
        if not old_lines then return end
        local new_lines = api.nvim_buf_get_lines(ev.buf, 0, -1, false)
        M._file_snapshots[filepath] = nil
        M._intercept_change(filepath, old_lines, new_lines)
      end, 100)
    end,
  })

  api.nvim_create_autocmd("FocusGained", {
    group = group,
    callback = function()
      if not M.active_session then vim.cmd("silent! checktime") end
    end,
  })
end
