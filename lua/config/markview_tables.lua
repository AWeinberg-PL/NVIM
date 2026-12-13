-- Fixes for markview.nvim table rendering.
--
-- 1. Column widths. markview sizes each column by guessing what a cell will look
--    like once rendered (markview/renderers/markdown/tostring.lua). The guess is
--    wrong for <br>/HTML, reference links, ==highlights==, latex and more, so a cell
--    comes out a character too wide or narrow and every divider after it in that
--    row shifts. Here tables are rendered last, after every inline preview exists,
--    and each cell's width is measured from what is actually drawn on it.
--
-- 2. Same-column marks. markview often puts a cell's padding and the next border
--    as two inline marks on the same column; Neovim doesn't guarantee which is drawn
--    first, so a border can land before its padding. Those are merged into one.
--
-- 3. Horizontal scrolling. Neovim skips the first 'leftcol' columns counting
--    concealed text at its full width, so rows with different amounts of hidden
--    markup before the scroll point shift by different amounts. While a window is
--    scrolled sideways, each table row is therefore hidden and redrawn at a fixed
--    window column, cut to the scroll position on every scroll, so every row moves
--    by exactly the same amount (like the border lines above and below the table).
--    Back at column 0 the normal per-cell layout returns, which keeps the cursor
--    on the cell it's in.

local md = require("markview.renderers.markdown")
local md_str = require("markview.renderers.markdown.tostring")

local orig_table = md.table
local orig_post_render = md.post_render
local orig_tostring = md_str.tostring

local pending = {}

-- markview's namespaces (one per language, created lazily), refreshed once per
-- render pass in post_render.
local mv_ns = {}

local function refresh_namespaces()
  mv_ns = {}
  for name, id in pairs(vim.api.nvim_get_namespaces()) do
    if name:match("^markview/") then mv_ns[id] = true end
  end
end

--- Display width of `s`. nvim_strwidth is a direct API call (no Vimscript);
--- tabs still go through strdisplaywidth, which expands them.
local function strwidth(s)
  if s:find("\t", 1, true) then return vim.fn.strdisplaywidth(s) end
  return vim.api.nvim_strwidth(s)
end

local function char_len(line, b)
  local byte = line:byte(b + 1)
  return (byte >= 0xF0 and 4) or (byte >= 0xE0 and 3) or (byte >= 0xC0 and 2) or 1
end

--- Everything drawn on one buffer row by markview and treesitter.
---@return table decor
local function collect(buffer, row, line, conceallevel)
  local decor = {
    hidden = {},    -- byte -> true
    repl = {},      -- byte -> replacement char (start of a conceal)
    inline = {},    -- col -> { {id, chunks} }
    overlay = {},   -- col -> { {id, chunks} }
    hl = {},        -- byte -> { hl groups }
    marks = {},     -- {ns, id} of markview marks that draw on this row
  }

  local function hide(from, to, char)
    from, to = math.max(from, 0), math.min(to, #line)
    if from >= to then return end
    if char and char ~= "" and conceallevel < 3 and not decor.hidden[from] then
      decor.repl[from] = char
    end
    for b = from, to - 1 do decor.hidden[b] = true end
  end

  local function add_hl(from, to, group)
    for b = math.max(from, 0), math.min(to, #line) - 1 do
      decor.hl[b] = decor.hl[b] or {}
      table.insert(decor.hl[b], group)
    end
  end

  -- treesitter: conceals and syntax highlight of the visible text
  local ok_p, parser = pcall(vim.treesitter.get_parser, buffer)
  if ok_p and parser then
    parser:for_each_tree(function(tstree, ltree)
      local root = tstree:root()
      local rs, _, re, rec = root:range()
      if row < rs or row > re or (row == re and rec == 0 and re > rs) then return end
      local lang = ltree:lang()
      local query = vim.treesitter.query.get(lang, "highlights")
      if not query then return end
      for id, node, metadata in query:iter_captures(root, buffer, row, row + 1) do
        local name = query.captures[id]
        local r = vim.treesitter.get_range(node, buffer, metadata[id])
        local sr, sc, er, ec = r[1], r[2], r[4], r[5]
        local from = sr < row and 0 or sc
        local to = er > row and #line or ec
        local meta = metadata[id] or {}
        local conceal = meta.conceal or metadata.conceal
        if conceal == nil and name == "conceal" then conceal = "" end

        if conceal ~= nil then
          if conceallevel > 0 then hide(from, to, conceal) end
        elseif not name:match("^_") and name ~= "spell" and name ~= "nospell" then
          add_hl(from, to, "@" .. name .. "." .. lang)
        end
      end
    end)
  end

  local marks = vim.api.nvim_buf_get_extmarks(buffer, -1, { row, 0 }, { row, -1 }, {
    details = true,
    overlap = true,
  })

  for _, m in ipairs(marks) do
    local id, mrow, mcol, d = m[1], m[2], m[3], m[4]
    if mv_ns[d.ns_id] then
      local to = (d.end_row and d.end_row > row) and #line or d.end_col
      local from = mrow < row and 0 or mcol
      local draws = false

      if d.conceal ~= nil and to then
        if conceallevel > 0 then hide(from, to, d.conceal) end
        draws = true
      end
      if d.hl_group and to then
        add_hl(from, to, d.hl_group)
        draws = true
      end
      if d.virt_text and mrow == row and (d.virt_text_pos == "inline" or d.virt_text_pos == "overlay") then
        local bucket = decor[d.virt_text_pos]
        bucket[mcol] = bucket[mcol] or {}
        table.insert(bucket[mcol], { id, d.virt_text })
        draws = true
      end

      if draws and mrow == row and not d.virt_lines then
        table.insert(decor.marks, { d.ns_id, id })
      end
    end
  end

  for _, bucket in ipairs({ decor.inline, decor.overlay }) do
    for _, list in pairs(bucket) do
      table.sort(list, function(a, b) return a[1] < b[1] end)
    end
  end

  return decor
end

local function leftcol_of(win)
  return vim.api.nvim_win_call(win, function() return vim.fn.winsaveview().leftcol end)
end

local function win_state(buffer)
  local win = require("markview.utils").buf_getwin(buffer)
  if type(win) ~= "number" then return 3, 0 end
  return vim.wo[win].conceallevel, leftcol_of(win)
end

--- Display width of buffer text [cs, ce) as it is actually drawn.
local function drawn_width(decor, line, cs, ce)
  local w = 0
  local b = cs
  while b < ce do
    for _, v in ipairs(decor.inline[b] or {}) do
      for _, chunk in ipairs(v[2]) do w = w + strwidth(chunk[1]) end
    end
    local len = char_len(line, b)
    if not decor.hidden[b] then
      w = w + strwidth(line:sub(b + 1, b + len))
    elseif decor.repl[b] then
      w = w + strwidth(decor.repl[b])
    end
    b = b + len
  end
  return w
end

--- markview often puts two inline marks at the same column (a cell's padding
--- and the next border). Neovim doesn't guarantee which of those is drawn
--- first, so merge each such group into one mark in creation order.
local function merge_inline_marks(buffer, row_start, row_end)
  local marks = vim.api.nvim_buf_get_extmarks(buffer, md.ns, { row_start, 0 }, { row_end, -1 }, { details = true })
  local groups, order = {}, {}

  for _, m in ipairs(marks) do
    local d = m[4]
    if d.virt_text_pos == "inline" and d.virt_text then
      local key = m[2] .. ":" .. m[3]
      if not groups[key] then
        groups[key] = {}
        order[#order + 1] = key
      end
      table.insert(groups[key], m)
    end
  end

  for _, key in ipairs(order) do
    local g = groups[key]
    if #g > 1 then
      table.sort(g, function(a, b) return a[1] < b[1] end)

      local target = g[#g]
      for _, m in ipairs(g) do
        if m[4].end_col then target = m end
      end

      local chunks = {}
      for _, m in ipairs(g) do
        vim.list_extend(chunks, m[4].virt_text)
        vim.api.nvim_buf_del_extmark(buffer, md.ns, m[1])
      end

      local d = target[4]
      vim.api.nvim_buf_set_extmark(buffer, md.ns, target[2], target[3], {
        undo_restore = false,
        invalidate = true,
        end_row = d.end_col and (d.end_row or target[2]) or nil,
        end_col = d.end_col,
        conceal = d.conceal,
        priority = d.priority,
        right_gravity = d.right_gravity,
        hl_group = d.hl_group,
        hl_mode = d.hl_mode or "combine",
        virt_text_pos = "inline",
        virt_text = chunks,
      })
    end
  end
end

-- Flattened rows, per buffer: { mark = extmark id, chunks = rendered row }.
local flat = {}
local flat_rows = {}

--- The part of `chunks` that is visible from display column `from`, `width`
--- cells wide (a wide char cut by either edge becomes a space).
local function slice(chunks, from, width)
  local out, col = {}, 0
  local to = from + width
  for _, chunk in ipairs(chunks) do
    local text = {}
    for _, ch in ipairs(vim.fn.split(chunk[1], "\\zs")) do
      local w = strwidth(ch)
      if col >= to then break end
      if col >= from and col + w <= to then
        text[#text + 1] = ch
      elseif col + w > from then
        text[#text + 1] = string.rep(" ", math.min(col + w, to) - math.max(col, from))
      end
      col = col + w
    end
    if #text > 0 then out[#out + 1] = { table.concat(text), chunk[2] } end
    if col >= to then break end
  end
  return out
end

local function view_of(win)
  local info = vim.fn.getwininfo(win)[1]
  return leftcol_of(win), info.width - info.textoff
end

--- Redraw the flattened rows of `buffer` for `win`'s horizontal scroll.
local function update_flat(buffer, win)
  local rows = flat[buffer]
  if not rows or not vim.api.nvim_win_is_valid(win) then return end
  local leftcol, width = view_of(win)

  for i = #rows, 1, -1 do
    local f = rows[i]
    local pos = vim.api.nvim_buf_get_extmark_by_id(buffer, md.ns, f.mark, {})
    if not pos[1] then
      table.remove(rows, i)
    else
      vim.api.nvim_buf_set_extmark(buffer, md.ns, pos[1], pos[2], {
        id = f.mark,
        undo_restore = false,
        invalidate = true,
        virt_text = slice(f.chunks, leftcol, width),
        virt_text_win_col = 0,
        hl_mode = "combine",
      })
    end
  end
end

--- Replace everything drawn on a table row with the rendered row drawn at a
--- fixed window column (sliced to the scroll position by update_flat) and
--- hide the source line behind it.
local function flatten_row(buffer, row, conceallevel)
  local line = vim.api.nvim_buf_get_lines(buffer, row, row + 1, false)[1]
  if not line or row < 0 then return end

  -- A blank line between two tables carries both their borders: do it once.
  flat_rows[buffer] = flat_rows[buffer] or {}
  if flat_rows[buffer][row] then return end
  flat_rows[buffer][row] = true

  local decor = collect(buffer, row, line, conceallevel)
  local chunks = {}

  local function push(text, hl)
    if text == "" then return end
    local last = chunks[#chunks]
    if last and vim.deep_equal(last[2], hl) then
      last[1] = last[1] .. text
    else
      chunks[#chunks + 1] = { text, hl }
    end
  end

  local skip = 0 -- display cells still covered by an overlay
  local b = 0
  while true do
    for _, v in ipairs(decor.inline[b] or {}) do
      for _, chunk in ipairs(v[2]) do push(chunk[1], chunk[2]) end
    end
    for _, v in ipairs(decor.overlay[b] or {}) do
      for _, chunk in ipairs(v[2]) do
        push(chunk[1], chunk[2])
        skip = skip + strwidth(chunk[1])
      end
    end

    if b >= #line then break end

    local len = char_len(line, b)
    local text
    if not decor.hidden[b] then
      text = line:sub(b + 1, b + len)
    elseif decor.repl[b] then
      text = decor.repl[b]
    end

    if text then
      local w = strwidth(text)
      if skip > 0 then
        skip = skip - w
        if skip < 0 then push(string.rep(" ", -skip)); skip = 0 end
      else
        push(text, decor.hl[b] and vim.deepcopy(decor.hl[b]) or nil)
      end
    end

    b = b + len
  end

  for _, mark in ipairs(decor.marks) do
    pcall(vim.api.nvim_buf_del_extmark, buffer, mark[1], mark[2])
  end

  if #chunks == 0 then return end

  if #line > 0 then
    vim.api.nvim_buf_set_extmark(buffer, md.ns, row, 0, {
      undo_restore = false,
      invalidate = true,
      end_col = #line,
      conceal = "",
    })
  end

  -- Neovim won't scroll past the end of the cursor's line, so give the row
  -- (invisible) room up to the rendered width, before its last character.
  local rendered = 0
  for _, chunk in ipairs(chunks) do rendered = rendered + strwidth(chunk[1]) end
  local pad = rendered - strwidth(line)
  if pad > 0 and #line > 0 then
    local last = #line - 1
    while last > 0 and line:byte(last + 1) >= 0x80 and line:byte(last + 1) < 0xC0 do last = last - 1 end
    vim.api.nvim_buf_set_extmark(buffer, md.ns, row, last, {
      undo_restore = false,
      invalidate = true,
      virt_text_pos = "inline",
      virt_text = { { string.rep(" ", pad) } },
    })
  end

  local mark = vim.api.nvim_buf_set_extmark(buffer, md.ns, row, 0, {
    undo_restore = false,
    invalidate = true,
    virt_text = {},
    virt_text_win_col = 0,
  })
  flat[buffer] = flat[buffer] or {}
  table.insert(flat[buffer], { mark = mark, chunks = chunks })
end

local function render_table(buffer, item)
  local row0 = item.range.row_start
  local conceallevel, leftcol = win_state(buffer)
  local widths = {}

  local function measure(row, cols)
    local line = vim.api.nvim_buf_get_lines(buffer, row, row + 1, false)[1] or ""
    local lead = #(line:match("^%s*"))
    local ok, decor = pcall(collect, buffer, row, line, conceallevel)
    for _, col in ipairs(cols) do
      if col.class == "column" then
        local w = ok and drawn_width(decor, line, lead + col.col_start, lead + col.col_end)
        widths[#widths + 1] = w or false
      end
    end
  end

  -- Same order markview's table renderer calls tostring() in:
  -- header cells, then each body row's cells.
  measure(row0, item.header)
  for r, cols in ipairs(item.rows) do
    measure(row0 + 1 + r, cols)
  end

  local i = 0
  md_str.tostring = function(buf, text, update_cache)
    i = i + 1
    local w = widths[i]
    if w then return string.rep(" ", w) end
    return orig_tostring(buf, text, update_cache)
  end

  -- markview skips tables while the window is scrolled sideways; since rows
  -- are flattened below they render fine scrolled, so report leftcol = 0.
  local orig_winsaveview = vim.fn.winsaveview
  vim.fn.winsaveview = function(...)
    local view = orig_winsaveview(...)
    view.leftcol = 0
    return view
  end

  local ok, err = pcall(orig_table, buffer, item)
  md_str.tostring = orig_tostring
  vim.fn.winsaveview = orig_winsaveview
  if not ok then error(err) end

  local r = item.range
  merge_inline_marks(buffer, r.row_start, r.row_end)

  -- Only while scrolled sideways: in a flattened row the cursor isn't drawn on
  -- the cell it's in, so markview's own layout is better when not scrolled.
  if conceallevel > 0 and leftcol > 0 then
    -- The top / bottom borders are drawn on the blank lines around the table.
    -- Neovim draws virtual text from its start once the view is scrolled past
    -- its end, so a narrow table's borders would follow a wider table's scroll.
    for row = r.row_start - 1, r.row_end do
      local line = vim.api.nvim_buf_get_lines(buffer, row, row + 1, false)[1]
      local inside = row >= r.row_start and row < r.row_end
      if line and (inside or line:match("^%s*$")) then
        flatten_row(buffer, row, conceallevel)
      end
    end
    local win = require("markview.utils").buf_getwin(buffer)
    if type(win) == "number" then update_flat(buffer, win) end
  end
end

-- Defer tables until post_render, when every language's inline previews
-- (links, code spans, html, latex, ...) have been placed.
md.table = function(buffer, item)
  pending[#pending + 1] = { buffer, item }
end

md.post_render = function(buffer, content)
  local queue = pending
  pending = {}
  refresh_namespaces()
  flat[buffer] = {}
  flat_rows[buffer] = {}

  for _, p in ipairs(queue) do
    if p[1] == buffer then
      local ok, err = pcall(render_table, buffer, p[2])
      if not ok then
        vim.notify("markview table: " .. tostring(err), vim.log.levels.DEBUG)
      end
    end
  end

  return orig_post_render(buffer, content)
end

--- Display column (0-based, counting inline virtual text) of byte `col` on `lnum`.
local function vcol_of(lnum, col)
  return vim.fn.virtcol({ lnum, col + 1 }) - 1
end

--- Byte column on `lnum` nearest to `col` whose display column satisfies `ok`,
--- searching in direction `step` (+1 / -1). Must be called in the window.
local function find_col(lnum, col, step, ok)
  local len = #(vim.fn.getline(lnum))
  while col >= 0 and col < len do
    if ok(vcol_of(lnum, col)) then return col end
    col = col + step
  end
  return nil
end

-- Re-render when a markdown window scrolls onto / off column 0.
local last_leftcol = {}

vim.api.nvim_create_autocmd("WinScrolled", {
  group = vim.api.nvim_create_augroup("MarkviewTableScroll", { clear = true }),
  callback = function()
    for win, delta in pairs(vim.v.event) do
      win = tonumber(win)
      if win and delta.leftcol and delta.leftcol ~= 0 and vim.api.nvim_win_is_valid(win) then
        local buf = vim.api.nvim_win_get_buf(win)
        local leftcol = leftcol_of(win)
        local was = last_leftcol[win] or 0
        last_leftcol[win] = leftcol
        -- Tables are only previewed while text is concealed (markview turns
        -- conceal off in modes it doesn't preview, e.g. visual mode).
        local active = vim.bo[buf].filetype == "markdown" and vim.wo[win].conceallevel > 0
        -- Moving the cursor in visual/select mode would change the selection.
        local may_move = vim.api.nvim_get_mode().mode:sub(1, 1) == "n"

        if (was == 0) ~= (leftcol == 0) and active then
          pcall(require("markview.actions").render, buf)

          -- A table row's column numbering changes between the two layouts, which
          -- can make Neovim pull the view back to keep the cursor visible.
          -- Keep the view where it was scrolled to.
          if leftcol > 0 then
            vim.api.nvim_win_call(win, function()
              local cur = vim.api.nvim_win_get_cursor(win)
              if not may_move then
                last_leftcol[win] = vim.fn.winsaveview().leftcol
                return
              end
              local _, width = view_of(win)
              local function visible(v) return v >= leftcol and v < leftcol + width end
              if not visible(vcol_of(cur[1], cur[2])) then
                local target = find_col(cur[1], cur[2], 1, visible)
                  or find_col(cur[1], cur[2], -1, visible)
                if target then vim.api.nvim_win_set_cursor(win, { cur[1], target }) end
              end
              vim.fn.winrestview({ leftcol = leftcol })
              last_leftcol[win] = vim.fn.winsaveview().leftcol
            end)
            pcall(update_flat, buf, win)
          else
            -- Back at column 0: in markview's layout the cursor's column counts
            -- the padding before it, which can put it past the right edge and make
            -- Neovim scroll right again. Pull the cursor onto the screen instead.
            vim.api.nvim_win_call(win, function()
              local cur = vim.api.nvim_win_get_cursor(win)
              if not may_move then
                last_leftcol[win] = vim.fn.winsaveview().leftcol
                return
              end
              local _, width = view_of(win)
              if vcol_of(cur[1], cur[2]) >= width then
                local target = find_col(cur[1], cur[2], -1, function(v) return v < width end)
                if target then vim.api.nvim_win_set_cursor(win, { cur[1], target }) end
              end
              vim.fn.winrestview({ leftcol = 0 })
              last_leftcol[win] = 0
            end)
          end
        elseif leftcol > 0 and active then
          pcall(update_flat, buf, win)
        end
      end
    end
  end,
})
