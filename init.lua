-- Check the config repo against origin and offer to pull before lazy.nvim
-- reads the plugin specs (see lua/config/sync.lua; :nvim sync / :nvim autosync).
require("config.sync").setup()

-- lazy.nvim bootstrap + plugin setup. Loaded first; require() caches it, so
-- re-sourcing this file (:so) won't call lazy.setup() a second time.
require("config.lazy")

-- Drop the other cached config modules so `:so %` re-runs them.
-- (Plugin spec changes in lua/plugins.lua still need a restart or :Lazy.)
for name in pairs(package.loaded) do
  if name:match("^config%.") and name ~= "config.lazy" then
    package.loaded[name] = nil
  end
end

require("config.cmp")
require("config.colors")
require("config.conform")
require("config.gitdiff")
require("config.harpoon")
require("config.image")
require("config.lsp_settings")
require("config.neotree")
require("config.remap")
require("config.set")
require("config.telescope")
require("config.treesitter")
require("config.undotree")
