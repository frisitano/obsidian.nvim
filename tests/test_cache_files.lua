local eq = MiniTest.expect.equality
local h = require "tests.helpers"
local Path = require "obsidian.path"
local cache = require "obsidian.cache"
local dir, outside
local T = MiniTest.new_set {
  hooks = {
    pre_case = function()
      dir = Path.temp { suffix = "-all-files" }
      dir:mkdir { parents = true }
      Obsidian = { dir = dir, opts = { file = { ignore_filters = { "skip/" } } } }
      require("obsidian.ignore").clear_cache()
    end,
    post_case = function()
      cache.shutdown()
      require("obsidian.lsp.watchfiles").reset_handlers()
      vim.fn.delete(tostring(dir), "rf")
      if outside then
        vim.fn.delete(tostring(outside), "rf")
        outside = nil
      end
      Obsidian = nil
    end,
  },
}
local function start()
  cache.setup { enabled = true, backend = "memory" }
  h.wait(cache.is_ready, { desc = "all-file fixture cache" })
end
local function write(name, text)
  local path = tostring(dir / name)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  h.write(text or "content", path)
  return path
end
local function event(path, kind)
  require "obsidian.lsp.handlers.did_change_watched_files" {
    changes = { { uri = vim.uri_from_fname(path), type = kind } },
  }
end
T["same backend includes all regular file types without changing note or attachment kinds"] = function()
  local names = { "N.md", "host.yaml", "script.py", "run.sh", "picture.png", "LICENSE" }
  for _, name in ipairs(names) do
    write(name, name == "N.md" and "---\nstatus: ready\n---\n" or "arbitrary bytes")
  end
  start()
  eq(6, vim.tbl_count(cache.files.all()))
  eq(1, cache.notes.count())
  eq(1, cache.attachments.count())
  eq("ready", cache.notes.find(tostring(dir / "N.md")).properties.status)
  for _, name in ipairs { "host.yaml", "script.py", "run.sh", "LICENSE" } do
    local row = cache.files.find(tostring(dir / name))
    eq("file", row.kind)
    eq(nil, row.properties)
    eq(true, row.stat.size > 0)
    eq("number", type(row.stat.mtime_sec))
    eq(nil, require("obsidian.filetypes").kind(name))
    eq(nil, cache.notes.find(tostring(dir / name)))
    eq(nil, cache.attachments.find(tostring(dir / name)))
  end
  eq("", cache.files.find(tostring(dir / "LICENSE")).extension)
  eq("attachment", cache.files.find(tostring(dir / "picture.png")).kind)
end
T["create save rename and delete reuse existing events and generation"] = function()
  start()
  local generation = cache.generation()
  local path = write("Evidence/run.py", "one")
  event(path, vim.lsp.protocol.FileChangeType.Created)
  eq(4, cache.files.find(path).stat.size)
  eq(true, cache.generation() > generation)
  write("Evidence/run.py", "updated body")
  require "obsidian.lsp.handlers.did_save" { textDocument = { uri = vim.uri_from_fname(path) } }
  eq(13, cache.files.find(path).stat.size)
  local renamed = tostring(dir / "Evidence" / "renamed.sh")
  assert(vim.uv.fs_rename(path, renamed))
  require("obsidian.lsp.watchfiles").handle { { type = "renamed", old_path = path, new_path = renamed } }
  eq(nil, cache.files.find(path))
  eq("sh", cache.files.find(renamed).extension)
  assert(vim.uv.fs_unlink(renamed))
  event(renamed, vim.lsp.protocol.FileChangeType.Deleted)
  eq(nil, cache.files.find(renamed))
end
T["ignore internals directories and outside or symlink paths never become file rows"] = function()
  write "skip/hidden.py"
  write ".obsidian/internal.yaml"
  write ".git/config"
  write "keep.yaml"
  outside = Path.temp { suffix = "-outside-files" }
  outside:mkdir { parents = true }
  h.write("private fixture", outside / "outside.yaml")
  assert(vim.uv.fs_symlink(tostring(outside / "outside.yaml"), tostring(dir / "alias.yaml")))
  assert(vim.uv.fs_symlink(tostring(outside), tostring(dir / "alias-dir"), { dir = true }))
  start()
  for _, name in ipairs {
    "skip/hidden.py",
    ".obsidian/internal.yaml",
    ".git/config",
    "alias.yaml",
    "alias-dir/outside.yaml",
    "skip",
  } do
    cache.files.refresh(tostring(dir / name))
    eq(nil, cache.files.find(tostring(dir / name)))
  end
  cache.files.refresh(tostring(outside / "outside.yaml"))
  eq(nil, cache.files.find(tostring(outside / "outside.yaml")))
  eq(1, vim.tbl_count(cache.files.all()))
end
T["initial watcher includes extensionless paths only while cache enabled"] = function()
  local captured
  require "obsidian.lsp.handlers.initialized"(nil, {
    server_request = function(_, registration)
      captured = registration
    end,
  })
  local watchers = captured.registrations[1].registerOptions.watchers
  eq(1, #watchers)
  eq("**/*", watchers[1].globPattern)
  Obsidian.opts.cache = { enabled = false }
  require "obsidian.lsp.handlers.initialized"(nil, {
    server_request = function(_, registration)
      captured = registration
    end,
  })
  for _, watcher in ipairs(captured.registrations[1].registerOptions.watchers) do
    eq(false, watcher.globPattern == "**/*")
  end
end
T["exact refresh removes absent generic rows and snapshots do not alias membership"] = function()
  local path = write "host.yaml"
  start()
  local snapshot = cache.files.all()
  snapshot[path] = nil
  eq(true, cache.files.find(path) ~= nil)
  assert(vim.uv.fs_unlink(path))
  cache.files.refresh(path)
  eq(nil, cache.files.find(path))
  cache.shutdown()
  eq(nil, cache.files.find(path))
  eq(false, pcall(cache.files.all))
end
T["JSON backend reopens generic rows and initial validation removes deleted files"] = function()
  local path = write("host.yaml", "host: fixture")
  cache.setup { enabled = true, backend = "json" }
  h.wait(cache.is_ready, { desc = "JSON file cache" })
  eq("file", cache.files.find(path).kind)
  cache.shutdown()
  cache.setup { enabled = true, backend = "json" }
  h.wait(cache.is_ready, { desc = "reopened JSON file cache" })
  eq("yaml", cache.files.find(path).extension)
  assert(vim.uv.fs_unlink(path))
  cache.shutdown()
  cache.setup { enabled = true, backend = "json" }
  h.wait(cache.is_ready, { desc = "JSON deleted-path validation" })
  eq(nil, cache.files.find(path))
end
T["generic binary and YAML contents are not parsed as notes"] = function()
  write("N.md", "# Note")
  write("host.yaml", "invalid: [")
  local fd = assert(vim.uv.fs_open(tostring(dir / "picture.png"), "w", 384))
  assert(vim.uv.fs_write(fd, string.char(0, 255, 0), 0))
  assert(vim.uv.fs_close(fd))
  local note = require "obsidian.cache.note"
  local original = note.build
  local seen = {}
  note.build = function(path, vault)
    seen[#seen + 1] = vim.fs.basename(path)
    assert(path:sub(-3) == ".md", "non-note content was parsed")
    return original(path, vault)
  end
  start()
  note.build = original
  eq({ "N.md" }, seen)
  eq(3, vim.tbl_count(cache.files.all()))
end
T["failed note parsing keeps only file stat instead of old properties"] = function()
  local path = write("N.md", "---\nstatus: old\n---\n")
  start()
  eq("old", cache.notes.find(path).properties.status)
  local note = require "obsidian.cache.note"
  local original = note.build
  note.build = function()
    return nil
  end
  cache.files.refresh(path)
  note.build = original
  eq(nil, cache.notes.find(path))
  eq("file", cache.files.find(path).kind)
  eq(nil, cache.files.find(path).properties)
end
T["rejected overwrite rename invalidates both cached source and destination"] = function()
  outside = Path.temp { suffix = "-overwrite-outside" }
  outside:mkdir { parents = true }
  h.write("outside fixture", outside / "outside.yaml")
  for _, name in ipairs { "target.yaml", "Note.md" } do
    write(name, "---\nstatus: old\n---\n")
    assert(vim.uv.fs_symlink(tostring(outside / "outside.yaml"), tostring(dir / (name .. ".alias"))))
  end
  start()
  eq("old", cache.notes.find(tostring(dir / "Note.md")).properties.status)
  for _, name in ipairs { "target.yaml", "Note.md" } do
    local old_path, new_path = tostring(dir / (name .. ".alias")), tostring(dir / name)
    eq(true, cache.files.find(new_path) ~= nil)
    eq(nil, cache.files.find(old_path))
    assert(vim.uv.fs_rename(old_path, new_path))
    require("obsidian.lsp.watchfiles").handle { { type = "renamed", old_path = old_path, new_path = new_path } }
    eq(nil, cache.files.find(old_path))
    eq(nil, cache.files.find(new_path))
    eq(nil, cache.notes.find(new_path))
  end
  eq(0, vim.tbl_count(cache.files.all()))
end
T["overwrite into newly ignored destination invalidates its older row"] = function()
  Obsidian.opts.file.ignore_filters = {}
  require("obsidian.ignore").clear_cache()
  local old_path = write "source.yaml"
  local new_path = write "skip/target.yaml"
  start()
  eq(true, cache.files.find(new_path) ~= nil)
  Obsidian.opts.file.ignore_filters = { "skip/" }
  require("obsidian.ignore").clear_cache()
  assert(vim.uv.fs_rename(old_path, new_path))
  require("obsidian.lsp.watchfiles").handle { { type = "renamed", old_path = old_path, new_path = new_path } }
  eq(nil, cache.files.find(old_path))
  eq(nil, cache.files.find(new_path))
end
T["directory arrivals moves and deletion maintain descendant rows"] = function()
  start()
  local old = tostring(dir / "arriving")
  local file = write("arriving/deep/N.md", "---\nstatus: fresh\n---\n")
  write("arriving/data.yaml", "key: value")
  event(old, vim.lsp.protocol.FileChangeType.Created)
  eq("fresh", cache.notes.find(file).properties.status)
  local moved = tostring(dir / "moved")
  assert(vim.uv.fs_rename(old, moved))
  require("obsidian.lsp.watchfiles").handle { { type = "renamed", old_path = old, new_path = moved } }
  eq(nil, cache.files.find(file))
  assert(cache.files.find(moved .. "/deep/N.md"), "moved descendant must be indexed")
  vim.fn.delete(moved, "rf")
  event(moved, vim.lsp.protocol.FileChangeType.Deleted)
  eq(0, vim.tbl_count(cache.files.all()))
end

T["native realpath separators preserve contained files and reject sibling roots"] = function()
  local path = write("N.md", "# Note")
  start()
  local realpath, normalize = vim.uv.fs_realpath, vim.fs.normalize
  local redirect = false
  vim.uv.fs_realpath = function(value, ...)
    local actual = realpath(value, ...)
    if actual and value == path and redirect then
      actual = normalize(tostring(dir)) .. "-sibling/N.md"
    end
    return actual and actual:gsub("/", "\\") or actual
  end
  -- Emulate Windows normalization for native-form results on POSIX test hosts.
  vim.fs.normalize = function(value, opts)
    if value:find("\\", 1, true) then
      opts = vim.tbl_extend("force", opts or {}, { win = true })
    end
    return normalize(value, opts)
  end
  local ok, err = pcall(function()
    cache.files.refresh(path)
    eq("note", assert(cache.files.find(path)).kind)
    redirect = true
    cache.files.refresh(path)
    eq(nil, cache.files.find(path))
  end)
  vim.uv.fs_realpath, vim.fs.normalize = realpath, normalize
  assert(ok, err)
end
return T
