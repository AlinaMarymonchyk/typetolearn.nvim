-- Minimal init used to run the integration tests in a clean, headless Neovim.
-- Adds this plugin and plenary.nvim to the runtimepath, nothing else.

vim.opt.swapfile = false
vim.opt.more = false

-- This plugin's root (the directory that contains lua/, plugin/, tests/).
local plugin_root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.runtimepath:prepend(plugin_root)

-- Locate plenary.nvim (the test harness) wherever the user installed it.
local data = vim.fn.stdpath("data")
local candidates = {
  data .. "/lazy/plenary.nvim",
  data .. "/site/pack/vendor/start/plenary.nvim",
  data .. "/site/pack/packer/start/plenary.nvim",
  vim.fn.expand("~/.local/share/nvim/lazy/plenary.nvim"),
}
local plenary
for _, p in ipairs(candidates) do
  if vim.fn.isdirectory(p) == 1 then
    plenary = p
    break
  end
end
if not plenary then
  error("plenary.nvim not found; looked in:\n  " .. table.concat(candidates, "\n  "))
end
vim.opt.runtimepath:append(plenary)

-- --noplugin skips plugin/ scripts, so load plenary's command definitions explicitly.
vim.cmd("runtime plugin/plenary.vim")
