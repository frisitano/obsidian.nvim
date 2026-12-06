--- Experimental, renderer-independent table Bases over the existing note cache.
local expression = require "obsidian.bases.expression"
local values = require "obsidian.bases.functions"
local M = {}
local defaults = { renderer = "auto" }
local fail = expression.fail

---@class obsidian.bases.Error
---@field code string
---@field location string YAML field path (expression offsets are one-based bytes)
---@field message string
---@field offset? integer

local function protect(fn)
  local ok, result = pcall(fn)
  if ok then
    return result
  end
  if type(result) == "table" and result.code then
    return nil, result
  end
  return nil, { code = "internal", location = "$", message = tostring(result) }
end

local function object(value, location)
  if type(value) ~= "table" or value == vim.NIL then
    fail("schema", location, "Expected a mapping")
  end
end

local function keys(value, allowed, location)
  object(value, location)
  for key in pairs(value) do
    if not allowed[key] then
      fail("unsupported", location .. "." .. tostring(key), "Unsupported configuration field")
    end
  end
end

local function list(value, location)
  if type(value) ~= "table" or not vim.islist(value) then
    fail("schema", location, "Expected a list")
  end
  return value
end

local function field(value, location)
  if type(value) ~= "string" or value == "" or #value > 1024 or value:find("..", 1, true) or value:sub(-1) == "." then
    fail("schema", location, "Expected a dotted property name")
  end
  local parts = vim.split(value, ".", { plain = true })
  if parts[1] == "this" then
    fail("unsupported", location, "Context properties cannot be view columns")
  end
  return parts
end

local function filter(value, location, depth)
  if value == nil then
    return function()
      return true
    end
  end
  if depth > 64 then
    fail("schema", location, "Filter nesting limit exceeded")
  end
  if type(value) == "string" then
    local ast = expression.parse(value, location)
    return function(env)
      env.location = location
      return expression.truth(expression.evaluate(ast, env))
    end
  end
  keys(value, { ["and"] = true, ["or"] = true, ["not"] = true }, location)
  local op, count
  count = 0
  for key in pairs(value) do
    op, count = key, count + 1
  end
  if count ~= 1 then
    fail("schema", location, "Expected exactly one filter operator")
  end
  local children = {}
  for i, child in ipairs(list(value[op], location .. "." .. op)) do
    children[i] = filter(child, location .. "." .. op .. "[" .. i .. "]", depth + 1)
  end
  return function(env)
    if op == "not" then
      for _, child in ipairs(children) do
        if child(env) then
          return false
        end
      end
      return true
    end
    if op == "or" then
      for _, child in ipairs(children) do
        if child(env) then
          return true
        end
      end
      return false
    end
    for _, child in ipairs(children) do
      if not child(env) then
        return op == "not"
      end
    end
    return op ~= "not"
  end
end

---Parse YAML from a .base file or the contents of one embedded base fence.
---No filesystem reads or Desktop connection are performed here.
---@param source string
---@return table? definition
---@return obsidian.bases.Error? error
function M.parse(source)
  return protect(function()
    if type(source) ~= "string" or #source > 1048576 then
      fail("yaml", "$", "Expected YAML of at most 1 MiB")
    end
    local available, yaml = pcall(require, "obsidian.yaml")
    if not available or type(yaml.loads) ~= "function" then
      fail("dependency", "obsidian.nvim", "obsidian.nvim YAML APIs are required; see README prerequisites")
    end
    local ok, value = pcall(yaml.loads, source)
    if not ok then
      fail("yaml", "$", tostring(value))
    end
    object(value, "$")
    return value
  end)
end

local function plan(definition, requested_view)
  keys(definition, { filters = true, formulas = true, properties = true, views = true, summaries = true }, "$")
  for _, key in ipairs { "formulas", "properties", "summaries" } do
    if definition[key] ~= nil then
      object(definition[key], key)
    end
  end
  for name, property in pairs(definition.properties or {}) do
    object(property, "properties." .. tostring(name))
    if property.displayName ~= nil and type(property.displayName) ~= "string" then
      fail("schema", "properties." .. tostring(name), "displayName must be text")
    end
  end
  local views = list(definition.views, "views")
  local selected, selected_index
  for i, view in ipairs(views) do
    object(view, "views[" .. i .. "]")
    if (requested_view == nil and i == 1) or (requested_view ~= nil and view.name == requested_view) then
      if selected then
        fail("schema", "views", "Duplicate view name")
      end
      selected, selected_index = view, i
    end
  end
  if not selected then
    fail("view", "views", "Requested view does not exist")
  end
  local loc = "views[" .. selected_index .. "]"
  keys(selected, {
    type = true,
    name = true,
    filters = true,
    order = true,
    sort = true,
    groupBy = true,
    groupOrder = true,
    limit = true,
    summaries = true,
    columnSize = true,
  }, loc)
  if selected.type ~= "table" then
    fail("unsupported", loc .. ".type", "Only table views are supported")
  end
  for _, key in ipairs { "order", "sort", "groupOrder" } do
    if selected[key] ~= nil then
      list(selected[key], loc .. "." .. key)
    end
  end
  if selected.groupBy ~= nil then
    object(selected.groupBy, loc .. ".groupBy")
  end
  if selected.summaries ~= nil then
    object(selected.summaries, loc .. ".summaries")
  end
  for property, name in pairs(selected.summaries or {}) do
    if type(name) ~= "string" then
      fail("schema", loc .. ".summaries." .. tostring(property), "Summary name must be text")
    end
  end
  local formulas = {}
  object(definition.formulas or {}, "formulas")
  for key, source in pairs(definition.formulas or {}) do
    if type(key) ~= "string" or not key:match "^[%a_][%w_]*$" then
      fail("schema", "formulas", "Invalid formula name")
    end
    formulas[key] = expression.parse(source, "formulas." .. key)
  end
  local columns = {}
  for i, column in ipairs(list(selected.order or { "file.name" }, loc .. ".order")) do
    columns[i] = { name = column, parts = field(column, loc .. ".order[" .. i .. "]") }
  end
  local sorts = {}
  for i, sort in ipairs(list(selected.sort or {}, loc .. ".sort")) do
    local at = loc .. ".sort[" .. i .. "]"
    keys(sort, { property = true, direction = true }, at)
    if sort.direction ~= "ASC" and sort.direction ~= "DESC" then
      fail("schema", at .. ".direction", "Expected ASC or DESC")
    end
    sorts[i] = { parts = field(sort.property, at .. ".property"), descending = sort.direction == "DESC" }
  end
  local group
  if selected.groupBy then
    keys(selected.groupBy, { property = true, direction = true }, loc .. ".groupBy")
    local direction = selected.groupBy.direction
    if direction ~= "ASC" and direction ~= "DESC" then
      fail("schema", loc .. ".groupBy.direction", "Expected ASC or DESC")
    end
    group = { parts = field(selected.groupBy.property, loc .. ".groupBy.property"), descending = direction == "DESC" }
  end
  if selected.limit ~= nil and (type(selected.limit) ~= "number" or selected.limit < 0 or selected.limit % 1 ~= 0) then
    fail("schema", loc .. ".limit", "Expected a nonnegative integer")
  end
  if selected.groupOrder ~= nil then
    if not group then
      fail("schema", loc .. ".groupOrder", "groupOrder requires groupBy")
    end
    list(selected.groupOrder, loc .. ".groupOrder")
  end
  local summary_expressions = {}
  for key, source in pairs(definition.summaries or {}) do
    summary_expressions[key] = expression.parse(source, "summaries." .. key)
  end
  object(selected.summaries or {}, loc .. ".summaries")
  return {
    limit = selected.limit,
    group_order = selected.groupOrder,
    summaries = selected.summaries or {},
    summary_expressions = summary_expressions,
    properties = definition.properties or {},
    name = selected.name,
    columns = columns,
    sorts = sorts,
    group = group,
    formulas = formulas,
    global_filter = filter(definition.filters, "filters", 1),
    view_filter = filter(selected.filters, loc .. ".filters", 1),
  }
end

local function file_context(path, row)
  local relative = require("obsidian.cache").notes.rel_path(path)
  local filename = relative:match "[^/]+$" or relative
  return values.file({
    path = relative,
    name = filename:gsub("%.[^.]+$", ""),
    basename = filename:gsub("%.[^.]+$", ""),
    ext = filename:match "%.([^.]+)$" or "",
    folder = relative:match "^(.*)/" or "",
    mtime = row.stat and row.stat.mtime_sec and values.typed("date", { timestamp = row.stat.mtime_sec }),
    ctime = row.stat and row.stat.ctime_sec and values.typed("date", { timestamp = row.stat.ctime_sec }),
    size = row.stat and row.stat.size,
    tags = row.tags or {},
    properties = row.properties or {},
  }, row)
end
M.file_context = file_context

local function compare(a, b, location)
  return values.compare(a, b, function(code, message)
    fail(code, location, message)
  end)
end

---Query the live, ready obsidian.nvim cache synchronously. Neovim 0.11+ / LuaJIT.
---opts.this is a property mapping with optional `file` host context.
---opts.generation rejects a stale same-process version; no results are cached.
---@param definition table|string
---@param opts? table
---@return table? result { rows = { {path, values} }, columns, groups, generation }
---@return obsidian.bases.Error? error
function M.query(definition, opts)
  return protect(function()
    opts = opts or {}
    if type(definition) == "string" then
      local parsed, err = M.parse(definition)
      if not parsed then
        error(err, 0)
      end
      definition = parsed
    end
    local compiled = plan(definition, opts.view)
    local available, cache = pcall(require, "obsidian.cache")
    if not available or type(cache.generation) ~= "function" then
      fail("dependency", "obsidian.nvim", "Compatible obsidian.nvim cache APIs are required; see README prerequisites")
    end
    if not cache.is_ready() then
      fail("not_ready", "cache", "Enable the note cache and wait for initial validation")
    end
    local generation = cache.generation()
    if opts.generation and opts.generation ~= generation then
      fail("stale", "cache", "Requested cache generation is stale")
    end
    local ok, data = pcall(require, "pl.data")
    if not ok then
      fail("dependency", "pl.data", "Install Penlight 1.15 (see Bases documentation)")
    end
    local now = opts.now or os.time()
    local function environment(path, row)
      local computed, evaluating = {}, {}
      local env = {
        note = row.properties or {},
        file = file_context(path, row),
        this = opts.this or {},
        location = "query",
        now = now,
      }
      env.resolve_file = function(target)
        if target:match "^/" or target:match "%.%." then
          fail("type", "file", "Expected vault-relative path without '..'")
        end
        local abs = vim.fs.joinpath(tostring(Obsidian.dir), target)
        local found = cache.notes.find(abs) or cache.notes.find(abs .. ".md")
        if found then
          return file_context(cache.notes.find(abs) and abs or abs .. ".md", found)
        end
      end
      env.formula = function(name)
        if computed[name] ~= nil then
          if computed[name] ~= vim.NIL then
            return computed[name]
          end
          return nil
        end
        if not compiled.formulas[name] then
          fail("unsupported", "formulas." .. name, "Unknown formula")
        elseif evaluating[name] then
          fail("expression", "formulas." .. name, "Cyclic formula reference")
        end
        evaluating[name] = true
        local previous_locals = env.locals
        env.locals = nil -- named formulas have row lexical scope, never transform locals
        local previous_location = env.location
        env.location = "formulas." .. name
        local value = expression.evaluate(compiled.formulas[name], env)
        env.location, env.locals = previous_location, previous_locals
        computed[name] = value == nil and vim.NIL or value
        evaluating[name] = nil
        return value
      end
      return env
    end
    -- Two references per note, no metadata deep copy or parallel vault index.
    local adapted = {}
    for path, row in pairs(cache.notes.all()) do
      adapted[#adapted + 1] = { path, row }
    end
    local tabular = data.new(adapted, { "path", "record" })
    -- Only constant field names and a trusted closure reach Penlight's compiler.
    local iterator, err = data.query(tabular, {
      fields = "path,record",
      where = function(pair)
        local env = environment(pair[1], pair[2])
        return compiled.global_filter(env) and compiled.view_filter(env)
      end,
    })
    if not iterator then
      fail("dependency", "pl.data", tostring(err))
    end
    local output_budget = { nodes = 0, bytes = 0 }
    local rows = {}
    while true do
      local path, row = iterator()
      if path == nil then
        break
      end
      local env = environment(path, row)
      local function value_error(code, message)
        fail(code, env.location, message)
      end
      local result = { path = values.copy(env.file.path, output_budget, value_error), values = {}, sort = {} }
      for i, column in ipairs(compiled.columns) do
        env.location = "order." .. column.name
        local value = expression.field(column.parts, env)
        -- Only projected compound values are detached from cache ownership.
        result.values[i] =
          values.copy(values.bound(value == nil and vim.NIL or value, env, value_error), output_budget, value_error)
      end
      for i, sort in ipairs(compiled.sorts) do
        result.sort[i] = values.bound(expression.field(sort.parts, env), env, value_error)
        compare(result.sort[i], result.sort[i], "sort[" .. i .. "]")
      end
      if compiled.group then
        result.group = values.bound(expression.field(compiled.group.parts, env), env, value_error)
        compare(result.group, result.group, "groupBy")
      end
      rows[#rows + 1] = result
    end
    local total = #rows
    local group_ranks = {}
    for i, item in ipairs(compiled.group_order or {}) do
      compare(item, item, "groupOrder")
      local key = values.key(item)
      if group_ranks[key] then
        fail("schema", "groupOrder", "Duplicate group key")
      end
      group_ranks[key] = i
    end
    local function group_rank(key)
      return group_ranks[values.key(key)]
    end
    if compiled.group_order then
      local included = {}
      for _, row in ipairs(rows) do
        if group_rank(row.group) then
          included[#included + 1] = row
        end
      end
      rows = included
    end
    table.sort(rows, function(a, b)
      if compiled.group_order then
        local ar, br = group_rank(a.group), group_rank(b.group)
        if ar ~= br then
          return ar < br
        end
      end
      if compiled.group then
        local c = compare(a.group, b.group, "groupBy")
        if c ~= 0 then
          return compiled.group.descending and c > 0 or not compiled.group.descending and c < 0
        end
      end
      for i, sort in ipairs(compiled.sorts) do
        local c = compare(a.sort[i], b.sort[i], "sort[" .. i .. "]")
        if c ~= 0 then
          return sort.descending and c > 0 or not sort.descending and c < 0
        end
      end
      return a.path < b.path
    end)
    if compiled.limit then
      while #rows > compiled.limit do
        rows[#rows] = nil
      end
    end
    local groups = {}
    for i, row in ipairs(rows) do
      if compiled.group then
        local last = groups[#groups]
        if not last or compare(last.key, row.group == nil and vim.NIL or row.group, "groupBy") ~= 0 then
          last = {
            key = values.copy(row.group == nil and vim.NIL or row.group, output_budget, function(code, message)
              fail(code, "groups", message)
            end),
            first = i,
            count = 0,
          }
          groups[#groups + 1] = last
        end
        last.count = last.count + 1
      end
      row.sort, row.group = nil, nil
    end
    if generation ~= cache.generation() or not cache.is_ready() then
      fail("stale", "cache", "Cache changed during query")
    end
    local columns = {}
    for i, column in ipairs(compiled.columns) do
      columns[i] = column.name
    end
    local summaries = {}
    for name, summary in pairs(compiled.summaries) do
      local index
      for i, column in ipairs(columns) do
        if column == name then
          index = i
        end
      end
      if not index then
        fail("unsupported", "summaries." .. name, "Summary property must be a projected column")
      end
      local items = {}
      for i, row in ipairs(rows) do
        items[i] = row.values[index]
      end
      local value = require("obsidian.bases.summary").evaluate(summary, items, compiled.summary_expressions, now)
      summaries[name] = values.copy(value == nil and vim.NIL or value, output_budget, function(code, message)
        fail(code, "summaries." .. name, message)
      end)
    end
    local labels = {}
    for i, name in ipairs(columns) do
      local property = compiled.properties[name] or compiled.properties["note." .. name] or {}
      labels[i] = property.displayName or name
    end
    return {
      rows = rows,
      columns = columns,
      labels = labels,
      groups = groups,
      summaries = summaries,
      summary_names = vim.deepcopy(compiled.summaries),
      generation = generation,
      total = total,
      view = compiled.name,
    }
  end)
end

---Open the optional document viewer without loading presentation dependencies at query time.
function M.render(source, opts)
  return require("obsidian.bases.render").open(source, vim.tbl_extend("force", defaults, opts or {}))
end

---Read detached navigation metadata from a result buffer.
function M.metadata(buf)
  return require("obsidian.bases.render").metadata(buf)
end

---Optional native Markview on_attach hook, before its source renderer starts.
function M.on_markview_attach(buf)
  require("obsidian.bases.auto").consider(buf)
end

---Configure native viewer options; command ownership stays with obsidian.commands.
function M.setup(opts)
  defaults =
    vim.tbl_extend("force", { renderer = "auto", auto_render = false, page_size = 20, max_width = 32 }, opts or {})
  assert(vim.tbl_contains({ "auto", "plain", "markview" }, defaults.renderer), "Unknown Bases renderer")
  require("obsidian.bases.auto").setup(defaults.auto_render and defaults or nil)
end

return M
