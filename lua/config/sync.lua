-- Keep this config in sync with its git remote.
--
-- On startup (before lazy.nvim loads, so pulled plugin specs take effect right
-- away) this fetches the branch's upstream (origin) and, on a fork, a remote
-- named "upstream", and if the config is behind either it asks in a popup
-- whether to pull. Before offering to pull it checks that the pull
-- would merge cleanly: if commits would conflict, or local uncommitted changes
-- touch files the pull would change, it refuses and says to sync by hand.
--
-- Commands (`:nvim ...` is abbreviated to `:Nvim ...` on the command line):
--   :Nvim sync      check and prompt now, even with the startup prompt off
--   :Nvim autosync  turn the startup prompt back on
-- "Don't ask again" in the popup turns the startup prompt off. That choice is
-- stored per machine in stdpath("state"), not in the repo.

local M = {}

-- Fetch at most this often on startup; in between, compare against the
-- remote-tracking branch from the last fetch (no network, no delay).
-- 0 = fetch on every launch. Throttle is off for now while testing; restore to 5 * 60.
local FETCH_INTERVAL = 0           -- seconds
local STARTUP_FETCH_TIMEOUT = 3000 -- ms
local MANUAL_FETCH_TIMEOUT = 15000 -- ms
local MAX_COMMITS_SHOWN = 10

local repo = vim.fn.resolve(vim.fn.stdpath("config"))
local state_file = vim.fn.stdpath("state") .. "/config-sync.json"

-- state ---------------------------------------------------------------------

local function read_state()
  local f = io.open(state_file, "r")
  if not f then return {} end
  local ok, data = pcall(vim.json.decode, f:read("*a"))
  f:close()
  return ok and type(data) == "table" and data or {}
end

local function write_state(data)
  vim.fn.mkdir(vim.fn.fnamemodify(state_file, ":h"), "p")
  local f = io.open(state_file, "w")
  if f then
    f:write(vim.json.encode(data))
    f:close()
  end
end

local function update_state(changes)
  write_state(vim.tbl_extend("force", read_state(), changes))
end

-- messages ------------------------------------------------------------------

-- During startup, messages echoed before the UI settles get wiped or cause a
-- hit-enter prompt, so hold them until VimEnter.
local function notify(msg, level)
  level = level or vim.log.levels.INFO
  if vim.v.vim_did_enter == 1 then
    vim.notify(msg, level, { title = "nvim config" })
  else
    vim.api.nvim_create_autocmd("VimEnter", {
      once = true,
      callback = function()
        vim.schedule(function() vim.notify(msg, level, { title = "nvim config" }) end)
      end,
    })
  end
end

local REENABLE_HINT = "Run :nvim autosync to turn the startup prompt back on."

-- git -----------------------------------------------------------------------

local git_env
local function env()
  if git_env then return git_env end
  git_env = { GIT_TERMINAL_PROMPT = "0" }
  -- Never let ssh ask for a passphrase on the terminal nvim is drawing on.
  if not vim.env.GIT_SSH_COMMAND then
    local ssh = vim.system({ "git", "-C", repo, "config", "core.sshCommand" }, { text = true }):wait()
    local base = vim.trim(ssh.stdout or "")
    git_env.GIT_SSH_COMMAND = (base ~= "" and base or "ssh") .. " -o BatchMode=yes"
  end
  return git_env
end

-- Runs git in the config repo. Returns ok, stdout, stderr, code.
-- stdout is trimmed unless `raw` is set.
local function git(args, timeout, raw)
  local cmd = { "git", "-C", repo }
  vim.list_extend(cmd, args)
  local ok, res = pcall(function()
    return vim.system(cmd, { text = true, env = env() }):wait(timeout or 5000)
  end)
  if not ok then return false, "", tostring(res), -1 end
  local out = res.stdout or ""
  return res.code == 0, raw and out or vim.trim(out), vim.trim(res.stderr or ""), res.code
end

-- Runs git in the background; on_done(ok, stderr) runs on the main loop.
local function git_async(args, timeout, on_done)
  local cmd = { "git", "-C", repo }
  vim.list_extend(cmd, args)
  local ok, err = pcall(vim.system, cmd, { text = true, env = env(), timeout = timeout }, function(res)
    vim.schedule(function() on_done(res.code == 0, vim.trim(res.stderr or "")) end)
  end)
  if not ok then on_done(false, tostring(err)) end
end

local function lines(s)
  return s == "" and {} or vim.split(s, "\n", { plain = true })
end

-- Paths with uncommitted changes (staged, unstaged or untracked).
local function dirty_paths()
  local _, out = git({ "status", "--porcelain=v1", "-z", "--untracked-files=all" }, nil, true)
  local paths, fields, i = {}, vim.split(out, "\0", { plain = true }), 1
  while i <= #fields do
    local entry = fields[i]
    if #entry > 3 then
      paths[entry:sub(4)] = true
      -- a rename/copy is followed by its source path
      if entry:sub(1, 1):match("[RC]") then
        i = i + 1
        if fields[i] then paths[fields[i]] = true end
      end
    end
    i = i + 1
  end
  return paths
end

local function in_progress()
  local _, gitdir = git({ "rev-parse", "--absolute-git-dir" })
  for _, name in ipairs({ "MERGE_HEAD", "rebase-merge", "rebase-apply", "CHERRY_PICK_HEAD", "REVERT_HEAD" }) do
    if vim.uv.fs_stat(gitdir .. "/" .. name) then return name end
  end
end

-- Where updates come from:
--   * the current branch's upstream (@{u}, normally origin/<branch>)
--   * on a fork: a remote named "upstream" (the repo it was forked from).
--     Uses upstream/HEAD if set, else upstream/<current branch>, main, master.
-- Fork-only commits stay put; upstream's commits are merged on top of them,
-- and the result is pushed back to the fork's origin (see M.pull).
local function sources()
  local list = {}
  local on_branch, branch = git({ "symbolic-ref", "--quiet", "--short", "HEAD" })
  if not on_branch then return list, "HEAD is detached" end

  local has_up, up = git({ "rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}" })
  if has_up then
    local _, remote = git({ "config", "branch." .. branch .. ".remote" })
    table.insert(list, { ref = up, remote = remote, fork = false })
  end
  if git({ "remote", "get-url", "upstream" }) then
    table.insert(list, { remote = "upstream", branch = branch, fork = true })
  end
  if #list == 0 then return list, "the current branch has no upstream and there is no 'upstream' remote" end
  return list
end

local function resolve_fork_ref(src)
  local ok, ref = git({ "symbolic-ref", "--quiet", "--short", "refs/remotes/upstream/HEAD" })
  if ok then return ref end
  for _, b in ipairs({ src.branch, "main", "master" }) do
    if git({ "rev-parse", "--verify", "--quiet", "refs/remotes/upstream/" .. b }) then return "upstream/" .. b end
  end
end

-- Fetches (if asked) and returns the sources to compare against, or nil and
-- a reason.
function M.sources(opts)
  opts = opts or {}
  if not git({ "rev-parse", "--is-inside-work-tree" }) then
    return nil, repo .. " is not a git repository"
  end
  local list, why = sources()
  if #list == 0 then return nil, why end

  if opts.fetch then
    local remotes, seen = {}, {}
    for _, s in ipairs(list) do
      if s.remote ~= "" and s.remote ~= "." and not seen[s.remote] then
        seen[s.remote] = true
        table.insert(remotes, s.remote)
      end
    end
    local args = { "fetch", "--quiet", "--multiple" }
    vim.list_extend(args, remotes)
    local ok, _, err, code = git(args, opts.timeout)
    if ok then
      update_state({ last_fetch = os.time() })
    elseif not opts.allow_stale then
      return nil, "git fetch failed: " .. (code == 124 and "timed out" or err)
    end
  end

  local out = {}
  for _, s in ipairs(list) do
    if s.fork then s.ref = resolve_fork_ref(s) end
    local dup = s.fork and #out > 0 and out[1].ref == s.ref
    if s.ref and not dup then table.insert(out, s) end
  end
  if #out == 0 then return nil, "could not find a branch on the 'upstream' remote" end
  return out
end

-- Compares HEAD with one source. Returns a table:
--   state = "current"  nothing to pull
--           "behind"   can pull cleanly          (upstream, behind, ahead, commits)
--           "blocked"  pulling could conflict    (same, plus problems)
function M.compare(src)
  local ref = src.ref
  local _, counts = git({ "rev-list", "--left-right", "--count", "HEAD..." .. ref })
  local ahead, behind = counts:match("^(%d+)%s+(%d+)$")
  ahead, behind = tonumber(ahead) or 0, tonumber(behind) or 0
  local info = { src = src, upstream = ref, ahead = ahead, behind = behind }
  if behind == 0 then
    info.state = "current"
    return info
  end

  local _, log = git({ "log", "--oneline", "--no-decorate", "-n", tostring(MAX_COMMITS_SHOWN), "HEAD.." .. ref })
  info.commits = lines(log)

  local problems = {}
  local op = in_progress()
  if op then
    table.insert(problems, "the repo is in the middle of an operation (" .. op .. ")")
  end

  -- Commits on both sides: ask git whether the merge would conflict.
  if ahead > 0 then
    local ok, out, err, code = git({ "merge-tree", "--write-tree", "--name-only", "--no-messages", "HEAD", ref })
    if not ok then
      if code == 1 then
        for i, file in ipairs(lines(out)) do
          if i > 1 then table.insert(problems, file .. "  (conflicting commits)") end
        end
        if #problems == 0 then table.insert(problems, "local and upstream commits conflict") end
      else
        table.insert(problems, "could not test the merge: " .. err)
      end
    end
  end

  -- Uncommitted changes to files the pull would change make git refuse.
  local dirty = dirty_paths()
  local _, changed = git({ "diff", "--name-only", "HEAD..." .. ref })
  for _, file in ipairs(lines(changed)) do
    if dirty[file] then table.insert(problems, file .. "  (uncommitted local changes)") end
  end

  info.problems = problems
  info.state = #problems > 0 and "blocked" or "behind"
  return info
end

-- Pushes a fork's merge of upstream back to the fork's own remote branch, in
-- the background so startup isn't held up.
local function push_fork()
  local _, branch = git({ "symbolic-ref", "--quiet", "--short", "HEAD" })
  local _, remote = git({ "config", "branch." .. branch .. ".remote" })
  local _, merge = git({ "config", "branch." .. branch .. ".merge" })
  local target = remote .. "/" .. merge:gsub("^refs/heads/", "")
  git_async({ "push", "--quiet", remote, "HEAD:" .. merge }, 30000, function(ok, err)
    if ok then
      notify("Pushed to " .. target .. "; your fork on GitHub is in sync.")
    else
      notify("Couldn't push to " .. target .. ", run git push yourself:\n" .. err, vim.log.levels.WARN)
    end
  end)
end

-- Fast-forwards (or merges, when local commits exist) the source into HEAD.
-- For a fork's upstream, the result is then pushed to the fork's origin, but
-- only if HEAD matched origin beforehand: unpushed local commits are left
-- for you to push, and a push that wouldn't fast-forward isn't attempted.
function M.pull(info)
  local ref = info.upstream
  local in_sync_with_origin = false
  if info.src.fork then
    local has_up, counts = git({ "rev-list", "--left-right", "--count", "HEAD...@{u}" })
    in_sync_with_origin = has_up and counts:match("^0%s+0$") ~= nil
  end
  local args = info.ahead == 0 and { "merge", "--ff-only", ref } or { "merge", "--no-edit", ref }
  local _, before = git({ "rev-parse", "HEAD" })
  local ok, _, err = git(args, 30000)
  if not ok then
    if in_progress() == "MERGE_HEAD" then git({ "merge", "--abort" }) end
    notify("Pull failed, nothing changed:\n" .. err, vim.log.levels.ERROR)
    return false
  end

  local msg = ("Pulled %d commit%s from %s."):format(info.behind, info.behind == 1 and "" or "s", ref)
  local _, changed = git({ "diff", "--name-only", before, "HEAD" })
  local restart = {}
  for _, file in ipairs(lines(changed)) do
    if file == "init.lua" or file == "lua/config/sync.lua" or file == "lua/config/lazy.lua" then
      table.insert(restart, file)
    elseif vim.v.vim_did_enter == 1 and (file == "lua/plugins.lua" or file == "lazy-lock.json") then
      table.insert(restart, file)
    end
  end
  if #restart > 0 then
    msg = msg .. "\nRestart nvim to apply changes to " .. table.concat(restart, ", ") .. "."
  end
  if info.src.fork then
    if in_sync_with_origin then
      msg = msg .. "\nPushing to your fork's origin..."
      push_fork()
    else
      msg = msg .. "\nNot pushed: before the merge your branch didn't match its origin branch"
          .. " (unpushed commits, or origin had new ones). Push it yourself when ready."
    end
  end
  notify(msg)
  return true
end

-- popup ---------------------------------------------------------------------

-- Shows a centered popup and blocks until one of `choices` is pressed.
-- choices: list of { key = "y", label = "pull", value = ... }. <Esc>/q/<C-c>
-- pick the last choice. Falls back to confirm() if a float can't be drawn.
local function prompt(title, body, choices)
  local hint = {}
  for _, c in ipairs(choices) do table.insert(hint, ("[%s] %s"):format(c.key, c.label)) end
  local footer = table.concat(hint, "   ")

  local text = vim.deepcopy(body)
  vim.list_extend(text, { "", footer })
  local width = 0
  for i, l in ipairs(text) do
    text[i] = " " .. l
    width = math.max(width, vim.fn.strdisplaywidth(text[i]) + 1)
  end
  -- Centered placement for the current screen size (recomputed on resize).
  local function layout()
    local w = math.max(1, math.min(width, vim.o.columns - 4))
    local h = math.max(1, math.min(#text, vim.o.lines - 4))
    return {
      relative = "editor",
      width = w,
      height = h,
      row = math.max(0, math.floor((vim.o.lines - h) / 2) - 1),
      col = math.max(0, math.floor((vim.o.columns - w) / 2)),
    }
  end

  local ok, buf, win = pcall(function()
    local b = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(b, 0, -1, false, text)
    vim.bo[b].modifiable = false
    local ns = vim.api.nvim_create_namespace("config_sync")
    for i, l in ipairs(text) do
      for s, e in l:gmatch("()%[%w%]()") do
        vim.api.nvim_buf_set_extmark(b, ns, i - 1, s - 1, { end_col = e - 1, hl_group = "Special" })
      end
    end
    local w = vim.api.nvim_open_win(b, false, vim.tbl_extend("force", layout(), {
      style = "minimal",
      border = "rounded",
      title = " " .. title .. " ",
      title_pos = "center",
      zindex = 250,
    }))
    vim.wo[w].wrap = true
    vim.cmd.redraw()
    return b, w
  end)

  if not ok then
    local labels = {}
    for _, c in ipairs(choices) do table.insert(labels, "&" .. c.label) end
    local n = vim.fn.confirm(table.concat(body, "\n"), table.concat(labels, "\n"), 1)
    return (choices[n] or choices[#choices]).value
  end

  -- Wait for a key without blocking the event loop, so screen resets and
  -- resizes still get painted. During startup the terminal can clear the
  -- screen after the first draw (e.g. once it finishes answering nvim's
  -- startup queries), which left a blank screen while getchar() sat waiting,
  -- so keep fully repainting for the first couple of seconds.
  local size = vim.o.columns .. "x" .. vim.o.lines
  local started = vim.uv.now()
  local last_full = started
  local result
  while result == nil do
    local has_key, why = vim.wait(100, function() return vim.fn.getchar(1) ~= 0 end, 10)
    if has_key then
      local got, ch = pcall(vim.fn.getcharstr)
      if not got or ch == "\27" or ch == "q" or ch == "\3" then
        result = choices[#choices].value
      else
        for _, c in ipairs(choices) do
          if ch:lower() == c.key then result = c.value end
        end
      end
    elseif why == -2 then -- <C-c>
      result = choices[#choices].value
    else
      local now_size = vim.o.columns .. "x" .. vim.o.lines
      local now = vim.uv.now()
      if now_size ~= size then
        size = now_size
        pcall(vim.api.nvim_win_set_config, win, layout())
        vim.cmd("redraw!")
      elseif now - started < 2000 and now - last_full >= 250 then
        last_full = now
        vim.cmd("redraw!")
      else
        vim.cmd.redraw()
      end
    end
  end

  pcall(vim.api.nvim_win_close, win, true)
  pcall(vim.api.nvim_buf_delete, buf, { force = true })
  vim.cmd.redraw()
  return result
end

local function plural(n, word)
  return ("%d %s%s"):format(n, word, n == 1 and "" or "s")
end

local function disable()
  update_state({ disabled = true })
  notify("Startup sync prompt turned off. Run :nvim sync to check by hand.\n" .. REENABLE_HINT)
end

-- Prompts for `info` (from M.compare). Returns the choice made.
local function handle(info)
  local disabled = read_state().disabled
  local fork = info.src.fork
  local head = ("This config is %s behind %s"):format(plural(info.behind, "commit"), info.upstream)
  if info.ahead > 0 then
    head = head .. (" (and %s ahead)"):format(plural(info.ahead, "commit"))
  end

  local body = { head .. ".", "" }
  for _, c in ipairs(info.commits) do table.insert(body, "  " .. c) end
  if info.behind > #info.commits then
    table.insert(body, ("  ... and %d more"):format(info.behind - #info.commits))
  end

  local choices
  if info.state == "blocked" then
    local remote, branch = info.upstream:match("^([^/]+)/(.+)$")
    local cmd = fork and ("git pull %s %s"):format(remote, branch) or "git pull"
    vim.list_extend(body, { "", "Pulling could cause merge conflicts:" })
    for _, p in ipairs(info.problems) do table.insert(body, "  " .. p) end
    vim.list_extend(body, {
      "",
      ("Nothing was pulled. Sync with %s manually:"):format(remote),
      "  cd " .. repo .. " && " .. cmd,
    })
    choices = { { key = "o", label = "ok", value = "ok" } }
  else
    table.insert(body, "")
    table.insert(body, fork and "Merge these into your fork and push it to origin?" or "Pull these changes now?")
    choices = { { key = "y", label = "pull", value = "pull" } }
  end
  if disabled then
    vim.list_extend(body, { "", "Startup prompt is off; :nvim autosync turns it back on." })
  else
    table.insert(choices, { key = "d", label = "don't ask again", value = "disable" })
  end
  if info.state ~= "blocked" then
    table.insert(choices, { key = "n", label = "not now", value = "skip" })
  else
    -- keep "ok" as the <Esc> default
    table.insert(choices, table.remove(choices, 1))
  end

  local answer = prompt("nvim config", body, choices)
  if answer == "pull" then
    M.pull(info)
  elseif answer == "disable" then
    disable()
  end
  return answer
end

-- Prompts for each source in turn (origin first, then a fork's upstream),
-- comparing right before each prompt since an earlier pull moves HEAD.
-- Returns the infos that had nothing to pull.
local function run(list)
  local current = {}
  for _, src in ipairs(list) do
    local info = M.compare(src)
    if info.state == "current" then
      table.insert(current, info)
    elseif handle(info) == "disable" then
      break
    end
  end
  return current
end

-- entry points --------------------------------------------------------------

-- Startup check: quiet unless there is something to pull.
function M.startup()
  if #vim.api.nvim_list_uis() == 0 then return end -- headless / scripted
  local st = read_state()
  if st.disabled then return end

  local due = os.time() - (tonumber(st.last_fetch) or 0) >= FETCH_INTERVAL
  local list = M.sources({ fetch = due, timeout = STARTUP_FETCH_TIMEOUT, allow_stale = true })
  if list then run(list) end
end

-- :Nvim sync
function M.sync()
  vim.api.nvim_echo({ { "Checking " .. repo .. " for updates..." } }, false, {})
  vim.cmd.redraw()
  local list, why = M.sources({ fetch = true, timeout = MANUAL_FETCH_TIMEOUT })
  vim.api.nvim_echo({ { "" } }, false, {})
  local off = read_state().disabled and ("\nThe startup prompt is off. " .. REENABLE_HINT) or ""
  if not list then
    notify("Can't sync: " .. why .. off, vim.log.levels.WARN)
    return
  end
  local current = run(list)
  if #current == #list then
    local names = {}
    for _, info in ipairs(current) do
      local extra = (not info.src.fork and info.ahead > 0)
          and (" (%s ahead, not pushed)"):format(plural(info.ahead, "commit"))
          or ""
      table.insert(names, info.upstream .. extra)
    end
    notify(("Config is up to date with %s.%s"):format(table.concat(names, " and "), off))
  end
end

-- :Nvim autosync
function M.enable()
  update_state({ disabled = false })
  notify("Startup sync prompt turned on.")
end

function M.setup()
  local subcommands = { sync = M.sync, autosync = M.enable }
  vim.api.nvim_create_user_command("Nvim", function(o)
    local fn = subcommands[o.args]
    if fn then
      fn()
    else
      notify("Usage: :nvim sync | :nvim autosync", vim.log.levels.WARN)
    end
  end, {
    nargs = 1,
    desc = "nvim config sync (sync, autosync)",
    complete = function(lead)
      return vim.tbl_filter(function(s) return s:find(lead, 1, true) == 1 end, vim.tbl_keys(subcommands))
    end,
  })
  -- Let `:nvim sync` work as typed (user commands must start uppercase).
  vim.cmd([[cnoreabbrev <expr> nvim (getcmdtype() ==# ':' && getcmdline() ==# 'nvim') ? 'Nvim' : 'nvim']])

  -- Only on real startup, not when init.lua is re-sourced with :so.
  if vim.v.vim_did_enter == 0 then M.startup() end
end

return M
