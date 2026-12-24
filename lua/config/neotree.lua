-- If you want icons for diagnostic errors, you'll need to define them somewhere:
vim.fn.sign_define("DiagnosticSignError",
  { text = " ", texthl = "DiagnosticSignError" })
vim.fn.sign_define("DiagnosticSignWarn",
  { text = " ", texthl = "DiagnosticSignWarn" })
vim.fn.sign_define("DiagnosticSignInfo",
  { text = " ", texthl = "DiagnosticSignInfo" })
vim.fn.sign_define("DiagnosticSignHint",
  { text = "󰌵", texthl = "DiagnosticSignHint" })

-- .DS_Store handling: always hidden by default (even outside .gitignore).
-- `H` (toggle_hidden) keeps them hidden unless `:DS` has opted them in.
-- `:DS` only flips the preference; it takes effect on the next `H` press.
local ds_show_with_hidden = false
local fs_toggle_hidden = require("neo-tree.sources.filesystem.commands").toggle_hidden

vim.api.nvim_create_user_command("DS", function()
  ds_show_with_hidden = not ds_show_with_hidden
  vim.notify(".DS_Store " .. (ds_show_with_hidden and "will show" or "will stay hidden")
    .. " when toggling hidden files", vim.log.levels.INFO)
end, { desc = "Toggle whether neo-tree's hidden toggle includes .DS_Store" })

-- Git panel diff preview: P on a file or folder in the git_status panel opens its
-- `git diff HEAD` in a float on the right. Moving the cursor in the panel updates it;
-- P, q or <Esc> in the float closes it, and it closes when the panel does.
local gd_win, gd_group, gd_last_path

local function gd_close()
  if gd_group then
    pcall(vim.api.nvim_del_augroup_by_id, gd_group)
    gd_group = nil
  end
  if gd_win and vim.api.nvim_win_is_valid(gd_win) then
    vim.api.nvim_win_close(gd_win, true)
  end
  gd_win, gd_last_path = nil, nil
end

local function gd_diff_lines(root, node)
  -- git runs with -C root, so pass the repo-relative path for readable headers
  local rel = node.path:sub(1, #root) == root and node.path:sub(#root + 2) or node.path
  local cmd = { "git", "-C", root, "diff", "HEAD", "--", rel }
  -- neo-tree reports untracked files as "?" (no trailing char), so match on that
  if node.type ~= "directory" and node.extra and node.extra.git_status == "?" then
    -- untracked: diff against nothing (--no-index exits 1 when there are changes; that's fine)
    cmd = { "git", "-C", root, "diff", "--no-index", "--", "/dev/null", rel }
  end
  local res = vim.system(cmd, { text = true }):wait()
  if (res.stdout or "") == "" then
    local msg = res.stderr ~= "" and res.stderr or ("No diff for " .. node.name)
    return vim.split(msg, "\n", { plain = true, trimempty = true })
  end
  local lines = vim.split(res.stdout, "\n", { plain = true })
  if lines[#lines] == "" then table.remove(lines) end
  return lines
end

local function gd_render(lines)
  local buf = gd_win and vim.api.nvim_win_is_valid(gd_win) and vim.api.nvim_win_get_buf(gd_win) or nil
  if not buf then
    buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].filetype = "diff"
    for _, k in ipairs({ "q", "<Esc>", "P" }) do
      vim.keymap.set("n", k, gd_close, { buffer = buf, nowait = true, desc = "close git diff preview" })
    end
  end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  if gd_win and vim.api.nvim_win_is_valid(gd_win) then
    vim.api.nvim_win_set_buf(gd_win, buf)
  else
    local width = math.floor(vim.o.columns * 0.5)
    gd_win = vim.api.nvim_open_win(buf, false, {
      relative = "editor",
      width = width,
      height = vim.o.lines - 8,
      row = 2,
      col = vim.o.columns - width - 2,
      style = "minimal",
      border = "rounded",
      title = " git diff ",
      title_pos = "center",
    })
  end
end

local function gd_preview(state)
  if gd_win and vim.api.nvim_win_is_valid(gd_win) then
    return gd_close()
  end
  local node = state.tree:get_node()
  if not node then return end
  gd_last_path = node.path
  gd_render(gd_diff_lines(state.path, node))

  gd_group = vim.api.nvim_create_augroup("NeoTreeGitDiffPreview", { clear = true })
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = gd_group,
    buffer = state.bufnr,
    callback = function()
      if not (gd_win and vim.api.nvim_win_is_valid(gd_win)) then return end
      local n = state.tree:get_node()
      if n and n.path ~= gd_last_path then
        gd_last_path = n.path
        gd_render(gd_diff_lines(state.path, n))
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = gd_group,
    buffer = state.bufnr,
    callback = gd_close,
  })
end

-- Git panel commit/push through pen (~/Documents/penny/workflow): in pcln-web,
-- gc runs `pen commit` (ticket prefix + rush change files; after the message
-- it asks for the bump, 1-4, Enter for patch), gp `pen push`
-- (rebase onto master only when needed), gg both, gC `pen change` (the
-- missing rush change files for a commit already made: asks for the bump,
-- then folds them into the last commit, or a new one if that's pushed).
-- Outside pcln-web gc/gp/gg keep neo-tree's plain git commands and gC does
-- nothing; in pcln-web without pen they all do nothing.
--
-- pen runs in a small terminal box in the bottom-left corner, sized to pen's
-- penny-farthing spinner (7 rows, the step's label on the hub row) plus the
-- line above it, and it leaves your cursor where it was. When pen asks a
-- question ([y/N]) the box grows and takes focus so you can answer. When pen
-- finishes, a success closes the box and its last line becomes a
-- notification. A failure grows the box to show the whole output, and q
-- closes it. :PenShow opens the running (or failed) box at full size.
local nt_cmds = require("neo-tree.sources.common.commands")
local nt_events = require("neo-tree.events")
local nt_inputs = require("neo-tree.ui.inputs")

local SPINNER_ROWS = 7 -- pen's lib/spinner-frames.sh
local pen_job -- the running or last failed run: { buf, win, title, big, done }

-- pen's executable. nvim's PATH may lack ~/.local/bin (pen is often a shell
-- alias), so its install paths are tried too.
local function pen_bin()
  local found = vim.fn.exepath("pen")
  if found ~= "" then return found end
  for _, f in ipairs({ "~/.local/bin/pen", "~/Documents/penny/workflow/bin/pen" }) do
    f = vim.fn.expand(f)
    if vim.fn.executable(f) == 1 then return f end
  end
end

-- pcln-web's root (a rush.json at the top) and pen, for the panel's repo.
-- nil: not pcln-web, use plain git. false: pcln-web without pen, so do
-- nothing rather than skip pen's ticket prefix and change files.
local function pen_target(state)
  local res = vim.system({ "git", "-C", state.path, "rev-parse", "--show-toplevel" }, { text = true }):wait()
  local root = res.code == 0 and vim.trim(res.stdout) or nil
  if not (root and vim.uv.fs_stat(root .. "/rush.json")) then return nil end
  local bin = pen_bin()
  if not bin then
    vim.notify("pen not found (PATH, ~/.local/bin, ~/Documents/penny/workflow/bin); nothing run",
      vim.log.levels.ERROR)
    return false
  end
  return root, bin
end

-- The editor row a float of HEIGHT text rows (plus its 2 border rows) starts
-- on to sit just above the statusline and cmdline.
local function pen_bottom_row(height)
  local status = vim.o.laststatus > 0 and 1 or 0
  return vim.o.lines - vim.o.cmdheight - status - height - 2
end

local function pen_place(p, big)
  local cols, lines = vim.o.columns, vim.o.lines
  local width = big and math.floor(cols * 0.8) or math.min(cols - 4, 80)
  local height = big and math.floor(lines * 0.7) or SPINNER_ROWS + 1
  local cfg = {
    relative = "editor",
    width = width,
    height = height,
    -- small: bottom-left, above the statusline and cmdline
    row = big and math.floor((lines - height) / 2) - 1 or pen_bottom_row(height),
    col = big and math.floor((cols - width) / 2) or 0,
    style = "minimal",
    border = "rounded",
    title = " " .. p.title .. " ",
    title_pos = "center",
  }
  if p.win and vim.api.nvim_win_is_valid(p.win) then
    vim.api.nvim_win_set_config(p.win, cfg)
  else
    p.win = vim.api.nvim_open_win(p.buf, false, cfg)
  end
  p.big = big
end

local function pen_close(p)
  if p.win and vim.api.nvim_win_is_valid(p.win) then vim.api.nvim_win_close(p.win, true) end
  if pen_job == p then pen_job = nil end
end

-- Grow the box and put the cursor in it: to answer pen, or to read its output.
local function pen_focus(p, insert)
  if not vim.api.nvim_buf_is_valid(p.buf) then return end
  pen_place(p, true)
  vim.api.nvim_set_current_win(p.win)
  if insert then vim.cmd.startinsert() else vim.cmd.stopinsert() end
end

local function pen_last_line(buf)
  local text = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  for i = #text, 1, -1 do
    local l = vim.trim(text[i])
    if l ~= "" and not l:match("^%[Process exited") then return l end
  end
end

local function pen_run(root, title, cmd)
  if pen_job and not pen_job.done then
    vim.notify("pen is still running; :PenShow to see it", vim.log.levels.WARN)
    return
  end
  if pen_job then pen_close(pen_job) end
  local p = { buf = vim.api.nvim_create_buf(false, true), title = title }
  pen_job = p
  vim.bo[p.buf].bufhidden = "wipe"
  pen_place(p, false)
  vim.api.nvim_buf_call(p.buf, function()
    vim.fn.jobstart(cmd, {
      cwd = root,
      term = true,
      on_stdout = function(_, data)
        local chunk = table.concat(data, "\n")
        vim.schedule(function()
          if not vim.api.nvim_buf_is_valid(p.buf) then return end
          if chunk:find("[y/N]", 1, true) and not p.big then
            pen_focus(p, true)
          elseif vim.api.nvim_win_is_valid(p.win) and vim.api.nvim_get_current_win() ~= p.win then
            -- keep the unfocused box on pen's newest rows
            vim.api.nvim_win_set_cursor(p.win, { vim.api.nvim_buf_line_count(p.buf), 0 })
          end
        end)
      end,
      on_exit = function(_, code)
        vim.schedule(function()
          p.done = true
          nt_events.fire_event(nt_events.GIT_EVENT)
          if not vim.api.nvim_buf_is_valid(p.buf) then return end
          local last = pen_last_line(p.buf)
          if code == 0 and not p.big then
            pen_close(p)
            vim.notify(title .. (last and (": " .. last) or ": done"), vim.log.levels.INFO)
            return
          end
          vim.keymap.set("n", "q", function() pen_close(p) end,
            { buffer = p.buf, nowait = true, desc = "close pen output" })
          p.title = ("%s %s · q to close"):format(title, code == 0 and "✓" or ("✗ (" .. code .. ")"))
          if code ~= 0 then
            pen_focus(p, false)
            vim.notify(title .. " failed" .. (last and (": " .. last) or ""), vim.log.levels.ERROR)
          else
            pen_place(p, p.big)
            vim.cmd.stopinsert()
          end
        end)
      end,
    })
  end)
end

vim.api.nvim_create_user_command("PenShow", function()
  if not pen_job then return vim.notify("no pen run to show", vim.log.levels.INFO) end
  pen_focus(pen_job, not pen_job.done)
end, { desc = "Show the running (or failed) pen commit/push at full size" })

-- Popup options for pen's prompts: bottom-left, where pen's box will open.
-- nui places the text, not the border, at position, so step in by the
-- border's width.
local function pen_prompt_where()
  return {
    relative = "editor",
    position = { row = pen_bottom_row(1) + 1, col = 1 },
    size = math.min(vim.o.columns - 4, 80),
  }
end

-- neo-tree's y/n confirm, but placed like pen's other prompts (its confirm
-- takes no position). Falls back to it when neo-tree isn't using popups.
local function pen_confirm(message, callback)
  if not require("neo-tree").config.use_popups_for_input then
    return nt_inputs.confirm(message, callback)
  end
  local input = require("nui.input")(require("neo-tree.ui.popups").popup_options(message, 10, pen_prompt_where()), {
    prompt = " y/n: ",
    on_close = function() callback(false) end,
    on_submit = function(value) callback(value == "y" or value == "Y") end,
  })
  input.prompt_type = "confirm"
  nt_inputs.show_input(input)
end

-- The rush change bump, picked by number like the y/n prompt: 1 patch,
-- 2 minor, 3 major, 4 none; Enter alone is patch. Anything else asks again;
-- Esc cancels (callback(nil)).
local PEN_BUMPS = { "patch", "minor", "major", "none" }
local PEN_BUMP_PROMPT = " 1 patch  2 minor  3 major  4 none: "

local function pen_bump(callback)
  local function pick(value)
    value = vim.trim(value or "")
    if value == "" then return "patch" end
    return PEN_BUMPS[tonumber(value)] or (vim.tbl_contains(PEN_BUMPS, value) and value) or nil
  end
  local function ask()
    if not require("neo-tree").config.use_popups_for_input then
      return vim.ui.input({ prompt = "rush change bump," .. PEN_BUMP_PROMPT }, function(v)
        if v == nil then return callback(nil) end
        local b = pick(v)
        if b then callback(b) else vim.schedule(ask) end
      end)
    end
    local submitted = false
    local input = require("nui.input")(
      require("neo-tree.ui.popups").popup_options("rush change bump (Enter: patch)", 10, pen_prompt_where()), {
        prompt = PEN_BUMP_PROMPT,
        on_close = function() if not submitted then callback(nil) end end,
        on_submit = function(value)
          submitted = true
          local b = pick(value)
          if b then
            callback(b)
          else
            vim.notify("bump: 1-4 (patch, minor, major, none), not " .. value, vim.log.levels.WARN)
            vim.schedule(ask)
          end
        end,
      })
    input.prompt_type = "confirm"
    nt_inputs.show_input(input)
  end
  ask()
end

local function pen_commit(state, and_push)
  local root, bin = pen_target(state)
  if root == nil then return nt_cmds.git_commit(state, and_push) end
  if not root then return end
  local prompt = and_push and "pen commit + push, message: " or "pen commit, message: "
  nt_inputs.input(prompt, "", function(msg)
    if not msg or vim.trim(msg) == "" then return end
    -- after the message popup has closed
    vim.schedule(function()
      pen_bump(function(bump)
        if not bump then return end
        local flag = "--bump=" .. bump
        if and_push then
          pen_run(root, "pen commit (" .. bump .. ") && pen push",
            { "sh", "-c", '"$1" commit "$2" "$3" && "$1" push', "sh", bin, flag, msg })
        else
          pen_run(root, "pen commit (" .. bump .. ")", { bin, "commit", flag, msg })
        end
      end)
    end)
  end, pen_prompt_where())
end

local function pen_change(state)
  local root, bin = pen_target(state)
  if root == nil then
    return vim.notify("gC is pen change, for pcln-web only", vim.log.levels.INFO)
  end
  if not root then return end
  pen_bump(function(bump)
    if bump then pen_run(root, "pen change (" .. bump .. ")", { bin, "change", "--bump=" .. bump }) end
  end)
end

local function pen_push(state)
  local root, bin = pen_target(state)
  if root == nil then return nt_cmds.git_push(state) end
  if not root then return end
  pen_confirm("Run pen push?", function(yes)
    if yes then pen_run(root, "pen push", { bin, "push" }) end
  end)
end

require("neo-tree").setup({
  close_if_last_window = false, -- Close Neo-tree if it is the last window left in the tab
  popup_border_style = "rounded",
  enable_git_status = true,
  enable_diagnostics = true,
  open_files_do_not_replace_types = { "terminal", "trouble", "qf" }, -- when opening files, do not use windows containing these filetypes or buftypes
  sort_case_insensitive = false,                                     -- used when sorting files and directories in the tree
  sort_function = nil,                                               -- use a custom function for sorting files and directories in the tree
  -- sort_function = function (a,b)
  --       if a.type == b.type then
  --           return a.path > b.path
  --       else
  --           return a.type > b.type
  --       end
  --   end , -- this sorts files and directories descendantly
  default_component_configs = {
    container = {
      enable_character_fade = true
    },
    indent = {
      indent_size = 2,
      padding = 1, -- extra padding on left hand side
      -- indent guides
      with_markers = true,
      indent_marker = "│",
      last_indent_marker = "└",
      highlight = "NeoTreeIndentMarker",
      -- expander config, needed for nesting files
      with_expanders = nil, -- if nil and file nesting is enabled, will enable expanders
      expander_collapsed = "",
      expander_expanded = "",
      expander_highlight = "NeoTreeExpander",
    },
    icon = {
      folder_closed = "",
      folder_open = "",
      folder_empty = "󰜌",
      -- The next two settings are only a fallback, if you use nvim-web-devicons and configure default icons there
      -- then these will never be used.
      default = "*",
      highlight = "NeoTreeFileIcon"
    },
    modified = {
      symbol = "[+]",
      highlight = "NeoTreeModified",
    },
    name = {
      trailing_slash = false,
      use_git_status_colors = true,
      highlight = "NeoTreeFileName",
    },
    git_status = {
      symbols = {
        -- Change type
        added     = "", -- or "✚", but this is redundant info if you use git_status_colors on the name
        modified  = "", -- or "", but this is redundant info if you use git_status_colors on the name
        deleted   = "✖", -- this can only be used in the git_status source
        renamed   = "󰁕", -- this can only be used in the git_status source
        -- Status type
        untracked = "",
        ignored   = "",
        unstaged  = "󰄱",
        staged    = "",
        conflict  = "",
      }
    },
    -- If you don't want to use these columns, you can set `enabled = false` for each of them individually
    file_size = {
      enabled = true,
      required_width = 64, -- min width of window required to show this column
    },
    type = {
      enabled = true,
      required_width = 122, -- min width of window required to show this column
    },
    last_modified = {
      enabled = true,
      required_width = 88, -- min width of window required to show this column
    },
    created = {
      enabled = true,
      required_width = 110, -- min width of window required to show this column
    },
    symlink_target = {
      enabled = false,
    },
  },
  -- A list of functions, each representing a global custom command
  -- that will be available in all sources (if not overridden in `opts[source_name].commands`)
  -- see `:h neo-tree-custom-commands-global`
  commands = {},
  window = {
    position = "left",
    width = 40,
    mapping_options = {
      noremap = true,
      nowait = true,
    },
    mappings = {
      ["<space>"] = {
        "toggle_node",
        nowait = false, -- disable `nowait` if you have existing combos starting with this char that you want to use
      },
      ["<2-LeftMouse>"] = "open",
      ["<cr>"] = "open",
      ["<esc>"] = "cancel", -- close preview or floating neo-tree window
      ["P"] = { "toggle_preview", config = { use_float = true, use_image_nvim = true } },
      -- Read `# Preview Mode` for more information
      ["l"] = "focus_preview",
      ["S"] = "open_split",
      ["s"] = "open_vsplit",
      -- ["S"] = "split_with_window_picker",
      -- ["s"] = "vsplit_with_window_picker",
      ["t"] = "open_tabnew",
      -- ["<cr>"] = "open_drop",
      -- ["t"] = "open_tab_drop",
      ["w"] = "open_with_window_picker",
      --["P"] = "toggle_preview", -- enter preview mode, which shows the current node without focusing
      ["C"] = "close_node",
      -- ['C'] = 'close_all_subnodes',
      ["z"] = "close_all_nodes",
      --["Z"] = "expand_all_nodes",
      ["a"] = {
        "add",
        -- this command supports BASH style brace expansion ("x{a,b,c}" -> xa,xb,xc). see `:h neo-tree-file-actions` for details
        -- some commands may take optional config options, see `:h neo-tree-mappings` for details
        config = {
          show_path = "none" -- "none", "relative", "absolute"
        }
      },
      ["A"] = "add_directory", -- also accepts the optional config.show_path option like "add". this also supports BASH style brace expansion.
      ["d"] = "delete",
      ["r"] = "rename",
      ["y"] = "copy_to_clipboard",
      ["x"] = "cut_to_clipboard",
      ["p"] = "paste_from_clipboard",
      ["c"] = "copy", -- takes text input for destination, also accepts the optional config.show_path option like "add":
      -- ["c"] = {
      --  "copy",
      --  config = {
      --    show_path = "none" -- "none", "relative", "absolute"
      --  }
      --}
      ["m"] = "move", -- takes text input for destination, also accepts the optional config.show_path option like "add".
      ["q"] = "close_window",
      ["R"] = "refresh",
      ["?"] = "show_help",
      ["<"] = "prev_source",
      [">"] = "next_source",
      ["i"] = "show_file_details",
    }
  },
  nesting_rules = {},
  filesystem = {
    hide_dotfiles = false,
    filtered_items = {
      visible = false, -- when true, they will just be displayed differently than normal items
      hide_dotfiles = false,
      hide_gitignored = true,
      hide_hidden = false, -- only works on Windows for hidden files/directories
      hide_by_name = {
        ".DS_Store", -- hidden like any other filtered item once :DS opts it in
        --"node_modules"
      },
      hide_by_pattern = { -- uses glob style patterns
        --"*.meta",
        --"*/src/*/tsconfig.json",
      },
      always_show = { -- remains visible even if other settings would normally hide it
        --".gitignored",
      },
      never_show = { -- remains hidden even if visible is toggled to true, this overrides always_show
        ".DS_Store", -- removed/re-added by the toggle_hidden override below, per :DS
        --"thumbs.db"
      },
      never_show_by_pattern = { -- uses glob style patterns
        --".null-ls_*",
      },
    },
    follow_current_file = {
      enabled = false,                      -- This will find and focus the file in the active buffer every time
      --               -- the current file is changed while the tree is open.
      leave_dirs_open = false,              -- `false` closes auto expanded dirs, such as with `:Neotree reveal`
    },
    group_empty_dirs = false,               -- when true, empty folders will be grouped together
    hijack_netrw_behavior = "open_default", -- netrw disabled, opening a directory opens neo-tree
    -- in whatever position is specified in window.position
    -- "open_current",  -- netrw disabled, opening a directory opens within the
    -- window like netrw would, regardless of window.position
    -- "disabled",    -- netrw left alone, neo-tree does not handle opening dirs
    use_libuv_file_watcher = false, -- This will use the OS level file watchers to detect changes
    -- instead of relying on nvim autocmd events.
    window = {
      mappings = {
        ["<bs>"] = "navigate_up",
        ["."] = "set_root",
        ["H"] = "toggle_hidden",
        ["/"] = "fuzzy_finder",
        ["D"] = "fuzzy_finder_directory",
        ["#"] = "fuzzy_sorter", -- fuzzy sorting using the fzy algorithm
        -- ["D"] = "fuzzy_sorter_directory",
        ["f"] = "filter_on_submit",
        ["<c-x>"] = "clear_filter",
        ["[g"] = "prev_git_modified",
        ["]g"] = "next_git_modified",
        ["o"] = { "show_help", nowait = false, config = { title = "Order by", prefix_key = "o" } },
        ["oc"] = { "order_by_created", nowait = false },
        ["od"] = { "order_by_diagnostics", nowait = false },
        ["og"] = { "order_by_git_status", nowait = false },
        ["om"] = { "order_by_modified", nowait = false },
        ["on"] = { "order_by_name", nowait = false },
        ["os"] = { "order_by_size", nowait = false },
        ["ot"] = { "order_by_type", nowait = false },
        -- ['<key>'] = function(state) ... end,
      },
      fuzzy_finder_mappings = { -- define keymaps for filter popup window in fuzzy_finder_mode
        ["<down>"] = "move_cursor_down",
        ["<C-n>"] = "move_cursor_down",
        ["<up>"] = "move_cursor_up",
        ["<C-p>"] = "move_cursor_up",
        -- ['<key>'] = function(state, scroll_padding) ... end,
      },
    },

    commands = { -- Add a custom command or override a global one using the same function name
      toggle_hidden = function(state)
        -- apply the :DS preference only now, so :DS itself never changes the tree
        state.filtered_items.never_show[".DS_Store"] = (not ds_show_with_hidden) or nil
        fs_toggle_hidden(state)
      end,
    },
  },
  buffers = {
    follow_current_file = {
      enabled = true,          -- This will find and focus the file in the active buffer every time
      --              -- the current file is changed while the tree is open.
      leave_dirs_open = false, -- `false` closes auto expanded dirs, such as with `:Neotree reveal`
    },
    group_empty_dirs = true,   -- when true, empty folders will be grouped together
    show_unloaded = true,
    window = {
      mappings = {
        ["bd"] = "buffer_delete",
        ["<bs>"] = "navigate_up",
        ["."] = "set_root",
        ["o"] = { "show_help", nowait = false, config = { title = "Order by", prefix_key = "o" } },
        ["oc"] = { "order_by_created", nowait = false },
        ["od"] = { "order_by_diagnostics", nowait = false },
        ["om"] = { "order_by_modified", nowait = false },
        ["on"] = { "order_by_name", nowait = false },
        ["os"] = { "order_by_size", nowait = false },
        ["ot"] = { "order_by_type", nowait = false },
      }
    },
  },
  git_status = {
    commands = {
      preview_diff = gd_preview,
      git_commit = function(state) pen_commit(state, false) end,
      git_commit_and_push = function(state) pen_commit(state, true) end,
      git_push = pen_push,
      pen_change = pen_change,
    },
    window = {
      position = "float",
      mappings = {
        ["P"]  = "preview_diff",
        ["A"]  = "git_add_all",
        ["gu"] = "git_unstage_file",
        ["ga"] = "git_add_file",
        ["gr"] = "git_revert_file",
        ["gc"] = "git_commit",
        ["gp"] = "git_push",
        ["gg"] = "git_commit_and_push",
        ["gC"] = "pen_change",
        ["o"]  = { "show_help", nowait = false, config = { title = "Order by", prefix_key = "o" } },
        ["oc"] = { "order_by_created", nowait = false },
        ["od"] = { "order_by_diagnostics", nowait = false },
        ["om"] = { "order_by_modified", nowait = false },
        ["on"] = { "order_by_name", nowait = false },
        ["os"] = { "order_by_size", nowait = false },
        ["ot"] = { "order_by_type", nowait = false },
      }
    }
  },
  event_handlers = {
    {
      -- Speed: neo-tree runs `git status --ignored=traditional`, which walks every
      -- ignored dir (node_modules, .venv, build/) and costs ~15x a plain status.
      -- `matching` still reports ignored dirs, but without descending into them.
      event = "before_git_status",
      -- git rejects `matching` with `--untracked-files=no` (neo-tree's quick first pass),
      -- so that pass skips ignored files entirely; the ls-files job and full pass cover them.
      handler = function(args)
        local sa = args.status_args
        local mode = vim.tbl_contains(sa, "--untracked-files=no") and "--ignored=no" or "--ignored=matching"
        for i, a in ipairs(sa) do
          if a == "--ignored=traditional" then
            sa[i] = mode
          end
        end
      end,
    },
    {
      event = "neo_tree_buffer_enter",
      handler = function(arg)
        vim.cmd [[
          setlocal relativenumber
        ]]
      end,
    }
  },
})

vim.cmd([[nnoremap \ :Neotree reveal<cr>]])
vim.cmd([[nnoremap <leader>f :Neotree toggle<cr>]])
