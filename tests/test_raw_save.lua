local Note = require "obsidian.note"
local fs = require "obsidian.fs"
local T = dofile("tests/helpers.lua").temp_vault
local eq = MiniTest.expect.equality
local ffi = require "ffi"
local supported = (ffi.os == "OSX" or ffi.os == "Linux") and (ffi.arch == "x64" or ffi.arch == "arm64")
local P = MiniTest.new_set()
local function vault()
  return require("obsidian.path").new(assert(vim.uv.fs_realpath(tostring(Obsidian.dir))))
end
local function read(path)
  local file = assert(io.open(path, "rb"))
  local bytes = file:read "*a"
  assert(file:close())
  return bytes
end
if supported then
  T["supported POSIX filesystem"] = P
else
  T["unsupported ABI refuses raw save without creating a destination"] = function()
    local path = tostring(vault() / "unsupported.md")
    local note = Note.new("unsupported", {}, {}, path)
    local ok, err = pcall(note.save, note, { root = tostring(vault()), raw_content = "raw", check_buffers = false })
    eq(false, ok)
    assert(tostring(err):find("supported Linux/macOS x64/arm64 ABI", 1, true))
    eq(nil, vim.uv.fs_stat(path))
  end
end
P["raw save preserves authored bytes and exclusive collision and permissions"] = function()
  local path = tostring(vault() / "raw.md")
  local raw =
    "---\r\n# authored\r\nid: 123\r\ntags: scalar\r\naliases: scalar\r\nnullable: null\r\nmap: {}\r\nlist: []\r\n---\r\nbody  "
  local note = Note.new("raw", {}, {}, path)
  note:save { root = tostring(vault()), raw_content = raw, exclusive = true, check_buffers = false }
  eq(raw, read(path))
  eq(false, pcall(note.save, note, { root = tostring(vault()), raw_content = "collision", exclusive = true }))
  eq(raw, read(path))
  assert(vim.uv.fs_chmod(path, 384))
  note:save { root = tostring(vault()), raw_content = "", check_buffers = false }
  eq("", read(path))
  eq(384, vim.uv.fs_stat(path).mode % 512)
end
P["exclusive raw save refuses an occupied symlink leaf"] = function()
  local path = tostring(vault() / "occupied.md")
  local target = tostring(vault() / "target.md")
  assert(vim.uv.fs_symlink(target, path))
  local note = Note.new("occupied", {}, {}, path)
  eq(
    false,
    pcall(note.save, note, { root = tostring(vault()), raw_content = "lost", exclusive = true, check_buffers = false })
  )
  eq(nil, vim.uv.fs_stat(target))
  eq("link", vim.uv.fs_lstat(path).type)
end
P["raw CRLF save refreshes the same authored properties as LF without changing bytes"] = function()
  local lf =
    "---\n# authored\nid: 123\ntags: scalar\naliases: scalar\nnullable: null\nmap: {}\nlist: []\n---\n# Body\nbody  \n"
  local expected
  local cache = require "obsidian.cache"
  cache.setup { enabled = true, backend = "memory" }
  require("tests.helpers").wait(cache.is_ready, { desc = "raw-save fixture cache" })
  for _, ending in ipairs { "lf", "crlf" } do
    local raw = ending == "crlf" and lf:gsub("\n", "\r\n") or lf
    local path = tostring(vault() / (ending .. ".md"))
    Note.new(ending, {}, {}, path)
      :save { root = tostring(vault()), raw_content = raw, exclusive = true, check_buffers = false }
    cache.files.refresh(path)
    local props = assert(cache.files.find(path)).properties
    eq(raw, read(path))
    eq(123, props.id)
    eq("scalar", props.tags)
    eq("scalar", props.aliases)
    eq(vim.NIL, props.nullable)
    eq(false, vim.islist(props.map))
    eq(true, vim.islist(props.list))
    if expected then
      eq(expected, props)
    else
      expected = props
    end
  end
  cache.shutdown()
end
P["confined raw save refuses a directory swapped to an outside symlink"] = function()
  local root = tostring(vault())
  local swap, retained = root .. "/Swap", root .. "/Retained"
  local outside = root .. "-outside"
  vim.fn.mkdir(swap, "p")
  vim.fn.mkdir(outside, "p")
  fs.write_file(outside .. "/Note.md", "OUTSIDE SENTINEL")
  fs.write_file(swap .. "/Note.md", "inside")
  local note = Note.new("swap", {}, {}, swap .. "/Note.md")
  assert(vim.uv.fs_rename(swap, retained))
  assert(vim.uv.fs_symlink(outside, swap))
  local ok = pcall(note.save, note, { root = root, raw_content = "lost", check_buffers = false })
  eq(false, ok)
  eq("OUTSIDE SENTINEL", read(outside .. "/Note.md"))
  eq("inside", read(retained .. "/Note.md"))
  vim.fn.delete(outside, "rf")
end
P["confined raw save stays on opened inode after parent swap"] = function()
  local root = tostring(vault())
  local swap, retained = root .. "/Swap", root .. "/Retained"
  local outside = root .. "-outside"
  vim.fn.mkdir(swap, "p")
  vim.fn.mkdir(outside, "p")
  fs.write_file(outside .. "/Note.md", "OUTSIDE SENTINEL")
  fs.write_file(swap .. "/Note.md", "inside")
  local original = vim.uv.fs_ftruncate
  vim.uv.fs_ftruncate = function(fd, offset)
    assert(vim.uv.fs_rename(swap, retained))
    assert(vim.uv.fs_symlink(outside, swap))
    return original(fd, offset)
  end
  local note = Note.new("swap", {}, {}, swap .. "/Note.md")
  local ok, err = pcall(note.save, note, { root = root, raw_content = "intended", check_buffers = false })
  vim.uv.fs_ftruncate = original
  assert(ok, tostring(err))
  eq("OUTSIDE SENTINEL", read(outside .. "/Note.md"))
  eq("intended", read(retained .. "/Note.md"))
  vim.fn.delete(outside, "rf")
end
P["confined descriptors are CLOEXEC nonblocking and closed on thrown truncate failure"] = function()
  ffi.cdef [[int fcntl(int fd, int cmd, ...);]]
  local path = tostring(vault() / "failure.md")
  fs.write_file(path, "preserved")
  local truncate, close = vim.uv.fs_ftruncate, vim.uv.fs_close
  local descriptors = {}
  vim.uv.fs_close = function(fd)
    descriptors[#descriptors + 1] = fd
    return close(fd)
  end
  vim.uv.fs_ftruncate = function(fd)
    eq(1, bit.band(ffi.C.fcntl(fd, 1), 1)) -- F_GETFD / FD_CLOEXEC
    assert(bit.band(ffi.C.fcntl(fd, 3), vim.uv.constants.O_NONBLOCK) ~= 0, "leaf must be nonblocking")
    eq("file", vim.uv.fs_fstat(fd).type)
    error "injected truncate failure"
  end
  local note = Note.new("failure", {}, {}, path)
  local ok, err = pcall(note.save, note, { root = tostring(vault()), raw_content = "lost", check_buffers = false })
  vim.uv.fs_ftruncate, vim.uv.fs_close = truncate, close
  eq(false, ok)
  assert(tostring(err):find("injected truncate failure", 1, true))
  assert(#descriptors > 1, "root/parent/leaf descriptors must be closed")
  for _, fd in ipairs(descriptors) do
    eq(-1, tonumber(ffi.C.fcntl(fd, 1)))
  end
  eq("preserved", read(path))
end
T["raw save refuses dirty destination even with check_buffers false"] = function()
  local path = tostring(vault() / "dirty.md")
  fs.write_file(path, "disk\n")
  local buf = vim.fn.bufadd(path)
  vim.fn.bufload(buf)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "unsaved" })
  local note = Note.new("dirty", {}, {}, path)
  local ok = pcall(note.save, note, { root = tostring(vault()), raw_content = "lost", check_buffers = false })
  eq(false, ok)
  eq("disk\n", read(path))
  eq(true, vim.bo[buf].modified)
  vim.api.nvim_buf_delete(buf, { force = true })
end
T["raw save rejects mixed reconstruction before publication"] = function()
  local path = tostring(vault() / "absent.md")
  local note = Note.new("absent", {}, {}, path)
  eq(false, pcall(note.save, note, { root = tostring(vault()), raw_content = "raw", content = "body" }))
  eq(nil, vim.uv.fs_stat(path))
end
T["write and close failures propagate and close is attempted"] = function()
  local original = io.open
  for _, phase in ipairs { "write", "close", "throw" } do
    local closed = false
    rawset(io, "open", function()
      return {
        write = function()
          if phase == "throw" then
            error "injected throw failure"
          end
          if phase == "write" then
            return nil, "injected write failure"
          end
          return true
        end,
        close = function()
          closed = true
          if phase == "close" then
            return nil, "injected close failure"
          end
          return true
        end,
      }
    end)
    local ok, err = pcall(fs.write_file, "unused", "raw")
    rawset(io, "open", original)
    eq(false, ok)
    eq(true, closed)
    assert(tostring(err):find("injected " .. phase .. " failure", 1, true))
  end
end
return T
