# Aidan's NeoVim Setup

A personal Neovim config managed with [lazy.nvim](https://github.com/folke/lazy.nvim). Leader is
`<Space>`, local leader is `+`.

## Install

```bash
git clone <this repo> ~/.config/nvim
nvim
```

lazy.nvim bootstraps itself and installs every plugin on first launch. Mason then installs the
language servers and the `tree-sitter` CLI, and ripgrep is downloaded if it isn't already on
`PATH`.

`lazy-lock.json` is not tracked, so each machine keeps its own plugin versions (`:Lazy update`
on one machine doesn't change the others).

## Keeping machines in sync

On startup, before lazy.nvim loads, the config fetches its `origin` branch (at most every 5
minutes, giving up after 3 seconds) and, if it's behind, a popup lists the new commits and offers
to pull them. Pulled plugin specs take effect in that same launch.

- **Conflicts are never pulled.** If local commits would conflict with origin's, or you have
  uncommitted changes to files the pull would change, the popup says so and tells you to run
  `git pull` yourself.
- **`[d] don't ask again`** turns the startup prompt off on that machine (stored in
  `stdpath("state")`, not in the repo).
- **`:nvim sync`** checks right away, even with the prompt off. **`:nvim autosync`** turns the
  startup prompt back on. (`:Nvim` also works; lowercase is rewritten to it.)
- Changes to `init.lua` or the sync code itself need a restart to take effect.

### Forks

A fork (e.g. one with work-only tweaks) can follow this repo too. Add it as a remote named
`upstream`:

```bash
git remote add upstream git@github.com:Aidan3445/NVIM.git
```

After checking the fork's own `origin`, the sync checks `upstream/main` and offers to merge its
commits on top of the fork's changes, blocking if they'd conflict. A successful merge is pushed
to the fork's `origin` in the background, so GitHub doesn't show the fork as behind. It only
pushes if the branch matched `origin` before the merge; otherwise it tells you to push yourself.

## Dependencies

Required:

- **Neovim 0.11+** (uses `vim.lsp.config` / `vim.lsp.enable`)
- **git**
- **curl** and **tar** (lazy.nvim bootstrap, ripgrep download)
- **C compiler** (`cc`) for building treesitter parsers — on macOS: `xcode-select --install`
- **Node.js** (Copilot, and the npm-based servers Mason installs)
- **A Nerd Font** for icons

Optional:

- **A terminal that supports the kitty graphics protocol** (kitty, WezTerm, Ghostty) and
  **ImageMagick** (`magick`) for inline images via image.nvim
- **Xcode** (`xcrun sourcekit-lsp`) for Swift / Obj-C
- **GitHub Copilot** access for `copilot.vim`

Installed automatically:

- **ripgrep** — downloaded into `stdpath("data")/bin` if `rg` isn't found
- **tree-sitter CLI** — via Mason if `tree-sitter` isn't found
- **Language servers** (via Mason): `eslint-lsp`, `harper-ls`, `json-lsp`,
  `lua-language-server`, `pyright`, `tailwindcss-language-server`, `typescript-language-server`

## Plugins

| Plugin | Purpose |
| --- | --- |
| [folke/lazy.nvim](https://github.com/folke/lazy.nvim) | Plugin manager |
| [folke/tokyonight.nvim](https://github.com/folke/tokyonight.nvim) | Colorscheme (`tokyonight-moon`) |
| [norcalli/nvim-colorizer.lua](https://github.com/norcalli/nvim-colorizer.lua) | Highlights color codes |
| [folke/which-key.nvim](https://github.com/folke/which-key.nvim) | Keymap hints |
| [folke/neodev.nvim](https://github.com/folke/neodev.nvim) | Neovim Lua API types |
| [folke/neoconf.nvim](https://github.com/folke/neoconf.nvim) | Per-project settings |
| [nvim-telescope/telescope.nvim](https://github.com/nvim-telescope/telescope.nvim) | Fuzzy finder |
| [nvim-lua/plenary.nvim](https://github.com/nvim-lua/plenary.nvim) | Lua utility library |
| [nvim-neo-tree/neo-tree.nvim](https://github.com/nvim-neo-tree/neo-tree.nvim) | File tree, buffer list and git panel |
| [MunifTanjim/nui.nvim](https://github.com/MunifTanjim/nui.nvim) | UI components (neo-tree) |
| [nvim-tree/nvim-web-devicons](https://github.com/nvim-tree/nvim-web-devicons) | File icons |
| [3rd/image.nvim](https://github.com/3rd/image.nvim) | Inline image rendering |
| [theprimeagen/harpoon](https://github.com/ThePrimeagen/harpoon) (`harpoon2`) | Quick file marks |
| [nvim-treesitter/nvim-treesitter](https://github.com/nvim-treesitter/nvim-treesitter) (`main`) | Syntax parsing / highlighting |
| [mason-org/mason.nvim](https://github.com/mason-org/mason.nvim) | Installs LSPs and tools |
| [mason-org/mason-lspconfig.nvim](https://github.com/mason-org/mason-lspconfig.nvim) | Bridges Mason and lspconfig |
| [neovim/nvim-lspconfig](https://github.com/neovim/nvim-lspconfig) | LSP server configs |
| [hrsh7th/nvim-cmp](https://github.com/hrsh7th/nvim-cmp) | Completion engine |
| [hrsh7th/cmp-nvim-lsp](https://github.com/hrsh7th/cmp-nvim-lsp) | LSP completion source |
| [hrsh7th/cmp-buffer](https://github.com/hrsh7th/cmp-buffer) | Buffer completion source |
| [hrsh7th/cmp-path](https://github.com/hrsh7th/cmp-path) | Path completion source |
| [hrsh7th/cmp-cmdline](https://github.com/hrsh7th/cmp-cmdline) | Command-line completion source |
| [L3MON4D3/LuaSnip](https://github.com/L3MON4D3/LuaSnip) | Snippet engine |
| [saadparwaiz1/cmp_luasnip](https://github.com/saadparwaiz1/cmp_luasnip) | LuaSnip completion source |
| [hrsh7th/vim-vsnip](https://github.com/hrsh7th/vim-vsnip) | Snippet engine (installed, not active) |
| [hrsh7th/cmp-vsnip](https://github.com/hrsh7th/cmp-vsnip) | vsnip completion source (installed, not active) |
| [rafamadriz/friendly-snippets](https://github.com/rafamadriz/friendly-snippets) | Snippet collection |
| [github/copilot.vim](https://github.com/github/copilot.vim) | AI completions |
| [stevearc/conform.nvim](https://github.com/stevearc/conform.nvim) | Formatting |
| [tpope/vim-fugitive](https://github.com/tpope/vim-fugitive) | Git commands and diffs |
| [airblade/vim-gitgutter](https://github.com/airblade/vim-gitgutter) | Git signs in the gutter |
| [mbbill/undotree](https://github.com/mbbill/undotree) | Undo history tree |
| [OXY2DEV/markview.nvim](https://github.com/OXY2DEV/markview.nvim) | In-buffer Markdown rendering |
| [hat0uma/csvview.nvim](https://github.com/hat0uma/csvview.nvim) | Column-aligned CSV view |
| [joelbeedle/pseudo-syntax](https://github.com/joelbeedle/pseudo-syntax) | Pseudocode syntax highlighting |


## Feature highlights

- **Config auto-sync** — offers to pull new commits on startup, and keeps forks in step with
  this repo; see [Keeping machines in sync](#keeping-machines-in-sync).
- **Self-installing tools** — language servers, the tree-sitter CLI and ripgrep install
  themselves on a fresh machine.
- **LSP** — TypeScript, ESLint, Tailwind, Lua, Python (Pyright, picks up a project `.venv`),
  JSON, Swift/Obj-C (sourcekit), and Harper grammar checking for Markdown, text and commit
  messages.
- **neo-tree git panel** — stage, unstage, revert, commit and push from the tree; `P` previews
  the file's `git diff HEAD` in a float. `:DS` toggles whether `.DS_Store` shows with hidden
  files.
- **Git diffs** — `<leader>gv` / `<leader>gh` open a vertical / horizontal fugitive diff of the
  current file.
- **Inline images** — images render in Markdown, Neorg and Typst buffers, and image files open
  as images. In Markdown only `![alt](path-or-url)` images render, not HTML `<img>` tags.
  Needs ImageMagick (see Requirements); without it images fail silently.
- **CSV view** — `:CsvViewToggle` aligns columns, with `<Tab>` / `<Enter>` field navigation.
- **Spell check** on by default (`en_us`), with a custom word list in `spell/`.

## Key mappings

| Keys | Action |
| --- | --- |
| `<leader>f` | Toggle neo-tree |
| `<leader>pv` | Open netrw (`:Ex`) |
| `\` | Reveal current file in neo-tree |
| `<leader>pf` / `<C-p>` | Find files / git files |
| `<leader>ps` / `<leader>gl` | Grep for a string / live grep |
| `<leader>a` / `<C-e>` | Harpoon: add file / open menu |
| `<C-h>` `<C-t>` `<C-n>` `<C-s>` | Harpoon: jump to file 1–4 |
| `<C-S-p>` / `<C-S-n>` | Harpoon: previous / next file |
| `gd` / `<leader>GD` | Go to definition / in a vertical split |
| `<leader>gr` `<leader>gi` `<leader>gt` | References / implementations / type definition |
| `K` / `<leader>k` | Hover / signature help |
| `<leader>e` | Line diagnostics |
| `<leader>vca` / `<leader>vrn` | Code action / rename |
| `<leader>S` | Format and save |
| `<leader>gv` / `<leader>gh` | Git diff (vertical / horizontal) |
| `<leader>u` | Toggle undotree |
| `<leader>y` / `<leader>p` | Yank to system clipboard / paste without overwriting register |
| `<leader>pwd` | Copy current file's path to clipboard |
| `<C-a>` / `<C-c>` | Select all / increment number |
| `J` / `K` (visual) | Move selection down / up |
| `<C-l>` `<C-k>` (insert) | Copilot: accept line / word |
| `<C-n>` `<C-p>` `<C-j>` (insert) | Copilot: next / previous / dismiss |
| `<C-m>` (insert) | Copilot: request a suggestion |

