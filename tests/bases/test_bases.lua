local T = MiniTest.new_set()
local eq = MiniTest.expect.equality
local bases = require "obsidian.bases"
local cache = require "obsidian.cache"
local Path = require "obsidian.path"
local helpers = require "tests.bases.helpers"
local dir

T = MiniTest.new_set {
  hooks = {
    pre_case = function()
      dir = Path.temp { suffix = "-bases" }
      dir:mkdir { parents = true }
      Obsidian = { dir = dir, opts = {} }
      cache.setup { enabled = true, backend = "memory" }
      assert(vim.wait(2000, cache.is_ready), "cache startup did not finish")
    end,
    post_case = function()
      cache.shutdown()
      vim.fn.delete(tostring(dir), "rf")
    end,
  },
}

local function put(name, properties)
  cache.notes.upsert {
    path = tostring(dir / (name .. ".md")),
    properties = properties,
    stat = { mtime_sec = 123, mtime_nsec = 0, size = 10 },
  }
end

local function definition(filters, columns)
  return { filters = filters, views = { { type = "table", name = "Table", order = columns or { "file.name" } } } }
end

local function query(d, opts)
  local result, err = bases.query(d, opts)
  assert(result, vim.inspect(err))
  return result
end

T["YAML and headless API"] = function()
  put("A", { type = "task" })
  local result =
    query 'filters:\n  and:\n    - type == "task"\nviews:\n  - type: table\n    name: Tasks\n    order: [file.name, type]'
  eq({ "A", "task" }, result.rows[1].values)
  eq({ "file.name", "type" }, result.columns)
  eq("A.md", result.rows[1].path)
end

T["null false numeric and missing semantics"] = function()
  put("A", { enabled = false, count = 0 })
  eq(1, #query(definition "enabled == false && count == 0 && absent == null").rows)
  eq(0, #query(definition 'count == "0"').rows)
  eq(1, #query(definition 'absent != "done"').rows)
  eq(0, #query(definition "absent > 0").rows)
  eq({ vim.NIL, false }, query(definition(nil, { "absent", "enabled" })).rows[1].values)
end

T["nested this context folder boundaries and formula labels"] = function()
  put("Project/Meetings/A", { agent = { scope = { type = "vault" } }, task_id = "T-1" })
  put("MeetingsOther/B", {})
  local d = definition(
    { ["and"] = { 'file.inFolder(this.file.folder + "/Meetings")', 'agent.scope.type == "vault"' } },
    { "formula.label" }
  )
  d.formulas = { label = 'if(task_id, task_id + " · " + if(title, title, "Task session"), "Other")' }
  eq({ "T-1 · Task session" }, query(d, { this = { file = { folder = "Project" } } }).rows[1].values)
end

T["folder recursion and exact boundary"] = function()
  put("Meetings/A", {})
  put("Meetings/Sub/B", {})
  put("MeetingsElse/C", {})
  eq(2, #query(definition 'file.inFolder("Meetings")').rows)
end

T["filter composition and lazy branches"] = function()
  put("A", { status = "active" })
  local d = definition(
    { ["and"] = { { ["or"] = { 'status == "active"', 'status == "todo"' } }, { ["not"] = { 'status == "done"' } } } },
    { "formula.x" }
  )
  d.formulas = { x = 'if(true, "safe", 1 + "bad")' }
  eq({ "safe" }, query(d).rows[1].values)
end

T["column order is not sorting and ties are path ordered"] = function()
  put("B", { priority = 1 })
  put("A", { priority = 2 })
  local d = definition(nil, { "priority", "file.name" })
  eq("A.md", query(d).rows[1].path)
  d.views[1].sort = { { property = "priority", direction = "ASC" } }
  eq("B.md", query(d).rows[1].path)
  d.views[1].sort[1].direction = "DESC"
  eq("A.md", query(d).rows[1].path)
  put("C", { priority = 2 })
  eq("C.md", query(d).rows[2].path)
end

T["scalar grouping including null and false"] = function()
  put("A", {})
  put("B", { status = false })
  put("C", { status = false })
  put("D", { status = "active" })
  local d = definition()
  d.views[1].groupBy = { property = "status", direction = "ASC" }
  local result = query(d)
  eq({
    { key = vim.NIL, first = 1, count = 1 },
    { key = false, first = 2, count = 2 },
    { key = "active", first = 4, count = 1 },
  }, result.groups)
end

T["projected lists are detached and dates links remain strings"] = function()
  put("A", { tags = { "one", "two" }, link = "[[Other]]", date = "2026-11-24" })
  local d = definition(nil, { "tags", "link", "date" })
  local result = query(d)
  eq({ { "one", "two" }, "[[Other]]", "2026-11-24" }, result.rows[1].values)
  result.rows[1].values[1][1] = "mutated"
  eq("one", query(d).rows[1].values[1][1])
  eq(0, #query(definition 'tags == "one"').rows)
end

T["injection unsupported functions and useful offsets"] = function()
  for _, source in ipairs {
    'os.execute("touch /tmp/bases-injection")',
    'require("os")',
    "(function() end)()",
    'true; error("injected")',
    '"unterminated',
    "a .. b",
  } do
    local _, err = bases.query(definition(source))
    eq(true, err ~= nil)
    eq("filters", err.location)
    eq("number", type(err.offset))
  end
end

T["unsupported views config and sort types fail"] = function()
  put("A", { tags = { "one" } })
  local d = definition()
  d.views[1].type = "cards"
  eq("unsupported", select(2, bases.query(d)).code)
  d.views[1].type = "table"
  d.views[1].sort = { { property = "tags", direction = "ASC" } }
  eq("unsupported", select(2, bases.query(d)).code)
  d.views[1].sort = nil
  d.views[1].unsupported_option = {}
  eq("unsupported", select(2, bases.query(d)).code)
end

T["formula cycles and unknown formulas fail"] = function()
  put("A", {})
  local d = definition(nil, { "formula.a" })
  d.formulas = { a = "formula.b", b = "formula.a" }
  eq("expression", select(2, bases.query(d)).code)
  d.formulas = {}
  eq("unsupported", select(2, bases.query(d)).code)
end

T["false formula values survive memoization"] = function()
  put("A", {})
  local d = definition(nil, { "formula.a", "formula.a" })
  d.formulas = { a = "false" }
  eq({ false, false }, query(d).rows[1].values)
end

T["watch events refresh create update rename delete and stale generation"] = function()
  local watcher = require "obsidian.lsp.watchfiles"
  local old, new = tostring(dir / "Old.md"), tostring(dir / "New.md")
  helpers.write("---\nstatus: active\n---\n", old)
  watcher.handle { { type = "created", path = old } }
  local d = definition 'status == "active"'
  local before = query(d)
  eq(1, #before.rows)
  helpers.write("---\nstatus: done\n---\n", old)
  watcher.handle { { type = "changed", path = old } }
  eq(0, #query(d).rows)
  eq("stale", select(2, bases.query(d, { generation = before.generation })).code)
  vim.fn.rename(old, new)
  watcher.handle { { type = "renamed", old_path = old, new_path = new } }
  eq("New.md", query(definition()).rows[1].path)
  vim.fn.delete(new)
  watcher.handle { { type = "deleted", path = new } }
  eq(0, #query(definition()).rows)
end

T["stale startup and disabled caches never leak rows"] = function()
  put("A", {})
  local before = query(definition())
  cache.setup { enabled = false }
  eq("not_ready", select(2, bases.query(definition())).code)
  cache.setup { enabled = true, backend = "memory" }
  assert(vim.wait(2000, cache.is_ready), "cache restart did not finish")
  eq("stale", select(2, bases.query(definition(), { generation = before.generation })).code)
end

T["nested YAML reaches the actual cache API"] = function()
  local path = tostring(dir / "Nested.md")
  helpers.write("---\nagent:\n  scope:\n    type: vault\n    id: atlas\n---\n", path)
  cache.notes.refresh(path)
  local result = query(definition('agent.scope.type == "vault"', { "agent.scope.id" }))
  eq({ "atlas" }, result.rows[1].values)
end

T["independent instances require their own events and startup validation"] = function()
  local a, b = MiniTest.new_child_neovim(), MiniTest.new_child_neovim()
  local previous_path = vim.env.OBSIDIAN_NVIM_PATH
  vim.env.OBSIDIAN_NVIM_PATH = nil
  local path = tostring(dir / "Shared.md")
  helpers.write("---\nstatus: active\n---\n", path)
  local ok, err = pcall(function()
    for _, child in ipairs { a, b } do
      child.start { "--headless", "-u", "NONE" }
      child.lua(
        [[vim.opt.rtp:append(...); vim.opt.rtp:append(vim.env.OBSIDIAN_NVIM_PATH or "deps/obsidian.nvim")]],
        { vim.uv.cwd() }
      )
      child.lua(
        [[Obsidian = { dir = require("obsidian.path").new(...), opts = {} }
        require("obsidian.cache").setup { enabled = true, backend = "memory" }]],
        { tostring(dir) }
      )
      helpers.child_wait(child, 'return require("obsidian.cache").is_ready()', { desc = "independent cache startup" })
    end
    helpers.write("---\nstatus: done\n---\n", path)
    a.lua('require("obsidian.lsp.watchfiles").handle { { type = "changed", path = ... } }', { path })
    eq("done", a.lua('return require("obsidian.cache").notes.get(...).properties.status', { path }))
    eq("active", b.lua('return require("obsidian.cache").notes.get(...).properties.status', { path }))
    b.lua('require("obsidian.lsp.watchfiles").handle { { type = "changed", path = ... } }', { path })
    eq("done", b.lua('return require("obsidian.cache").notes.get(...).properties.status', { path }))
    b.lua 'require("obsidian.cache").setup { enabled = true, backend = "memory" }'
    helpers.child_wait(b, 'return require("obsidian.cache").is_ready()', { desc = "replacement cache validation" })
    eq("done", b.lua('return require("obsidian.cache").notes.get(...).properties.status', { path }))
  end)
  vim.env.OBSIDIAN_NVIM_PATH = previous_path
  a.stop()
  b.stop()
  assert(ok, err)
end

T["default selection chooses the first of multiple unnamed views"] = function()
  put("A", { status = "active" })
  local d = {
    views = {
      { type = "table", order = { "file.name" } },
      { type = "table", order = { "status" } },
    },
  }
  eq({ "file.name" }, query(d).columns)
  eq({ "A" }, query(d).rows[1].values)
  d.views[1].name, d.views[2].name = "Duplicate", "Duplicate"
  eq("schema", select(2, bases.query(d, { view = "Duplicate" })).code)
end

local function value(source)
  put("Expression", {})
  local d = definition(nil, { "formula.value" })
  d.formulas = { value = source }
  return query(d).rows[1].values[1]
end

T["arithmetic precedence finite results and bracket access"] = function()
  eq(9, value "(2 + 3) * 2 - 4 / 2 + 1")
  eq(-1, value "-5 % 2")
  eq(100, value "1e2")
  eq(false, value 'false.isType("null")')
  eq(true, value 'false.isType("boolean")')
  eq(2, value "[1, 2, 3][1]")
  eq("a", value '{"long-key": "a"}["long-key"]')
  eq(2, value "if(false, 1, 2)")
  eq(vim.NIL, value "if(false, 1)")
end

T["string methods chain safely and preserve literal replacements"] = function()
  eq("HELLO", value '" hello ".trim().upper()')
  eq(true, value '"hello".containsAll("he", "lo") && "hello".endsWith("lo")')
  eq("%1-%1", value '"a-a".replace("a", "%1")')
  eq({ "a", "b" }, value '"a,b,c".split(",", 2)')
  eq("界", value '"a界b".slice(1, 2)')
  eq("界a", value '"a界".reverse()')
  eq("abab", value '"ab".repeat(2)')
  eq("Hello World", value '"hello WORLD".title()')
end

T["list transformations zero based locals and no borrowed-row mutations"] = function()
  eq({ 4, 6 }, value "[1,2,3].filter(value > 1).map(value * 2)")
  eq(6, value "[1,2,3].reduce(acc + value, 0)")
  eq({ 0, 1 }, value "[10,20].map(index)")
  eq({ 3, 2, 1 }, value "[1,[2,3]].flat().reverse()")
  eq({ 1, 2, 3 }, value "[3,1,2,1].unique().sort()")
  eq("1|2", value '[1,2].join("|")')
  eq(true, value "[1,2].containsAny(2, 3)")
  eq({ 2, 3 }, value "[1,2,3].slice(-2)")
  eq(2, value "[1,2,3].mean()")
  eq(2.5, value "[1,2,3,4].median()")
  eq(true, value '{} .isType("object")')
  eq({ "a", "b" }, value "{b: 2, a: 1}.keys()")
end

T["date duration timezone and numeric operations"] = function()
  eq(0, value 'number(date("1970-01-01T00:00:00Z"))')
  eq(0, value 'number(date("1970-01-01T08:00:00+08:00"))')
  eq(86400000, value 'number(date("1970-01-01T00:00:00Z") + "1d")')
  eq(true, value 'date("2024-02-29T00:00:00Z") < date("2024-03-01T00:00:00Z")')
  eq("3.14", value "(3.14159).toFixed(2)")
  eq(2, value "min(4, 2, 5)")
  eq(1, value "number(true)")
  eq(5, value "(-5).abs()")
end

T["work limits types and unsupported features fail explicitly"] = function()
  put("A", {})
  for _, source in ipairs {
    "1 / 0",
    'date("2025-02-29")',
    'duration("1M")',
    '"x".repeat(10001)',
    '"x".contains()',
    "number()",
    "1e999",
    "[1].map(value.execute())",
    '"x".match("x")',
  } do
    local d = definition(nil, { "formula.x" })
    d.formulas = { x = source }
    local _, err = bases.query(d)
    eq(true, err ~= nil)
    eq(false, err.code == "internal")
  end
end

T["file tag link property predicates use cached metadata"] = function()
  helpers.write("---\ntype: task\n---\n#team/dev [[Target]]", dir / "File.md")
  cache.notes.refresh(tostring(dir / "File.md"))
  local d = definition 'file.hasTag("team") && file.hasLink("Target") && file.hasProperty("type")'
  eq(1, #query(d).rows)
  eq(1, #query(definition 'file.mtime <= now() && file.properties.type == "task"').rows)
end

T["limit grouping order labels and summary expressions"] = function()
  put("A", { status = "todo", effort = 2 })
  put("B", { status = "active", effort = 4 })
  put("C", { status = "done", effort = 8 })
  local d = definition(nil, { "effort", "status" })
  d.properties = { ["note.effort"] = { displayName = "Estimate" } }
  d.views[1].groupBy = { property = "status", direction = "ASC" }
  d.views[1].groupOrder = { "todo", "active" }
  d.views[1].summaries = { effort = "Average" }
  local result = query(d)
  eq({ "Estimate", "status" }, result.labels)
  eq("A.md", result.rows[1].path)
  eq(3, result.summaries.effort)
  d.summaries = { double = "values.map(value * 2).sum()" }
  d.views[1].summaries.effort = "double"
  eq(12, query(d).summaries.effort)
  d.views[1].limit = 1
  eq(1, #query(d).rows)
  d.views[1].groupOrder = {}
  eq(0, #query(d).rows)
end

T["not filter list rejects any matching child"] = function()
  put("A", { status = "active" })
  put("B", { status = "done" })
  put("C", { status = "todo" })
  local result = query(definition { ["not"] = { 'status == "done"', 'status == "todo"' } })
  eq(1, #result.rows)
  eq("A.md", result.rows[1].path)
end

T["projected typed values retain their type and reject forged tags"] = function()
  local output = value 'date("2025-01-01T00:00:00Z")'
  eq("date", require("obsidian.bases.functions").kind(output))
  eq(true, value '{_bases_type: "date", timestamp: 0}.isType("object")')
  eq(true, value 'link("Target").isType("link")')
end

T["invalid layouts and overflows return typed errors"] = function()
  put("A", {})
  local d = definition()
  d.properties = { title = { displayName = 3 } }
  eq("schema", select(2, bases.query(d)).code)
  d.properties = nil
  d.views[1].order = false
  eq("schema", select(2, bases.query(d)).code)
  d.views[1].order = { "formula.x" }
  for _, source in ipairs {
    'duration("1d") * 1e308',
    'date("2025-01-01T00:00:00Z") + "999999999999d"',
    "(1e308).toFixed(20)",
  } do
    d.formulas = { x = source }
    eq("type", select(2, bases.query(d)).code)
  end
end

T["duration zero finite aggregates and normalized links"] = function()
  eq(0, value '(duration("1d") * 0).seconds')
  eq(1e308, value "[1e308, 1e308].mean()")
  eq(1e308, value "[1e308, 1e308].median()")
  eq(true, value "file.asLink() == link(file.path)")
  put("A", {})
  for _, source in ipairs { "[1e308, 1e308].sum()", "[-1e308, 1e308].stddev()" } do
    local d = definition(nil, { "formula.x" })
    d.formulas = { x = source }
    eq("type", select(2, bases.query(d)).code)
  end
end

T["named formulas have lexical row scope independent of projection order"] = function()
  put("A", { value = 10 })
  local d = definition(nil, { "formula.double", "formula.mapped" })
  d.formulas = { double = "value * 2", mapped = "[1,2].map(formula.double)" }
  eq({ 20, { 20, 20 } }, query(d).rows[1].values)
  d.views[1].order = { "formula.mapped", "formula.double" }
  eq({ { 20, 20 }, 20 }, query(d).rows[1].values)
end

T["small shared expression graphs cannot amplify detached output exponentially"] = function()
  put("A", {})
  local d = definition(nil, { "formula.x" })
  d.formulas = { x = "[1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16].reduce([acc,acc],0)" }
  eq("resource", select(2, bases.query(d)).code)
  d.formulas.x = "[1,2,3,4,5,6,7,8].reduce([acc,acc],0)"
  local result = query(d)
  eq(true, #vim.json.encode(result) < 10000)
end

T["projection budgets bound repeated string serialization without huge fixtures"] = function()
  local payload = string.rep("x", 1048576)
  for i = 1, 17 do
    put("Budget" .. i, { payload = payload })
  end
  local _, err = bases.query(definition(nil, { "payload" }))
  eq("resource", err.code)
end

T["built in summary overflow is a typed error not invalid JSON"] = function()
  put("A", { effort = 1e308 })
  put("B", { effort = 1e308 })
  local d = definition(nil, { "effort" })
  d.views[1].summaries = { effort = "Sum" }
  eq("type", select(2, bases.query(d)).code)
  d.views[1].summaries.effort = "Average"
  eq(1e308, query(d).summaries.effort)
end

T["cached shape heights cannot hide deep reduce output"] = function()
  put("A", {})
  local d = definition(nil, { "formula.x" })
  d.formulas = { x = [[ 'x'.repeat(100).split('').reduce([acc], 0) ]] }
  eq("resource", select(2, bases.query(d)).code)
  eq({ "界", "a" }, value [[ '界a'.split('') ]])
end

T["literal replacement is refused before an oversized gsub allocation"] = function()
  put("A", {})
  local original, materialized = string.gsub, false
  -- Intercept a primitive to prove rejection without allocating the unsafe output.
  -- selene: allow(incorrect_standard_library_use)
  string.gsub = function(text, pattern, replacement, count)
    if #text == 10000 and pattern == "x" then
      materialized = true
      error "Oversized replacement must not materialize"
    end
    return original(text, pattern, replacement, count)
  end
  local d = definition(nil, { "formula.x" })
  d.formulas = { x = [[ 'x'.repeat(10000).replace('x', 'y'.repeat(10000)) ]] }
  local _, err = bases.query(d)
  -- selene: allow(incorrect_standard_library_use)
  string.gsub = original
  eq("resource", err.code)
  eq(false, materialized)
end

T["map materialization stops before evaluating beyond its output budget"] = function()
  put("A", { payload = string.rep("x", 600000) })
  local d = definition(nil, { "formula.x" })
  d.formulas = { x = "[1,2,3].map(if(index == 2, 1/0, payload + index.toString()))" }
  eq("resource", select(2, bases.query(d)).code)
end

T["join preflights compound file serialization against remaining output"] = function()
  put("A", { payload = string.rep("x", 600000) })
  local original, encoded = vim.json.encode, 0
  vim.json.encode = function(v, ...)
    if type(v) == "table" and v.f then
      encoded = encoded + 1
      assert(encoded < 2, "Second expanded file value must not serialize")
    end
    return original(v, ...)
  end
  local d = definition(nil, { "formula.x" })
  d.formulas = { x = [[[1,2,3].map({f:file,index:index}).join("")]] }
  local _, err = bases.query(d)
  vim.json.encode = original
  eq("resource", err.code)
  eq(1, encoded)
end

T["null projections participate in shared allocation accounting"] = function()
  put("A", {})
  put("B", {})
  local operations = require "obsidian.bases.functions"
  local original, nulls = operations.copy, 0
  operations.copy = function(v, budget, fail, depth)
    if v == vim.NIL then
      nulls = nulls + 1
    end
    return original(v, budget, fail, depth)
  end
  local result, err = bases.query(definition(nil, { "missing", "also_missing", "another" }))
  operations.copy = original
  assert(result, vim.inspect(err))
  eq(6, nulls)
end

T["missing parser and incompatible cache report actionable dependency errors"] = function()
  local prior_yaml, prior_loader = package.loaded["obsidian.yaml"], package.preload["obsidian.yaml"]
  package.loaded["obsidian.yaml"] = nil
  package.preload["obsidian.yaml"] = function()
    error "Parser deliberately unavailable"
  end
  local _, parser_error = bases.parse "views: []"
  package.loaded["obsidian.yaml"], package.preload["obsidian.yaml"] = prior_yaml, prior_loader
  eq("dependency", parser_error.code)
  eq("obsidian.nvim", parser_error.location)
  local prior_generation = cache.generation
  cache.generation = nil
  local _, cache_error = bases.query(definition())
  cache.generation = prior_generation
  eq("dependency", cache_error.code)
  eq("obsidian.nvim", cache_error.location)
end

return T
