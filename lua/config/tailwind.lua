-- Tailwind language server preferences.
--
-- With no lua/config/tailwind_prefs.lua this changes nothing: the server runs
-- with its own defaults. A machine or a fork that wants more commits that file,
-- returning any of:
--
--   settings        merged into the server's tailwindCSS settings, e.g.
--                   classFunctions, experimental.classRegex, lint = { ... }
--   hide_canonical  Lua patterns. The server suggests rewriting a class in its
--                   canonical form ("The class `w-[390px]` can be written as
--                   `w-97.5`", with a quick fix); a suggestion whose new class
--                   matches one of these is hidden, quick fix included.
--   hide            functions(diagnostic) returning true to hide any other
--                   tailwindcss diagnostic
--
-- To turn every canonical suggestion off instead, use
-- settings = { lint = { suggestCanonicalClasses = 'ignore' } }.

local M = {}

local function load_prefs()
  local ok, prefs = pcall(require, 'config.tailwind_prefs')
  if not ok then
    -- Missing is fine; a prefs file that fails to load is worth saying.
    if not tostring(prefs):find("module 'config.tailwind_prefs' not found", 1, true) then
      vim.notify('tailwind_prefs.lua: ' .. tostring(prefs), vim.log.levels.WARN)
    end
    prefs = {}
  end
  return vim.tbl_extend('keep', prefs, { settings = {}, hide_canonical = {}, hide = {} })
end

-- The class a canonical suggestion would write instead, or nil.
function M.canonical_target(d)
  if d.code ~= 'suggestCanonicalClasses' then return nil end
  return d.message and d.message:match('can be written as `(.-)`')
end

-- Whether to show a tailwindcss diagnostic, given the prefs.
function M.keep(d, prefs)
  local target = M.canonical_target(d)
  if target then
    for _, pattern in ipairs(prefs.hide_canonical) do
      if target:find(pattern) then return false end
    end
  end
  for _, hide in ipairs(prefs.hide) do
    if hide(d) then return false end
  end
  return true
end

function M.setup()
  local prefs = load_prefs()
  M.prefs = prefs
  local config = { settings = { tailwindCSS = prefs.settings } }

  if #prefs.hide_canonical > 0 or #prefs.hide > 0 then
    local function filter(list)
      return list and vim.tbl_filter(function(d) return M.keep(d, prefs) end, list)
    end
    config.handlers = {
      -- pushed diagnostics (what tailwindcss-language-server sends)
      ['textDocument/publishDiagnostics'] = function(err, result, ctx)
        if result then result.diagnostics = filter(result.diagnostics) end
        return vim.lsp.diagnostic.on_publish_diagnostics(err, result, ctx)
      end,
      -- pulled diagnostics, in case a later server version switches
      ['textDocument/diagnostic'] = function(err, result, ctx)
        if result and result.items then result.items = filter(result.items) end
        return vim.lsp.diagnostic.on_diagnostic(err, result, ctx)
      end,
    }
  end

  vim.lsp.config('tailwindcss', config)
end

return M
