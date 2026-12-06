--- Read-only document projections. Tables use real lines, never virtual rows.
local bases = require "obsidian.bases"
local cache = require "obsidian.cache"
local Document = require "obsidian.parse.document"
local formatter = require "obsidian.bases.table"
local M = {}
local namespace = vim.api.nvim_create_namespace "obsidian-bases-viewer"
local states = {}
M.namespace = namespace

local table_help = "Enter: open link/note · Tab: view · ]b/[b: page · r: refresh · q: source"

local function current_block(buf)
  local state = states[buf]
  if state and vim.api.nvim_get_current_buf() == buf then
    return (state.row_blocks or {})[vim.api.nvim_win_get_cursor(0)[1]]
  end
end

---@param buf integer
---@return string[], table
local function source_context(buf)
  local path = vim.api.nvim_buf_get_name(buf)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local note = require("obsidian.note").from_lines(lines, path ~= "" and path or nil, { max_lines = #lines })
  local row = cache.is_ready() and cache.notes.find(path) or nil
  local context = vim.deepcopy(note.metadata or {})
  context.file = bases.file_context(path ~= "" and path or tostring(Obsidian.dir) .. "/Untitled.md", row or {})
  context.file.properties = note.metadata or {}
  return lines, context
end

local function vault_root()
  return vim.fs.normalize(vim.uv.fs_realpath(tostring(Obsidian.dir)) or tostring(Obsidian.dir)):gsub("/+$", "")
end

local function base_path(target, source)
  local root = vault_root()
  local candidates = { vim.fs.joinpath(vim.fs.dirname(source), target), vim.fs.joinpath(root, target) }
  for _, candidate in ipairs(candidates) do
    local real = vim.uv.fs_realpath(candidate)
    real = real and vim.fs.normalize(real)
    if real and real:sub(1, #root + 1) == root .. "/" and real:match "%.base$" then
      return real
    end
  end
end

---Discover constructs using existing Markdown regions; examples/comments stay text.
function M.blocks(buf, lines)
  local path = vim.api.nvim_buf_get_name(buf)
  if path:match "%.base$" then
    return { { first = 0, last = #lines, source = table.concat(lines, "\n") } }
  end
  local doc = Document.parse(lines)
  local blocks, hidden = {}, {}
  for _, region in ipairs(doc.regions) do
    if region.kind == "fenced_code" then
      local first, last = region.range.start_row, region.range.end_row
      for row = first, last - 1 do
        hidden[row] = true
      end
      local opening = lines[first + 1]
      if region.termination == "delimiter" and opening:match "^%s*[`~]+%s*base%s*$" then
        local body = {}
        for row = first + 1, last - 2 do
          body[#body + 1] = lines[row + 1]
        end
        blocks[#blocks + 1] = { first = first, last = last, source = table.concat(body, "\n") }
      end
    elseif
      region.kind == "frontmatter"
      or region.kind == "html_comment"
      or region.kind == "obsidian_comment"
      or region.kind == "indented_code"
    then
      for row = region.range.start_row, region.range.end_row - 1 do
        hidden[row] = true
      end
    end
  end
  for row, text in ipairs(lines) do
    if not hidden[row - 1] then
      local target = text:match "^%s*!%[%[(.-)%]%]%s*$"
      if target then
        local link = target:match "^[^|]+" or target
        local file, view = link:match "^(.-%.base)#(.+)$"
        file = file or (link:match "%.base$" and link)
        if file then
          local resolved = base_path(file, path)
          local source
          if resolved then
            local loaded = vim.fn.bufnr(resolved)
            local ok, content
            if loaded >= 0 and vim.api.nvim_buf_is_loaded(loaded) then
              ok, content = true, vim.api.nvim_buf_get_lines(loaded, 0, -1, false)
            else
              ok, content = pcall(vim.fn.readfile, resolved)
            end
            if ok then
              source = table.concat(content, "\n")
            end
          end
          blocks[#blocks + 1] = {
            first = row - 1,
            last = row,
            source = source,
            view = view,
            path = resolved,
            error = not resolved and ("Base not found: " .. file) or nil,
          }
        end
      end
    end
  end
  table.sort(blocks, function(a, b)
    return a.first < b.first
  end)
  return blocks
end

local function dispose(buf)
  local state = states[buf]
  if not state then
    return
  end
  states[buf] = nil
  if state.markview then
    pcall(state.markview.clear, state.markview, buf)
  end
  if state.timer then
    state.timer:stop()
    state.timer:close()
  end
  if state.unregister then
    state.unregister()
  end
  for win, wrap in pairs(state.wrap or {}) do
    if vim.api.nvim_win_is_valid(win) then
      vim.wo[win].wrap = wrap
    end
  end
  for win, concealcursor in pairs(state.concealcursor or {}) do
    if vim.api.nvim_win_is_valid(win) then
      vim.wo[win].concealcursor = concealcursor
    end
  end
  if vim.api.nvim_buf_is_valid(buf) then
    pcall(vim.api.nvim_buf_clear_namespace, buf, namespace, 0, -1)
  end
  pcall(vim.api.nvim_del_augroup_by_id, state.group)
  if state.on_close then
    state.on_close()
  end
end
M.detach = dispose

-- Keep table borders uniform without changing header/link text or global Markview settings.
local function markview_config()
  local ok, spec = pcall(require, "markview.spec")
  if not ok or type(spec.config) ~= "table" or type(spec.get) ~= "function" then
    return
  end
  local tables = spec.get({ "markdown", "tables" }, { ignore_enable = true })
  if type(tables) ~= "table" or type(tables.hl) ~= "table" then
    return
  end
  local config = vim.deepcopy(spec.config)
  config.markdown = config.markdown or {}
  config.markdown.tables = vim.deepcopy(tables)
  ---@type table<string, string[]>
  local highlights = vim.deepcopy(tables.hl)
  config.markdown.tables.hl = highlights
  local border = highlights.row and highlights.row[1] or "MarkviewTableBorder"
  for _, part in ipairs { "top", "header", "separator", "row", "bottom", "overlap" } do
    if type(highlights[part]) == "table" then
      for index in ipairs(highlights[part]) do
        highlights[part][index] = border
      end
    end
  end
  return config
end

function M.refresh(buf, force, refresh_block)
  local state = states[buf]
  if not state or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  if not vim.api.nvim_buf_is_valid(state.source) or not vim.api.nvim_buf_is_loaded(state.source) then
    dispose(buf)
    return
  end
  if vault_root() ~= state.root then
    vim.notify("Bases: active workspace changed; reopen this view to query it", vim.log.levels.WARN)
    return
  end
  ---@type boolean, any, any
  local ok, lines, context = pcall(source_context, state.source)
  if not ok then
    lines, context = { "Cannot parse source: " .. tostring(lines) }, {}
  end
  local tick = vim.api.nvim_buf_get_changedtick(state.source)
  local reuse = state.tick == tick and state.generation == cache.generation()
  local blocks = M.blocks(state.source, lines)
  state.base_paths = {}
  local next_results, next_definitions = {}, {}
  local output, marks, targets, row_blocks, cell_targets = {}, {}, {}, {}, {}
  local source_rows = {}
  local function append(text, source_row)
    output[#output + 1] = text
    source_rows[#output] = source_row or 0
  end
  local next_row = 0
  state.block_starts = {}
  for index, block in ipairs(blocks) do
    state.block_starts[index] = block.first + 1
    if block.path then
      state.base_paths[block.path] = true
    end
    for row = next_row, block.first - 1 do
      append(lines[row + 1], row + 1)
    end
    append(table_help)
    marks[#marks + 1] = { row = #output - 1, group = "Comment" }
    row_blocks[#output] = index
    append ""
    row_blocks[#output] = index
    local definition, err = bases.parse(block.source or "")
    local result
    if
      reuse
      and not force
      and index ~= refresh_block
      and state.definitions[index] == block.source
      and state.results[index]
    then
      result = state.results[index]
    elseif definition then
      result, err = bases.query(definition, { view = state.views[index] or block.view, this = context })
    end
    next_results[index], next_definitions[index] = result, block.source
    local offset = #output
    if result then
      local table_view = formatter.format(result, {
        page = state.pages[index] or 1,
        page_size = state.page_size,
        max_width = state.max_width,
        markdown = state.markview ~= nil,
      })
      state.pages[index] = table_view.page
      for _, text in ipairs(table_view.lines) do
        append(text)
        row_blocks[#output] = index
      end
      for _, mark in ipairs(table_view.highlights) do
        marks[#marks + 1] = { row = offset + mark.row, group = mark.group, col = mark.col, end_col = mark.end_col }
      end
      for row, cells in pairs(table_view.cell_targets or {}) do
        cell_targets[offset + row] = cells
      end
      for row, target in pairs(table_view.targets) do
        targets[offset + row] = target
      end
    else
      local message = "Bases: "
        .. (block.error or (err and err.code .. " at " .. err.location .. ": " .. err.message) or "Query unavailable")
      message = message:gsub("[%z\1-\31\127]", " ")
      if state.markview then
        message = formatter.escape_text(message)
      end
      append(message)
      marks[#marks + 1] = { row = offset, group = "DiagnosticError" }
      row_blocks[#output] = index
    end
    next_row = block.last
  end
  for row = next_row, #lines - 1 do
    append(lines[row + 1], row + 1)
  end
  local cursor = vim.api.nvim_get_current_buf() == buf and vim.api.nvim_win_get_cursor(0) or nil
  if state.markview then
    pcall(state.markview.clear, state.markview, buf)
  end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, output)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  state.source_rows = source_rows
  local visible_links = {}
  for row = 1, #output do
    for _, cell in ipairs(cell_targets[row] or {}) do
      for _, target in ipairs(cell.links) do
        local raw = target.raw
        if not raw then
          local destination = vim.fs.joinpath(state.root, target.path)
          destination = require("obsidian.uri").encode(destination, { keep_path_sep = true })
          if target.fragment then
            destination = destination
              .. "#"
              .. require("obsidian.uri").encode(target.fragment, { keep_path_sep = true })
          end
          raw = "[" .. formatter.escape_text(target.display or target.path) .. "](" .. destination .. ")"
        end
        visible_links[#visible_links + 1] = {
          link = raw,
          display = target.display,
          source_path = target.source and vim.fs.joinpath(state.root, target.source)
            or vim.api.nvim_buf_get_name(state.source),
        }
      end
    end
  end
  vim.b[buf].document_source = { buffer = state.source, rows = source_rows, links = visible_links }
  vim.api.nvim_buf_clear_namespace(buf, namespace, 0, -1)
  for _, mark in ipairs(marks) do
    vim.api.nvim_buf_set_extmark(buf, namespace, mark.row, mark.col or 0, {
      line_hl_group = not mark.col and mark.group or nil,
      hl_group = mark.col and mark.group or nil,
      end_col = mark.end_col,
      priority = 120,
    })
  end
  if cursor then
    vim.api.nvim_win_set_cursor(0, { math.min(cursor[1], #output), 0 })
  end
  if state.markview then
    local rendered, render_error = pcall(function()
      if state.disable_hybrid then
        state.disable_hybrid(buf)
      end
      state.markview:render(buf, nil, markview_config())
    end)
    if not rendered then
      pcall(state.markview.clear, state.markview, buf)
      state.markview = nil
      vim.bo[buf].filetype = state.markview and "markdown" or "obsidian-bases"
      vim.notify("Bases: Markview failed; using plain tables: " .. tostring(render_error), vim.log.levels.WARN)
      M.refresh(buf, true)
      return
    end
    -- Reading views never expose concealed Markdown while moving/selecting rows.
    for _, win in ipairs(vim.fn.win_findbuf(buf)) do
      vim.wo[win].concealcursor = "nvic"
    end
  end
  state.results, state.definitions = next_results, next_definitions
  state.blocks, state.targets, state.row_blocks, state.cell_targets = blocks, targets, row_blocks, cell_targets
  state.tick, state.generation = tick, cache.generation()
end

local function queue(buf)
  local state = states[buf]
  if not state or state.timer then
    return
  end
  state.timer = vim.defer_fn(function()
    if not states[buf] then
      return
    end
    state.timer = nil
    M.refresh(buf, true)
  end, 100)
end

function M.page(buf, delta)
  local state = states[buf]
  if not state then
    return
  end
  local block = current_block(buf)
  if not block then
    return
  end
  state.pages[block] = math.max(1, (state.pages[block] or 1) + delta)
  M.refresh(buf)
end

local function open_target(root, target)
  if target.raw and target.source then
    local origin = vim.fn.bufadd(vim.fs.joinpath(root, target.source))
    vim.fn.bufload(origin)
    require("obsidian.actions").follow_link(target.raw, { bufnr = origin })
    return
  end
  local path = vim.fs.joinpath(root, target.path)
  local candidate = vim.uv.fs_realpath(path) or vim.uv.fs_realpath(path .. ".md")
  candidate = candidate and vim.fs.normalize(candidate)
  if not candidate or candidate:sub(1, #root + 1) ~= root .. "/" then
    return
  end
  if (vim.uv.fs_stat(candidate) or {}).type ~= "file" then
    return
  end
  require("obsidian.api").open_note(candidate)
  if target.fragment then
    local note = require("obsidian.note").from_buffer(0, { collect_anchor_links = true, collect_blocks = true })
    local location
    if target.fragment:sub(1, 1) == "^" then
      location = note:resolve_block(target.fragment:sub(2))
    else
      location = note:resolve_anchor_link(target.fragment)
    end
    if location then
      vim.api.nvim_win_set_cursor(0, { location.line, 0 })
    else
      vim.notify("Bases: heading/block not found: " .. target.fragment, vim.log.levels.WARN)
    end
  end
end

---Return to authored source; generated table rows land at their embed/fence start.
function M.edit(buf, command)
  local state = states[buf]
  if not state or not vim.api.nvim_buf_is_loaded(state.source) then
    return
  end
  local cursor = vim.api.nvim_win_get_cursor(0)
  local row = (state.source_rows or {})[cursor[1]] or 0
  local generated = row == 0
  if generated then
    row = (state.block_starts or {})[state.row_blocks[cursor[1]]] or 1
  end
  row = math.floor(row)
  local text = vim.api.nvim_buf_get_lines(state.source, row - 1, row, false)[1] or ""
  require("obsidian.bases.auto").pause(state.source)
  vim.api.nvim_set_current_buf(state.source)
  vim.api.nvim_win_set_cursor(0, { row, generated and 0 or math.min(cursor[2], #text) })
  if command and command ~= "" then
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(command, true, false, true), "in", false)
  end
end

function M.open_row(buf)
  local state = states[buf]
  if not state then
    return
  end
  local cursor = vim.api.nvim_win_get_cursor(0)
  for _, cell in ipairs((state.cell_targets or {})[cursor[1]] or {}) do
    if cursor[2] >= cell.first_col and cursor[2] < cell.last_col and #cell.links > 0 then
      if #cell.links == 1 then
        open_target(state.root, cell.links[1])
      else
        vim.ui.select(cell.links, {
          prompt = "Cell link",
          format_item = function(link)
            return link.display
          end,
        }, function(link)
          if link and states[buf] then
            open_target(state.root, link)
          end
        end)
      end
      return
    end
  end
  local target = state.targets[cursor[1]]
  if target then
    open_target(state.root, { path = target })
  elseif (state.source_rows or {})[cursor[1]] and state.source_rows[cursor[1]] > 0 then
    local source_row = math.floor(state.source_rows[cursor[1]])
    if not vim.api.nvim_buf_is_loaded(state.source) then
      return
    end
    local link = require("obsidian.api").cursor_link(state.source, { line = source_row - 1, character = cursor[2] })
    if not link then
      return
    end
    -- Native link resolution must see the original file URI and cursor context.
    M.edit(buf)
    require "obsidian.commands.follow_link" {
      args = "",
      fargs = {},
      bang = false,
      line1 = cursor[1],
      line2 = cursor[1],
      range = 0,
      count = 0,
      mods = "",
      smods = {},
      name = "Obsidian",
      reg = "",
      nargs = "?",
    }
  end
end

---Detached navigation metadata; these are derived result links, never backlinks.
function M.metadata(buf)
  local state = states[buf]
  if not state then
    return nil
  end
  return {
    source = state.source,
    vault = state.root,
    cells = vim.deepcopy(state.cell_targets),
    rows = vim.deepcopy(state.targets),
  }
end

function M.select_view(buf)
  local state = states[buf]
  if not state then
    return
  end
  local block = current_block(buf)
  if not block then
    return
  end
  local definition = state.blocks[block] and bases.parse(state.blocks[block].source or "")
  if not definition then
    return
  end
  local choices = {}
  for _, view in ipairs(definition.views or {}) do
    if view.name then
      choices[#choices + 1] = view.name
    end
  end
  vim.ui.select(choices, { prompt = "Bases view" }, function(name)
    if name and states[buf] then
      state.views[block], state.pages[block] = name, 1
      M.refresh(buf, false, block)
    end
  end)
end

---Open a rendered document in the current window. The source remains untouched.
---@param source? integer
---@param opts? table
---@return integer
function M.open(source, opts)
  source, opts = source or vim.api.nvim_get_current_buf(), opts or {}
  if source == 0 then
    source = vim.api.nvim_get_current_buf()
  end
  if states[source] then
    M.refresh(source, true)
    return source
  end
  local markview, disable_hybrid
  if opts.renderer ~= "plain" then
    local ok, module = pcall(require, "markview")
    if
      ok
      and type(module.strict_render) == "table"
      and type(module.strict_render.render) == "function"
      and type(module.strict_render.clear) == "function"
    then
      markview = module.strict_render
      if type(module.commands) == "table" and type(module.commands.hybridDisable) == "function" then
        disable_hybrid = module.commands.hybridDisable
      end
    elseif opts.renderer == "markview" then
      vim.notify("Bases: Markview unavailable; using plain tables", vim.log.levels.WARN)
    end
  end
  local buf = vim.api.nvim_create_buf(false, true)
  local state = {
    source = source,
    on_close = opts.on_close,
    root = vault_root(),
    markview = markview,
    disable_hybrid = disable_hybrid,
    pages = {},
    views = {},
    results = {},
    definitions = {},
    base_paths = {},
    wrap = {},
    concealcursor = {},
    page_size = math.max(1, math.min(100, opts.page_size or 20)),
    max_width = math.max(4, math.min(120, opts.max_width or 32)),
    group = vim.api.nvim_create_augroup("obsidian.bases." .. buf, { clear = true }),
  }
  states[buf] = state
  vim.bo[buf].buftype, vim.bo[buf].bufhidden, vim.bo[buf].swapfile = "nofile", "wipe", false
  vim.api.nvim_buf_set_name(
    buf,
    "obsidian-bases://" .. buf .. "/" .. vim.fs.basename(vim.api.nvim_buf_get_name(source))
  )
  vim.bo[buf].filetype = state.markview and "markdown" or "obsidian-bases"
  vim.api.nvim_set_hl(0, "ObsidianBasesHeader", { default = true, link = "Title" })
  vim.api.nvim_set_hl(0, "ObsidianBasesLink", { default = true, link = "Special" })
  local function map(key, callback, desc)
    vim.keymap.set("n", key, callback, { buffer = buf, silent = true, desc = desc })
  end
  local function enter_table()
    if current_block(buf) then
      M.open_row(buf)
    end
  end
  local function table_map(key, callback, desc)
    map(key, function()
      local block = current_block(buf)
      if block then
        callback(block)
      end
    end, desc)
  end
  map("<CR>", enter_table, "Open row note")
  table_map("]b", function()
    M.page(buf, 1)
  end, "Next table page")
  table_map("[b", function()
    M.page(buf, -1)
  end, "Previous table page")
  table_map("r", function(block)
    M.refresh(buf, false, block)
  end, "Refresh current table")
  table_map("<Tab>", function()
    M.select_view(buf)
  end, "Choose Bases view")
  table_map("q", function()
    M.edit(buf)
  end, "Return to source")
  map("gx", function()
    M.open_row(buf)
  end, "Follow source link")
  for _, key in ipairs { "i", "I", "a", "A", "o", "O", "c", "C", "s", "S", "R" } do
    map(key, function()
      M.edit(buf, key)
    end, "Edit original source")
  end
  state.unregister = require("obsidian.lsp.watchfiles").register_handler(function()
    queue(buf)
  end)
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "BufWritePost" }, {
    group = state.group,
    buffer = source,
    callback = function()
      queue(buf)
    end,
  })
  -- One bounded subscription per viewer. Only definitions actually embedded in
  -- this document trigger text refresh; no parallel dependency index is built.
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "BufWritePost", "BufReadPost", "BufUnload" }, {
    group = state.group,
    callback = function(event)
      if event.buf == source or not vim.api.nvim_buf_is_valid(event.buf) then
        return
      end
      local path = vim.uv.fs_realpath(vim.api.nvim_buf_get_name(event.buf))
      if path and state.base_paths[vim.fs.normalize(path)] then
        queue(buf)
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = state.group,
    buffer = buf,
    once = true,
    callback = function()
      dispose(buf)
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = state.group,
    buffer = source,
    once = true,
    callback = function()
      if vim.api.nvim_buf_is_valid(buf) then
        vim.api.nvim_buf_delete(buf, { force = true })
      end
    end,
  })
  -- Markdown plugins can install their own Enter action during BufEnter.
  -- This read-only viewer owns navigation, never generic checkbox/edit actions.
  vim.api.nvim_create_autocmd("BufEnter", {
    group = state.group,
    buffer = buf,
    callback = function()
      map("<CR>", enter_table, "Open row note")
    end,
  })
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = state.group,
    buffer = buf,
    callback = function()
      local win = vim.api.nvim_get_current_win()
      state.wrap[win] = vim.wo[win].wrap
      vim.wo[win].wrap = false
      if state.markview then
        state.concealcursor[win] = vim.wo[win].concealcursor
        vim.wo[win].concealcursor = "nvic"
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWinLeave", {
    group = state.group,
    buffer = buf,
    callback = function()
      local win = vim.api.nvim_get_current_win()
      if state.wrap[win] ~= nil then
        vim.wo[win].wrap = state.wrap[win]
        state.wrap[win] = nil
      end
      if state.concealcursor[win] ~= nil then
        vim.wo[win].concealcursor = state.concealcursor[win]
        state.concealcursor[win] = nil
      end
    end,
  })
  vim.api.nvim_set_current_buf(buf)
  M.refresh(buf, true)
  if not cache.is_ready() then
    cache.when_ready(function()
      if states[buf] then
        M.refresh(buf, true)
      end
    end)
  end
  return buf
end
return M
