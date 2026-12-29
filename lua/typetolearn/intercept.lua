-- typetolearn: turning a file change into (possibly queued, multi-range) typing
-- sessions, plus the session-resolution paths (skip / cancel / force-finish).
local M = require("typetolearn.state")
local api = vim.api
local _dbg = M._dbg

-- Persist a buffer to disk without firing our own autocmds, then re-detect ft.
local function _write_buf(bufnr)
  pcall(api.nvim_buf_call, bufnr, function()
    vim.cmd("silent! noautocmd write!")
    vim.cmd("filetype detect")
  end)
end

-- ============================================================================
-- Diff: use vim.diff for reliable hunk computation
-- ============================================================================

function M._compute_hunks(old_lines, new_lines)
  if #old_lines == 0 then
    return { { old_start = 0, old_count = 0, new_start = 0, new_lines = new_lines } }
  end

  local old_text = table.concat(old_lines, "\n") .. "\n"
  local new_text = table.concat(new_lines, "\n") .. "\n"
  local indices = vim.diff(old_text, new_text, { result_type = "indices" })

  local hunks = {}
  for _, idx in ipairs(indices) do
    local start_a, count_a, start_b, count_b = idx[1], idx[2], idx[3], idx[4]
    local hunk_new_lines = {}
    for i = start_b, start_b + count_b - 1 do
      table.insert(hunk_new_lines, new_lines[i])
    end
    table.insert(hunks, {
      old_start = start_a - 1,
      old_count = count_a,
      new_start = start_b - 1,
      new_lines = hunk_new_lines,
    })
  end
  return hunks
end

function M.skip_session()
  local s = M.active_session
  if not s then return end
  M._cleanup(s)
  -- Restore full buffer content (all ranges, not just current)
  local state = M._intercept_state
  if state and api.nvim_buf_is_valid(state.bufnr) then
    api.nvim_buf_set_lines(state.bufnr, 0, -1, false, state.new_lines)
    _write_buf(state.bufnr)
  end
  M._intercept_state = nil
  M._echo("Skipped — changes applied.", "WarningMsg")
  M.active_session = nil
  M._process_next_queued()
end

function M.cancel_session()
  local s = M.active_session
  if not s then return end
  -- Revert to original content (undo the changes)
  local state = M._intercept_state
  if state and api.nvim_buf_is_valid(state.bufnr) then
    api.nvim_buf_set_lines(state.bufnr, 0, -1, false, state.old_lines)
  end
  -- Clean up extmarks, keymaps, insert mode AFTER restoring content
  M._cleanup(s)
  if state and api.nvim_buf_is_valid(state.bufnr) then
    _write_buf(state.bufnr)
  end
  M._intercept_state = nil
  M._echo("Cancelled — changes reverted.", "WarningMsg")
  M.active_session = nil
  M._process_next_queued()
end

-- Drain one change from the intercept queue. Defer briefly so any in-flight
-- buffer writes / autocmds settle. Peek-then-pop inside the deferred callback
-- so the queue stays non-empty across the delay (the open_diff_blocking gate
-- watches active_session/_intercept_state/queue length to know when to release).
function M._process_next_queued()
  if #M._intercept_queue == 0 then return end
  vim.defer_fn(function()
    local next_change = table.remove(M._intercept_queue, 1)
    if not next_change then return end
    _dbg("DRAIN: starting queued change, " .. #M._intercept_queue .. " remaining after this")
    M._intercept_change(next_change.file_path, next_change.old_lines, next_change.new_lines)
  end, 200)
end

-- Force-finish the session: fill in remaining text, write, clear modified.
-- Used when a new diff comes in during an active typing session.
function M._force_finish_session()
  local s = M.active_session
  if not s then return end
  _dbg("FORCE_FINISH: restoring full buffer content")
  M._cleanup(s)
  -- Restore full buffer content (all ranges)
  local state = M._intercept_state
  if state and api.nvim_buf_is_valid(state.bufnr) then
    api.nvim_buf_set_lines(state.bufnr, 0, -1, false, state.new_lines)
    _write_buf(state.bufnr)
  end
  M._intercept_state = nil
  M.active_session = nil
end

-- ============================================================================
-- Intercept a change: blank changed lines, show ghost text for typing
-- ============================================================================

function M._intercept_change(file_path, old_lines, new_lines)
  _dbg("INTERCEPT: path=" .. tostring(file_path) .. " old=" .. #old_lines .. " new=" .. #new_lines
    .. " active_session=" .. tostring(M.active_session ~= nil))
  if not file_path then return end
  if #old_lines == 0 and #new_lines == 0 then return end

  -- If a session/intercept is in flight, queue this change so it runs
  -- after the current one completes. Drained from process_range's all-done
  -- branch and from skip_session/cancel_session.
  if M.active_session or M._intercept_state then
    if M.active_session and not api.nvim_buf_is_valid(M.active_session.bufnr) then
      M.active_session = nil
    else
      _dbg("INTERCEPT: queuing (in-flight session) — queue size now " .. (#M._intercept_queue + 1))
      table.insert(M._intercept_queue, {
        file_path = file_path,
        old_lines = old_lines,
        new_lines = new_lines,
      })
      return
    end
  end

  -- Compute hunks
  local diff_ok, hunks = pcall(M._compute_hunks, old_lines, new_lines)
  if not diff_ok then
    M._echo("Diff error: " .. tostring(hunks), "ErrorMsg")
    return
  end

  local type_hunks = {}
  for _, hunk in ipairs(hunks) do
    if #hunk.new_lines > 0 then
      table.insert(type_hunks, hunk)
    end
  end
  if #type_hunks == 0 then return end

  local function find_normal_window()
    for _, win in ipairs(api.nvim_list_wins()) do
      if api.nvim_win_is_valid(win) then
        local buf = api.nvim_win_get_buf(win)
        local bt = vim.bo[buf].buftype
        local cfg = api.nvim_win_get_config(win)
        local is_float = cfg.relative and cfg.relative ~= ""
        if not is_float and bt ~= "terminal" and bt ~= "nofile" then
          return win
        end
      end
    end
    return nil
  end

  -- Find or open the buffer
  local target_bufnr = vim.fn.bufnr(file_path)
  if target_bufnr == -1 or not api.nvim_buf_is_valid(target_bufnr) then
    local normal_win = find_normal_window()
    if normal_win then api.nvim_set_current_win(normal_win) end
    vim.cmd("edit " .. vim.fn.fnameescape(file_path))
    target_bufnr = api.nvim_get_current_buf()
  end

  if not api.nvim_buf_is_loaded(target_bufnr) then
    vim.fn.bufload(target_bufnr)
  end

  -- Reload from disk to get the NEW content Claude wrote
  pcall(api.nvim_buf_call, target_bufnr, function()
    vim.cmd("silent! edit!")
  end)

  -- Verify buffer line count matches expected new content
  local buf_line_count = api.nvim_buf_line_count(target_bufnr)
  _dbg("BUFFER_LINES: " .. buf_line_count .. " expected=" .. #new_lines)

  -- If buffer doesn't match new_lines, set it directly
  if buf_line_count ~= #new_lines then
    _dbg("BUFFER_MISMATCH: setting buffer to new_lines directly (" .. buf_line_count .. " -> " .. #new_lines .. ")")
    api.nvim_set_option_value("modifiable", true, { buf = target_bufnr })
    api.nvim_buf_set_lines(target_bufnr, 0, -1, false, new_lines)
  end

  -- Focus the buffer's window
  local win_id = nil
  for _, win in ipairs(api.nvim_list_wins()) do
    if api.nvim_win_get_buf(win) == target_bufnr then
      win_id = win
      break
    end
  end
  if win_id then
    api.nvim_set_current_win(win_id)
  else
    local normal_win = find_normal_window()
    if normal_win then api.nvim_set_current_win(normal_win) end
    vim.cmd("edit " .. vim.fn.fnameescape(file_path))
    target_bufnr = api.nvim_get_current_buf()
  end

  api.nvim_set_option_value("modifiable", true, { buf = target_bufnr })

  -- Build type_ranges: split hunks into sub-ranges of contiguous non-empty lines
  local type_ranges = {}
  for _, hunk in ipairs(type_hunks) do
    local i = 1
    while i <= #hunk.new_lines do
      if hunk.new_lines[i] == "" then
        i = i + 1
      else
        local range_start = i
        local range_lines = {}
        while i <= #hunk.new_lines and hunk.new_lines[i] ~= "" do
          table.insert(range_lines, hunk.new_lines[i])
          i = i + 1
        end
        table.insert(type_ranges, {
          new_start = hunk.new_start + range_start - 1,
          new_lines = range_lines,
        })
      end
    end
  end

  if #type_ranges == 0 then return end

  -- Store state so cancel/skip can restore the full buffer
  M._intercept_state = { bufnr = target_bufnr, old_lines = old_lines, new_lines = new_lines }

  -- Blank out only the non-empty lines in the buffer
  for _, range in ipairs(type_ranges) do
    local blanks = {}
    for _ = 1, #range.new_lines do
      table.insert(blanks, "")
    end
    pcall(api.nvim_buf_set_lines, target_bufnr,
      range.new_start, range.new_start + #range.new_lines, false, blanks)
  end

  -- Process ranges sequentially
  local function process_range(idx)
    if idx > #type_ranges then
      -- All done — restore full content, write to disk, clear modified
      _dbg("ALL_RANGES_DONE: restoring full content and writing")
      api.nvim_buf_set_lines(target_bufnr, 0, -1, false, new_lines)
      _write_buf(target_bufnr)
      M._intercept_state = nil
      if #M._intercept_queue > 0 then
        M._echo(string.format("Change typed (%d more queued)", #M._intercept_queue), "MoreMsg")
      else
        M._echo("All changes typed!", "MoreMsg")
      end
      M._process_next_queued()
      return
    end

    local range = type_ranges[idx]
    M.start_session(target_bufnr, range.new_start, range.new_lines, {
      lines_already_blank = true,
      keep_insert_on_complete = idx < #type_ranges or #M._intercept_queue > 0,
      on_complete = function()
        vim.defer_fn(function()
          process_range(idx + 1)
        end, 300)
      end,
    })
  end

  M._echo(
    string.format("Type %d change(s) for %s", #type_ranges, vim.fn.fnamemodify(file_path, ":t")),
    "MoreMsg"
  )
  process_range(1)
end
