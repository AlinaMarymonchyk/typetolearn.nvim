# typetolearn.nvim

[![CI](https://github.com/AlinaMarymonchyk/typetolearn.nvim/actions/workflows/ci.yml/badge.svg)](https://github.com/AlinaMarymonchyk/typetolearn.nvim/actions/workflows/ci.yml)

Type the code your AI assistant wrote, instead of just accepting it.

![A typing session: the new lines appear as ghost text and are typed back](assets/demo.gif)

When Claude edits a file, typetolearn.nvim blanks the new lines and shows them as ghost text.
You type them back, character by character.
The change lands in the file only through your fingers, so you read every line of it.

## How it works

1. Claude proposes an edit through [claudecode.nvim](https://github.com/coder/claudecode.nvim) and you accept it.
2. The plugin compares the file before and after.
3. Each new or changed line is blanked and drawn as ghost text.
4. You type the ghost text. A wrong key flashes red and is not inserted.
5. When the last character is typed, the file is saved with the full change.

Details:

- Only added and changed lines are typed. Deleted lines need nothing.
- Empty lines are filled in for you.
- Several quick edits to one file are merged into one change to type.
- Edits to other files wait in a queue until the current one is typed.
- A rejected diff starts nothing.

## Requirements

- Neovim (developed and tested on 0.11).
- [claudecode.nvim](https://github.com/coder/claudecode.nvim) for the Claude Code integration.

Without claudecode.nvim the plugin still works as a fallback.
It watches open files and starts a typing session when a file changes on disk.

## Install

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "AlinaMarymonchyk/typetolearn.nvim",
  dependencies = { "coder/claudecode.nvim" },
  opts = {},
}
```

With any other plugin manager, install the repo and call setup:

```lua
require("typetolearn").setup()
```

## Configuration

These are the defaults:

```lua
require("typetolearn").setup({
  -- Highlight group of the text that is still to type.
  ghost_hl = "Comment",
  -- Highlight group of the flash on a wrong key.
  error_hl = "DiagnosticError",
  -- How long a file must be quiet (ms) before a burst of edits
  -- is merged into one change to type.
  burst_debounce_ms = 1500,
  -- Write a debug log to stdpath("log")/typetolearn.log.
  debug = false,
})
```

## Keys

These work in insert mode while a typing session is active.

| Key | Action |
| --- | --- |
| any character | Inserted if it matches the ghost text, flashes red if not |
| `<CR>` | Go to the next line, only at the end of the current one |
| `<Tab>` | Type one level of indentation |
| `<BS>` | Delete the last typed character |
| `<C-l>` | Accept the rest of the current line |
| `<C-y>` | Skip: apply the whole change without typing |
| `<Esc>` | Cancel: revert the file to its content before the change |

## Commands

| Command | Action |
| --- | --- |
| `:TypeToLearnDemo` | Start a short demo session at the cursor |
| `:TypeToLearnSkip` | Apply the whole change without typing |
| `:TypeToLearnCancel` | Revert the file to its content before the change |

Try `:TypeToLearnDemo` in an empty buffer to see what a session feels like.

## Development

The tests are integration tests that run in a headless Neovim.
They need [plenary.nvim](https://github.com/nvim-lua/plenary.nvim) installed.

```sh
make test    # run the tests
make lint    # check the formatting with StyLua
make format  # format the code with StyLua
make demo    # record assets/demo.gif again, needs vhs
```

Project layout:

| Path | Content |
| --- | --- |
| `lua/typetolearn/init.lua` | `setup()`, defaults and user commands |
| `lua/typetolearn/session.lua` | Typing session: ghost text and key handling |
| `lua/typetolearn/intercept.lua` | Turns a file change into queued typing sessions |
| `lua/typetolearn/claudecode.lua` | Hooks into claudecode.nvim diffs |
| `lua/typetolearn/watch.lua` | Fallback: watches files for changes on disk |
| `lua/typetolearn/state.lua` | Shared state of the modules |
| `doc/typetolearn.txt` | Vim help, `:help typetolearn` |
| `tests/` | Integration tests, one spec per area, shared code in `helpers.lua` |
| `demo/` | Config and tape that record the demo GIF |

## License

[MIT](LICENSE)
