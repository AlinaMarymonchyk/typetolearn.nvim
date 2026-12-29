-- typetolearn: the typing session engine — ghost text rendering and the
-- InsertCharPre keystroke interception that makes the user type the change.
local M = require("typetolearn.state")
local api = vim.api
local ns = api.nvim_create_namespace("typetolearn")
local _dbg = M._dbg

-- ============================================================================
-- Ghost text rendering (on blank lines — buffer has "" where user types)
-- ============================================================================

function M._render_ghost(session)
  api.nvim_buf_clear_namespace(session.bufnr, ns, 0, -1)

  for i, line in ipairs(session.lines) do
    local line_idx = session.start_line + i - 1
    local is_current = (i - 1 == session.current_line)
    local is_done = (i - 1 < session.current_line)

    if is_done then
      -- already typed into buffer
    elseif is_current then
      local remaining = line:sub(session.current_col + 1)
      if #remaining > 0 then
        api.nvim_buf_set_extmark(session.bufnr, ns, line_idx, session.current_col, {
          virt_text = { { remaining, M.config.ghost_hl } },
          virt_text_pos = "overlay",
          hl_mode = "combine",
        })
      end
    else
      if #line > 0 then
        api.nvim_buf_set_extmark(session.bufnr, ns, line_idx, 0, {
          virt_text = { { line, M.config.ghost_hl } },
          virt_text_pos = "overlay",
          hl_mode = "combine",
        })
      end
    end
  end
end

-- ============================================================================
-- Typing session (blank-out approach: lines are blanked, user types to fill)
-- ============================================================================

function M.start_session(bufnr, start_line, lines, opts)
  opts = opts or {}

  if M.active_session then
    M.cancel_session()
  end

  -- Trim trailing empty lines
  while #lines > 0 and lines[#lines] == "" do
    table.remove(lines)
  end

  if #lines == 0 then
    if opts.on_complete then opts.on_complete() end
    return
  end

  local session = {
    bufnr = bufnr,
    lines = lines,
    start_line = start_line,
    current_line = 0,
    current_col = 0,
    on_complete = opts.on_complete or function() end,
    keep_insert_on_complete = opts.keep_insert_on_complete == true,
    total_chars = 0,
    typed_chars = 0,
    errors = 0,
  }

  for _, line in ipairs(lines) do
    session.total_chars = session.total_chars + #line + 1
  end

  M.active_session = session

  api.nvim_set_option_value("modifiable", true, { buf = bufnr })

  -- Blank lines if not already blanked by caller
  if not opts.lines_already_blank then
    local blank_lines = {}
    for _ = 1, #lines do
      table.insert(blank_lines, "")
    end
    api.nvim_buf_set_lines(bufnr, start_line, start_line, false, blank_lines)
  end

  M._render_ghost(session)
  api.nvim_win_set_cursor(0, { start_line + 1, 0 })
  vim.cmd("startinsert")
  M._attach_keys(session)
  M._echo("Type the ghost text. [Esc] to skip.", "MoreMsg")
end

-- ============================================================================
-- Key handling
-- ============================================================================

function M._attach_keys(session)
  local group = api.nvim_create_augroup("TypeToLearn", { clear = true })

  api.nvim_create_autocmd("BufEnter", {
    group = group,
    buffer = session.bufnr,
    callback = function()
      if M.active_session and M.active_session.bufnr == session.bufnr then
        local buf_line = session.start_line + session.current_line
        pcall(api.nvim_win_set_cursor, 0, { buf_line + 1, session.current_col })
        vim.schedule(function()
          if M.active_session then vim.cmd("startinsert") end
        end)
      end
    end,
  })

  api.nvim_create_autocmd("InsertCharPre", {
    group = group,
    buffer = session.bufnr,
    callback = function()
      if not M.active_session then return end
      local char = vim.v.char
      vim.v.char = ""
      vim.schedule(function()
        M._on_char(char)
      end)
    end,
  })

  vim.keymap.set("i", "<CR>", function()
    if M.active_session then M._on_enter() end
  end, { buffer = session.bufnr, noremap = true })

  vim.keymap.set("i", "<BS>", function()
    if M.active_session then M._on_backspace() end
  end, { buffer = session.bufnr, noremap = true })

  vim.keymap.set("i", "<Tab>", function()
    if not M.active_session then return end
    local sw = vim.bo[session.bufnr].shiftwidth
    if sw == 0 then sw = 4 end
    if vim.bo[session.bufnr].expandtab then
      for _ = 1, sw do M._on_char(" ") end
    else
      M._on_char("\t")
    end
  end, { buffer = session.bufnr, noremap = true })

  vim.keymap.set("i", "<Esc>", function()
    if M.active_session then M.cancel_session() end
  end, { buffer = session.bufnr, noremap = true })

  vim.keymap.set("i", "<C-y>", function()
    if M.active_session then M.skip_session() end
  end, { buffer = session.bufnr, noremap = true })

  vim.keymap.set("i", "<C-l>", function()
    if M.active_session then M._accept_line() end
  end, { buffer = session.bufnr, noremap = true })
end

function M._on_char(char)
  local s = M.active_session
  if not s then return end

  local expected_line = s.lines[s.current_line + 1]
  if not expected_line then return end

  local expected_char = expected_line:sub(s.current_col + 1, s.current_col + 1)

  if char == expected_char then
    local buf_line = s.start_line + s.current_line
    local current_text = api.nvim_buf_get_lines(s.bufnr, buf_line, buf_line + 1, false)[1] or ""
    api.nvim_buf_set_lines(s.bufnr, buf_line, buf_line + 1, false, { current_text .. char })
    s.current_col = s.current_col + 1
    s.typed_chars = s.typed_chars + 1

    if s.current_col >= #expected_line and s.current_line >= #s.lines - 1 then
      M._complete_session()
      return
    end

    api.nvim_win_set_cursor(0, { buf_line + 1, s.current_col })
    M._render_ghost(s)
  else
    s.errors = s.errors + 1
    M._flash_error(s)
  end
end

function M._on_enter()
  local s = M.active_session
  if not s then return end
  local expected_line = s.lines[s.current_line + 1]

  if s.current_col >= #expected_line then
    s.current_line = s.current_line + 1
    s.current_col = 0
    s.typed_chars = s.typed_chars + 1

    if s.current_line >= #s.lines then
      M._complete_session()
      return
    end

    local buf_line = s.start_line + s.current_line
    api.nvim_win_set_cursor(0, { buf_line + 1, 0 })
    M._render_ghost(s)
  else
    M._flash_error(s)
  end
end

function M._accept_line()
  local s = M.active_session
  if not s then return end
  local expected_line = s.lines[s.current_line + 1]
  if not expected_line then return end

  local remainder = expected_line:sub(s.current_col + 1)
  local buf_line = s.start_line + s.current_line
  local current_text = api.nvim_buf_get_lines(s.bufnr, buf_line, buf_line + 1, false)[1] or ""
  api.nvim_buf_set_lines(s.bufnr, buf_line, buf_line + 1, false, { current_text .. remainder })
  s.current_col = #expected_line
  s.typed_chars = s.typed_chars + #remainder

  if s.current_line >= #s.lines - 1 then
    M._complete_session()
    return
  end

  s.current_line = s.current_line + 1
  s.current_col = 0
  s.typed_chars = s.typed_chars + 1
  local next_buf_line = s.start_line + s.current_line
  api.nvim_win_set_cursor(0, { next_buf_line + 1, 0 })
  M._render_ghost(s)
end

function M._on_backspace()
  local s = M.active_session
  if not s then return end
  if s.current_col > 0 then
    s.current_col = s.current_col - 1
    local buf_line = s.start_line + s.current_line
    local current_text = api.nvim_buf_get_lines(s.bufnr, buf_line, buf_line + 1, false)[1] or ""
    if #current_text > 0 then
      api.nvim_buf_set_lines(s.bufnr, buf_line, buf_line + 1, false, { current_text:sub(1, -2) })
    end
    api.nvim_win_set_cursor(0, { buf_line + 1, math.max(0, s.current_col) })
    M._render_ghost(s)
  end
end

-- ============================================================================
-- Session lifecycle
-- ============================================================================

function M._complete_session()
  local s = M.active_session
  if not s then return end
  _dbg("COMPLETE_SESSION: bufnr=" .. s.bufnr .. " line=" .. s.current_line .. "/" .. #s.lines)
  M._cleanup(s, { keep_insert = s.keep_insert_on_complete })
  local accuracy = s.typed_chars > 0 and math.floor((s.typed_chars / (s.typed_chars + s.errors)) * 100) or 0
  M._echo(string.format("Done! %d chars, %d errors, %d%% accuracy", s.typed_chars, s.errors, accuracy), "MoreMsg")
  s.on_complete()
  M.active_session = nil
end

function M._cleanup(session, opts)
  opts = opts or {}
  api.nvim_buf_clear_namespace(session.bufnr, ns, 0, -1)
  pcall(api.nvim_del_augroup_by_name, "TypeToLearn")
  pcall(vim.keymap.del, "i", "<CR>", { buffer = session.bufnr })
  pcall(vim.keymap.del, "i", "<BS>", { buffer = session.bufnr })
  pcall(vim.keymap.del, "i", "<Tab>", { buffer = session.bufnr })
  pcall(vim.keymap.del, "i", "<Esc>", { buffer = session.bufnr })
  pcall(vim.keymap.del, "i", "<C-y>", { buffer = session.bufnr })
  pcall(vim.keymap.del, "i", "<C-l>", { buffer = session.bufnr })
  if not opts.keep_insert then
    vim.cmd("stopinsert")
  end
end

function M._flash_error(session)
  local buf_line = session.start_line + session.current_line
  local col = session.current_col
  local ok, id = pcall(api.nvim_buf_set_extmark, session.bufnr, ns, buf_line, col, {
    end_col = col + 1,
    hl_group = M.config.error_hl,
    priority = 200,
  })
  if ok then
    vim.defer_fn(function()
      pcall(api.nvim_buf_del_extmark, session.bufnr, ns, id)
    end, 200)
  end
end
