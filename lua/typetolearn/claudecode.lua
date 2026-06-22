-- typetolearn: hook into claudecode.nvim's diff accept/reject to intercept changes.
local M = require("typetolearn.state")
local _dbg = M._dbg

-- Drop a single trailing empty element (left by a trailing newline after split).
local function _drop_trailing_blank(lines)
  if #lines > 0 and lines[#lines] == "" then
    table.remove(lines)
  end
  return lines
end

-- Read a file's lines, chomping the trailing blank. Returns nil if unreadable.
local function _read_file_lines(path)
  local f = path and io.open(path, "r")
  if not f then return nil end
  local content = f:read("*a")
  f:close()
  return _drop_trailing_blank(vim.split(content, "\n"))
end

local function _lines_equal(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do
    if a[i] ~= b[i] then return false end
  end
  return true
end

-- ============================================================================
-- Hook into claudecode.nvim
-- ============================================================================

function M._hook_claudecode()
  if M._hooked then return end

  local ok, claude_diff = pcall(require, "claudecode.diff")
  if not ok then return end

  if not claude_diff.open_diff_blocking or not claude_diff.close_diff_by_tab_name then
    return
  end

  M._hooked = true
  M._echo("Hooked into claudecode.nvim!", "MoreMsg")

  M._diff_data = {}
  -- Per file_path: { original = <content before this burst>, gen = <counter> }.
  -- Used to debounce/coalesce a burst of rapid edits into one net change.
  local bursts = {}

  -- Patch open_diff_blocking: capture data AND force-finish any active session
  -- so the buffer is clean for claudecode's dirty-buffer check.
  local original_open = claude_diff.open_diff_blocking
  claude_diff.open_diff_blocking = function(old_file_path, new_file_path, new_file_contents, tab_name)
    _dbg("OPEN_DIFF: tab=" .. tostring(tab_name) .. " path=" .. tostring(old_file_path))

    -- Serialize: give any in-flight typing session / queued changes a chance to
    -- finish before this diff is set up. This wait MUST be bounded: a human-driven
    -- typing session can take arbitrarily long (or stall), and blocking Neovim's
    -- main loop on it deadlocks the editor (the wait blocks the very keystrokes
    -- that would finish the session). When the wait expires we proceed anyway —
    -- the new change still gets queued by _intercept_change and typed in order.
    if M.active_session or M._intercept_state or #M._intercept_queue > 0 then
      _dbg("OPEN_DIFF: waiting (bounded) for in-flight session/queue to drain")
      local drained = vim.wait(2000, function()
        return M.active_session == nil
          and M._intercept_state == nil
          and #M._intercept_queue == 0
      end, 50)
      _dbg("OPEN_DIFF: " .. (drained and "drained, proceeding" or "wait timed out, proceeding anyway"))
    end

    -- Capture diff data (read old from disk AFTER finishing session, so it's current)
    pcall(function()
      local old_lines = _read_file_lines(old_file_path) or {}
      local new_lines = new_file_contents
        and _drop_trailing_blank(vim.split(new_file_contents, "\n"))
        or {}

      M._diff_data[tab_name] = {
        old_file_path = old_file_path,
        old_lines = old_lines,
        new_lines = new_lines,
      }
      _dbg("OPEN_DIFF_CAPTURED: old=" .. #old_lines .. " new=" .. #new_lines)
    end)

    return original_open(old_file_path, new_file_path, new_file_contents, tab_name)
  end

  -- Patch close_diff_by_tab_name
  local original_close = claude_diff.close_diff_by_tab_name
  claude_diff.close_diff_by_tab_name = function(tab_name)
    _dbg("CLOSE: tab=" .. tostring(tab_name) .. " has_data=" .. tostring(M._diff_data[tab_name] ~= nil))
    local captured = nil
    pcall(function()
      captured = M._diff_data[tab_name]
      M._diff_data[tab_name] = nil
    end)

    local result = original_close(tab_name)

    _dbg("CLOSE_AFTER: captured=" .. tostring(captured ~= nil)
      .. " accepted_in_nvim=" .. tostring(captured and captured._accepted_in_nvim))

    -- Debounce per file. AI edits arrive faster than a human can type, often
    -- several to the same file (74->75->76->77). Intercepting each one piles up
    -- and clobbers in-flight sessions, so instead we wait until the file stops
    -- changing, then make the user type ONE net change: the file's pre-burst
    -- content vs its settled content on disk. Re-reading disk after the quiet
    -- period also avoids racing the CLI's write. Timer-based, never blocks.
    if captured and captured.old_file_path and not captured._accepted_in_nvim then
      local path = captured.old_file_path
      if not bursts[path] then
        bursts[path] = { original = captured.old_lines }
      end
      bursts[path].gen = (bursts[path].gen or 0) + 1
      local gen = bursts[path].gen
      local debounce_ms = M.config.burst_debounce_ms or 1500
      vim.defer_fn(function()
        local cur = bursts[path]
        if not cur or cur.gen ~= gen then return end -- a newer edit reset the debounce
        bursts[path] = nil
        pcall(function()
          local final = _read_file_lines(path)
          if not final then
            _dbg("DEBOUNCE: " .. path .. " unreadable — skipping")
          elseif _lines_equal(cur.original, final) then
            _dbg("DEBOUNCE: " .. path .. " net unchanged (rejected/no-op) — not intercepting")
          else
            _dbg("DEBOUNCE: " .. path .. " settled (" .. #cur.original .. " -> " .. #final .. ") — intercepting net change")
            M._intercept_change(path, cur.original, final)
          end
        end)
      end, debounce_ms)
    end

    return result
  end

  -- Patch _resolve_diff_as_saved
  local original_resolve = claude_diff._resolve_diff_as_saved
  claude_diff._resolve_diff_as_saved = function(tab_name, buffer_id)
    _dbg("RESOLVE_SAVED: tab=" .. tostring(tab_name) .. " has_data=" .. tostring(M._diff_data[tab_name] ~= nil))
    local captured = nil
    pcall(function()
      captured = M._diff_data[tab_name]
      if captured then captured._accepted_in_nvim = true end
    end)

    original_resolve(tab_name, buffer_id)

    if captured then
      pcall(function() M._diff_data[tab_name] = nil end)
      vim.defer_fn(function()
        pcall(function()
          M._intercept_change(captured.old_file_path, captured.old_lines, captured.new_lines)
        end)
      end, 800)
    end
  end
end
