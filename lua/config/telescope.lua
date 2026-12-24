require("config.tools").ripgrep()

local telescope = require('telescope')
local actions = require('telescope.actions')
local action_state = require('telescope.actions.state')
local builtin = require('telescope.builtin')

-- Search history:
--   in any picker's prompt, <C-k> / <C-j> step back / forward through what you
--   typed before (saved across sessions in stdpath('data')/telescope_history,
--   shared by every picker; <C-Up> / <C-Down> too, if macOS doesn't take them)
--   <leader>pr reopens the last search as you left it: prompt, results, selection
--   <leader>ph lists this session's last 20 searches; <CR> reopens one
-- The "Grep > " question of <leader>ps keeps its own history: <Up> / <Down> there.

-- Telescope only saves the prompt when you open a result; closing (<C-c>, or <Esc> in normal mode)
-- saves it too, so a search you backed out of can still be recalled.
local function close_keep_prompt(prompt_bufnr)
  local line = action_state.get_current_line()
  if line ~= '' then
    action_state.get_current_history():append(line, action_state.get_current_picker(prompt_bufnr))
  end
  actions.close(prompt_bufnr)
end

local history_keys = {
  ['<C-k>'] = actions.cycle_history_prev,
  ['<C-j>'] = actions.cycle_history_next,
  ['<C-Up>'] = actions.cycle_history_prev,
  ['<C-Down>'] = actions.cycle_history_next,
}

telescope.setup({
  defaults = {
    history = { limit = 200 },
    cache_picker = { num_pickers = 20 },
    mappings = {
      i = vim.tbl_extend('force', history_keys, { ['<C-c>'] = close_keep_prompt }),
      n = vim.tbl_extend('force', history_keys, { ['<esc>'] = close_keep_prompt }),
    },
  },
})

vim.keymap.set('n', '<leader>pf', builtin.find_files, {})
vim.keymap.set('n', '<C-p>', builtin.git_files, {})
vim.keymap.set('n', '<leader>ps', function()
  builtin.grep_string({ search = vim.fn.input("Grep > ") })
end)
vim.keymap.set('n', '<leader>gl', builtin.live_grep, { desc = 'Telescope live grep' })
vim.keymap.set('n', '<leader>pr', builtin.resume, { desc = 'Telescope: reopen the last search' })
vim.keymap.set('n', '<leader>ph', builtin.pickers, { desc = 'Telescope: earlier searches this session' })
