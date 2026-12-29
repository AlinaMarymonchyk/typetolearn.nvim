-- Shared helpers for the typetolearn.nvim integration tests.
--
-- These drive a REAL headless Neovim: they enter insert mode and feed genuine
-- keystrokes so the actual InsertCharPre -> _on_char chain runs, and they assert on
-- the actual extmarks the plugin renders. Nothing here calls _on_char or
-- _render_ghost directly, so a regression in the rendering or the key interception
-- shows up as a failing test (no false-greens).
--
-- Headless input notes (verified empirically):
--   * `startinsert` stays pending in headless nvim (mode never flips during a test),
--     so each step explicitly enters insert mode.
--   * `nvim_feedkeys(..., "x")` is the only primitive that processes input
--     synchronously, but it drops back to Normal mode once the typeahead drains.
--     So every step re-enters insert, and <CR>/<Esc> are sent in their own step
--     (after the previous chars' scheduled _on_char has run) so they hit the
--     plugin's insert-mode mappings rather than racing the async character handler.

local api = vim.api

local H = {}

-- State of the current test, renewed by H.reset().
local tt
local ns
local bufs

-- Reload the whole plugin (all submodules) so each test gets fresh state.
-- Returns the plugin module and the list of buffers to delete in H.cleanup().
function H.reset()
  for name in pairs(package.loaded) do
    if name == "typetolearn" or name:match("^typetolearn%.") then package.loaded[name] = nil end
  end
  tt = require("typetolearn")
  -- start_session reads M.config.ghost_hl / error_hl; populate without the rest
  -- of setup()'s global side effects (commands, autocmds, claudecode hooks).
  -- Short burst debounce so the hook tests run fast.
  tt.config = { ghost_hl = "Comment", error_hl = "DiagnosticError", burst_debounce_ms = 200 }
  ns = api.nvim_create_namespace("typetolearn")
  bufs = {}
  return tt, bufs
end

function H.cleanup()
  pcall(function()
    if tt and tt.active_session then tt.cancel_session() end
  end)
  if tt then
    tt.active_session = nil
    tt._intercept_state = nil
    tt._intercept_queue = {}
  end
  _G.claude_deferred_responses = nil
  package.loaded["claudecode.diff"] = nil
  if api.nvim_get_mode().mode ~= "n" then
    api.nvim_feedkeys(api.nvim_replace_termcodes("<Esc>", true, false, true), "tx", false)
  end
  for _, b in ipairs(bufs or {}) do
    pcall(api.nvim_buf_delete, b, { force = true })
  end
end

-- Open `lines` in a real buffer shown in the current window.
function H.make_buf(lines)
  local buf = api.nvim_create_buf(true, false)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  api.nvim_set_current_buf(buf)
  table.insert(bufs, buf)
  return buf
end

-- Drive the plugin the way a user does: enter insert mode (if not already there)
-- and send `keys`. Plain characters stream through InsertCharPre; <CR>/<Esc> hit
-- the plugin's insert-mode mappings.
function H.type_keys(keys)
  local prefix = api.nvim_get_mode().mode == "i" and "" or "i"
  local codes = api.nvim_replace_termcodes(prefix .. keys, true, false, true)
  api.nvim_feedkeys(codes, "tx", false)
end

-- Pump the event loop until `predicate` holds (InsertCharPre schedules _on_char,
-- so buffer changes land on a later loop tick, not synchronously).
function H.wait_for(predicate, timeout) return vim.wait(timeout or 1000, predicate, 10) end

function H.ghost_marks(buf) return api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true }) end

function H.line(buf, row) return api.nvim_buf_get_lines(buf, row, row + 1, false)[1] end

-- Faithful fake of claudecode.diff, modelling the real status flow verified
-- against lua/claudecode/diff.lua: accept => _resolve_diff_as_saved,
-- reject => _resolve_diff_as_rejected, and closing a still-pending diff is
-- treated as a reject (diff.lua:1421-1423). The hook patches these in place.
function H.install_fake_claudecode()
  local active = {}
  local fake = { open_calls = 0 }
  fake.open_diff_blocking = function(_old, _new, _contents, tab)
    fake.open_calls = fake.open_calls + 1
    active[tab] = { status = "pending" }
    return "OPENED"
  end
  fake._resolve_diff_as_saved = function(tab, _buf)
    if active[tab] then active[tab].status = "saved" end
  end
  fake._resolve_diff_as_rejected = function(tab)
    if active[tab] then active[tab].status = "rejected" end
  end
  fake.close_diff_by_tab_name = function(tab)
    local d = active[tab]
    if not d then return false end
    if d.status == "pending" then fake._resolve_diff_as_rejected(tab) end
    active[tab] = nil
    return true
  end
  package.loaded["claudecode.diff"] = fake
  return fake
end

-- Replace the downstream action with a spy so these tests observe the hook's
-- accept/reject *decision* without running a full typing session.
function H.spy_intercepts()
  local calls = {}
  tt._intercept_change = function(path, old, new) table.insert(calls, { path = path, old = old, new = new }) end
  return calls
end

return H
