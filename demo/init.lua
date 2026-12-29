-- Clean Neovim config used to record assets/demo.gif. See demo/demo.tape.
-- Loads only this plugin, opens a small file and plays one edit into it, the
-- same way an accepted Claude edit arrives.

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.runtimepath:prepend(root)

vim.opt.swapfile = false
vim.opt.number = true
vim.opt.showmode = false
vim.opt.cmdheight = 2
vim.opt.laststatus = 0
vim.opt.expandtab = true
vim.opt.shiftwidth = 4
vim.cmd("syntax on")

require("typetolearn").setup()

local path = vim.fn.tempname() .. "_greet.py"
local old_lines = {
  "def greet(name):",
  '    print("Hello " + name)',
}
local new_lines = {
  "def greet(name: str, excited: bool = False) -> str:",
  '    """Return a greeting for name."""',
  '    mark = "!" if excited else "."',
  '    return f"Hello, {name}{mark}"',
}

vim.fn.writefile(old_lines, path)
vim.cmd("edit " .. vim.fn.fnameescape(path))

vim.defer_fn(function()
  vim.fn.writefile(new_lines, path)
  require("typetolearn")._intercept_change(path, old_lines, new_lines)
end, 2000)
