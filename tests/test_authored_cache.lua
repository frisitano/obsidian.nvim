local eq = MiniTest.expect.equality
local Path = require "obsidian.path"
local Note = require "obsidian.note"
local cache = require "obsidian.cache"
local yaml = require "obsidian.yaml"
local helpers = require "tests.helpers"
local dir
local T = MiniTest.new_set {
  hooks = {
    pre_case = function()
      dir = Path.temp { suffix = "-authored-cache" }
      dir:mkdir { parents = true }
      Obsidian = { dir = dir, opts = {} }
    end,
    post_case = function()
      cache.shutdown()
      require("obsidian.lsp.watchfiles").reset_handlers()
      vim.fn.delete(tostring(dir), "rf")
      Obsidian = nil
    end,
  },
}
local function write(name, frontmatter, body)
  local path = tostring(dir / (name .. ".md"))
  helpers.write("---\n" .. frontmatter .. "\n---\n" .. (body or "# Fixture\n"), path)
  return path
end
local function build(path)
  return assert(require("obsidian.cache.note").build(path, tostring(dir)))
end
local function start(backend)
  cache.setup { enabled = true, backend = backend or "memory" }
  helpers.wait(cache.is_ready, { desc = "authored fixture cache" })
end

T["parser preserves root and nested mapping kinds through deep copy and JSON"] = function()
  eq(false, vim.islist(yaml.loads "{}"))
  eq(true, vim.islist(yaml.loads "[]"))
  local value = yaml.loads "object: {}\narray: []\nnested: {object: {}, array: []}\nsequence:\n  - {}\n  - []"
  for _, copy in ipairs { value, vim.deepcopy(value), vim.json.decode(vim.json.encode(value)) } do
    eq(false, vim.islist(copy.object))
    eq(true, vim.islist(copy.array))
    eq(false, vim.islist(copy.nested.object))
    eq(true, vim.islist(copy.nested.array))
    eq(false, vim.islist(copy.sequence[1]))
    eq(true, vim.islist(copy.sequence[2]))
  end
end

T["properties preserve authored reserved values instead of identity defaults"] = function()
  local cases = {
    { "Absent", "custom: value", { custom = "value" } },
    { "Empty", "id: Empty\ntags: []\naliases: []", { id = "Empty", tags = {}, aliases = {} } },
    { "Full", "id: Full.md", { id = "Full.md" } },
    { "Scalar", "id: 123\ntags: Foo\naliases: 42", { id = 123, tags = "Foo", aliases = 42 } },
    { "False", "id: false\ntags: false\naliases: false", { id = false, tags = false, aliases = false } },
    { "Null", "id: null\ntags: null\naliases: null", { id = vim.NIL, tags = vim.NIL, aliases = vim.NIL } },
    {
      "Map",
      "id: {key: value}\ntags: {}\naliases: {key: value}",
      { id = { key = "value" }, tags = vim.empty_dict(), aliases = { key = "value" } },
    },
    {
      "List",
      "tags: [Foo, 2, null]\naliases: [One, 2, null]",
      { tags = { "Foo", 2, vim.NIL }, aliases = { "One", 2, vim.NIL } },
    },
  }
  for _, case in ipairs(cases) do
    local row = build(write(case[1], case[2]))
    eq(case[3], row.properties)
    for key, expected in pairs(case[3]) do
      if type(expected) == "table" and next(expected) == nil then
        eq(vim.islist(expected), vim.islist(row.properties[key]))
      end
    end
  end
  local row = build(write("NoProperties", ""))
  eq("{}", vim.json.encode(row.properties))
  eq(nil, row.properties.id)
end

T["cached Notes retain normalized identity aliases and tag navigation"] = function()
  local cases = {
    { "Scalar", "id: 123\ntags: Foo\naliases: 42", "123", { "Foo" }, { "42" } },
    { "Full", "id: Full.md", "Full", { "bodytag" }, {} },
    { "Absent", "custom: value", "Absent", { "bodytag" }, {} },
    { "Invalid", "id: false\ntags: false\naliases: false", "Invalid", { "bodytag" }, {} },
    { "Empty", "tags: []\naliases: []", "Empty", { "bodytag" }, {} },
    { "List", "tags: [Foo, 2, null]\naliases: [One, 2, null]", "List", { "Foo", "2" }, { "One", "2" } },
  }
  for _, case in ipairs(cases) do
    local path = write(case[1], case[2], "# Fixture\n#BodyTag\n")
    local row = build(path)
    local open = io.open
    -- selene: allow(incorrect_standard_library_use)
    io.open = function()
      error "cache reconstruction must not open files"
    end
    local ok, note = pcall(Note.from_cache, path, row)
    -- selene: allow(incorrect_standard_library_use)
    io.open = open
    assert(ok, note)
    eq(case[3], note.id)
    eq(case[4], note.tags)
    eq(case[5], note.aliases)
    eq(true, vim.tbl_contains(row.tags, "bodytag"))
  end
end

T["ordinary nullable presence differs from missing before and after persistence"] = function()
  local row = build(write("Nullable", 'ordinary: null\nfalse_value: false\nzero: 0\nempty: ""\nobject: {}\narray: []'))
  for _, copy in ipairs { row, vim.json.decode(vim.json.encode(row)) } do
    eq(true, rawget(copy.properties, "ordinary") ~= nil)
    eq(vim.NIL, copy.properties.ordinary)
    eq(nil, rawget(copy.properties, "missing"))
    eq(false, copy.properties.false_value)
    eq(0, copy.properties.zero)
    eq("", copy.properties.empty)
    eq(false, vim.islist(copy.properties.object))
    eq(true, vim.islist(copy.properties.array))
  end
end

T["JSON reopen retains authored values and invalidates old indexer rows"] = function()
  local json = require "obsidian.cache.json_backend"
  local path = write("Full", "id: Full.md\ntags: null\naliases: 7\nobject: {}\narray: []")
  local filename = tostring(dir / "cache.json")
  local backend = json.open { path = filename, vault = tostring(dir) }
  backend:put(path, build(path))
  backend:flush()
  backend:close()
  local reopened = json.open { path = filename, vault = tostring(dir) }
  local props = reopened:get(path).properties
  eq("Full.md", props.id)
  eq(vim.NIL, props.tags)
  eq(7, props.aliases)
  eq(false, vim.islist(props.object))
  eq(true, vim.islist(props.array))
  reopened:close()
  helpers.write(
    vim.json.encode {
      schema_version = 2,
      indexer_version = 10,
      vault = tostring(dir),
      entries = { [path] = { kind = "note", properties = { id = "legacy" } } },
    },
    filename
  )
  local old = json.open { path = filename, vault = tostring(dir) }
  eq(nil, old:get(path))
  old:flush()
  old:close()
  eq(11, vim.json.decode(table.concat(vim.fn.readfile(filename), "\n")).indexer_version)
end

T["normal initial scan rebuilds stale rows and refresh retains authored semantics"] = function()
  local path = write("Full", "id: Full.md\nobject: {}")
  local cache_root = vim.fs.joinpath(vim.fn.stdpath "cache", "obsidian.nvim", vim.fn.sha256(tostring(dir)):sub(1, 16))
  vim.fn.mkdir(cache_root, "p")
  helpers.write(
    vim.json.encode {
      schema_version = 2,
      indexer_version = 10,
      vault = tostring(dir),
      entries = { [path] = { kind = "note", stat = build(path).stat, properties = { id = "legacy" } } },
    },
    cache_root .. "/index.json"
  )
  start "json"
  eq("Full.md", cache.files.find(path).properties.id)
  eq(false, vim.islist(cache.files.find(path).properties.object))
  helpers.write("---\nid: 456\nobject: []\n---\n", path)
  cache.files.refresh(path)
  eq(456, cache.files.find(path).properties.id)
  eq(true, vim.islist(cache.files.find(path).properties.object))
  cache.shutdown()
  start "json"
  eq(456, cache.files.find(path).properties.id)
end

T["read once indexing reuses one original frontmatter parse"] = function()
  local path = write("Once", "id: 123\naliases: false")
  local open, loads = io.open, yaml.loads
  local reads, parses = 0, 0
  -- selene: allow(incorrect_standard_library_use)
  io.open = function(name, ...)
    if name == path then
      reads = reads + 1
    end
    return open(name, ...)
  end
  yaml.loads = function(...)
    parses = parses + 1
    return loads(...)
  end
  local ok, row = pcall(build, path)
  -- selene: allow(incorrect_standard_library_use)
  io.open, yaml.loads = open, loads
  assert(ok, row)
  eq(1, reads)
  eq(1, parses)
  eq(123, row.properties.id)
end

T["capability semantics are fresh data tied to the actual indexer version"] = function()
  local capability = cache.capabilities()
  eq({ indexer_version = 11, properties = "authored-v1", empty_maps = true }, capability)
  eq(require("obsidian.cache.json_backend").INDEXER_VERSION, capability.indexer_version)
  capability.properties = "changed"
  eq("authored-v1", cache.capabilities().properties)
end

return T
